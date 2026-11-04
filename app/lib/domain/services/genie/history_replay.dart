import 'dart:convert';

import 'package:langchain/langchain.dart';

import '../ai_action/action_labels.dart';
import '../ai_action/proposed_action.dart';
import '../ai_chat_history.dart';
import '../ai_gateway/gemini_rest_serializer.dart';

/// Turns saved exchanges into the messages a new request starts with.
///
/// What matters here is stability: the same saved chat must always produce the
/// same bytes, and adding an exchange must only append. That is what lets the
/// provider reuse its cache of everything before the newest message, and why
/// nothing in here is time-dependent or re-truncated per request.
class HistoryReplay {
  HistoryReplay._();

  /// About 7k tokens. Past this the oldest exchanges are folded away.
  static const budgetChars = 24000;

  /// Exchanges folded away at a time. Folding more than strictly needed means
  /// the next fold is several messages away and the prefix stays put between.
  static const foldStep = 4;

  /// Longest tool result kept in the saved chat, in characters.
  static const maxStoredResult = 1500;

  /// Cuts a tool result for storage (once, when saved, never again).
  static String storedResult(String result) => result.length <= maxStoredResult
      ? result
      : '${result.substring(0, maxStoredResult)}…(cut for history)';

  /// The customer the latest exchange dealt with, from what the agent looked
  /// up or proposed, so a follow-up like "mark the order done" has a subject.
  static String? lastDiscussedCustomerId(List<ChatExchange> exchanges) {
    if (exchanges.isEmpty) return null;
    final e = exchanges.last;
    if (e.customerId != null) return e.customerId;
    for (final c in e.toolCalls.reversed) {
      final id = c.arguments['customerId'];
      if (id is String && id.isNotEmpty) return id;
    }
    for (final a in e.proposedActions.reversed) {
      final id = a.params['customerId'];
      if (id is String && id.isNotEmpty) return id;
    }
    for (final u in e.uiComponents.reversed) {
      if (u.type == 'customer') return u.id;
    }
    return null;
  }

  static List<ChatMessage> build(List<ChatExchange> exchanges) {
    if (exchanges.isEmpty) return const [];

    // The smallest fold that fits the budget, rounded up to a whole step so
    // the fold only moves every few exchanges, not on every message.
    final sizes = [for (final e in exchanges) _size(e)];
    var total = sizes.fold<int>(0, (a, b) => a + b);
    var needed = 0;
    while (total > budgetChars && needed < exchanges.length - 1) {
      total -= sizes[needed++];
    }
    final firstKept = needed == 0
        ? 0
        : (((needed + foldStep - 1) ~/ foldStep) * foldStep)
            .clamp(0, exchanges.length - 1);

    final out = <ChatMessage>[];
    if (firstKept > 0) {
      out.add(ChatMessage.humanText(_summary(exchanges.sublist(0, firstKept))));
      out.add(ChatMessage.ai('Understood.'));
    }
    for (final e in exchanges.sublist(firstKept)) {
      out.addAll(_exchange(e));
    }
    return out;
  }

  static List<ChatMessage> _exchange(ChatExchange e) {
    final out = <ChatMessage>[ChatMessage.humanText(e.userText)];
    if (_canReplayStructured(e)) {
      var i = 0;
      while (i < e.toolCalls.length) {
        // One model turn: a call carrying the raw parts, plus any that follow
        // it without their own.
        var j = i + 1;
        while (j < e.toolCalls.length && e.toolCalls[j].turnParts == null) {
          j++;
        }
        final turn = e.toolCalls.sublist(i, j);
        GeminiRestSerializer.registerToolTurn(
          turn.first.turnParts!,
          [for (final c in turn) (id: c.id, name: c.name)],
        );
        out.add(ChatMessage.ai('', toolCalls: [
          for (final c in turn)
            AIChatMessageToolCall(
              id: c.id,
              name: c.name,
              argumentsRaw: jsonEncode(c.arguments),
              arguments: c.arguments,
            ),
        ]));
        for (final c in turn) {
          out.add(ChatMessage.tool(toolCallId: c.id, content: c.response));
        }
        i = j;
      }
      out.add(ChatMessage.ai(_answer(e)));
    } else {
      // Saved before raw parts were kept (or incomplete): never replay tool
      // calls Gemini 3 would reject for a missing signature; say what happened.
      final steps = e.toolCalls.isEmpty
          ? ''
          : '\n[Steps taken: ${e.toolCalls.map((c) => '${c.name}(${jsonEncode(c.arguments)})').join('; ')}]';
      out.add(ChatMessage.ai('${_answer(e)}$steps'));
    }
    return out;
  }

  static bool _canReplayStructured(ChatExchange e) {
    if (e.toolCalls.isEmpty) return true;
    return e.toolCalls.first.turnParts != null;
  }

  /// The answer plus what became of the cards, so later turns know what was
  /// applied, cancelled or is still waiting.
  static String _answer(ChatExchange e) {
    final b = StringBuffer(e.assistantText);
    for (final a in e.proposedActions) {
      b.write('\n[Card: ${ActionLabels.changeSummary(a)} · ${_outcome(a)}');
      if (a.resultMessage != null) b.write(' · ${a.resultMessage}');
      final ids = a.executedOrderIds.isNotEmpty ? a.executedOrderIds : a.candidateOrderIds;
      if (ids.isNotEmpty) b.write(' · order ${ids.join(', ')}');
      b.write(']');
    }
    if (e.uiComponents.isNotEmpty) {
      b.write('\n[Shown: ${e.uiComponents.map((c) => c.historyLabel).join('; ')}]');
    }
    return b.toString();
  }

  /// What became of a card, in words the model cannot misread.
  static String _outcome(ProposedAction a) => switch (a.status) {
        ActionStatus.proposed => 'waiting: she has not tapped Confirm yet',
        ActionStatus.done => 'she tapped Confirm and it was applied',
        ActionStatus.cancelled => 'she cancelled it; nothing was changed',
        ActionStatus.failed => 'it failed; nothing was changed',
        ActionStatus.undone => 'applied, then she undid it; it is back as before',
      };

  static int _size(ChatExchange e) {
    var n = e.userText.length + _answer(e).length;
    for (final c in e.toolCalls) {
      n += c.name.length + jsonEncode(c.arguments).length + c.response.length;
    }
    return n;
  }

  /// Older exchanges, one line each: what she asked and how it ended.
  static String _summary(List<ChatExchange> older) {
    final b = StringBuffer('Earlier in this chat (shortened):');
    for (final e in older) {
      b.write('\n- She: ${_clip(e.userText, 120)} -> You: ${_clip(e.assistantText, 160)}');
    }
    return b.toString();
  }

  static String _clip(String s, int n) {
    final one = s.replaceAll('\n', ' ').trim();
    return one.length <= n ? one : '${one.substring(0, n)}…';
  }
}
