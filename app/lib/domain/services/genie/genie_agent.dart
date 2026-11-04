import 'dart:async';
import 'dart:convert';

import 'package:langchain/langchain.dart';
import 'package:uuid/uuid.dart';

import '../../../utils/app_logger.dart';
import '../ai_action/proposed_action.dart';
import '../ai_chat_config.dart' show aiResponseSchema;
import '../ai_chat_history.dart' show ToolCallRecord;
import '../ai_chat_models.dart';
import '../ai_gateway/gemini_rest_serializer.dart' show ChatAudioPart, GeminiRestSerializer;
import 'genie_data.dart';
import 'genie_step.dart';
import 'history_replay.dart';
import 'genie_model.dart';
import 'genie_prompt.dart';
import 'genie_registry.dart';
import 'genie_skill_selector.dart';
import 'genie_staged_reply.dart';
import 'genie_tool.dart';

/// One user turn to run.
class GenieRequest {
  final String userMessage;
  final bool canWrite;
  final String? screen;
  final GenieCustomer? focusCustomer;
  final String? languageNames;
  final String? historyText;

  /// Her voice clip, when she spoke. The live transcript in [userMessage] is
  /// only a rough hint; the audio is the truth.
  final ChatAudioPart? audio;

  /// Called with the answer text as the model writes it, so the screen can
  /// show it at once. Only plain answers produce text; tool calls do not.
  final void Function(String answerSoFar)? onPartialAnswer;

  /// Earlier turns of this chat as real messages (see [HistoryReplay]). They
  /// go before her new message, unchanged, so the provider can cache them.
  final List<ChatMessage> priorMessages;

  /// Skills already loaded earlier in this chat. Kept loaded so the system
  /// prompt and tool list stay the same from message to message.
  final Set<String> carriedSkills;

  /// The customer the last exchange was about, so "the order", "her" and
  /// "this one" in a follow-up mean them even when no name is repeated.
  final String? justDiscussedCustomerId;

  /// Told as each tool call starts and finishes, for showing the steps.
  final void Function(GenieStep step)? onStep;

  const GenieRequest({
    required this.userMessage,
    this.canWrite = true,
    this.screen,
    this.focusCustomer,
    this.languageNames,
    this.historyText,
    this.audio,
    this.onPartialAnswer,
    this.priorMessages = const [],
    this.carriedSkills = const {},
    this.justDiscussedCustomerId,
    this.onStep,
  });
}

class GenieResult {
  final String responseText;
  final List<UiComponent> uiComponents;
  final List<String> quickReplies;
  final List<ProposedAction> proposedActions;
  final List<ToolCallRecord> toolCalls;
  final AiTokenUsage usage;

  /// Model calls made (1 = answered without any tool).
  final int modelCalls;
  final Set<String> skillsLoaded;

  /// True when the step or time limit cut the run short.
  final bool stoppedEarly;

  /// What the model heard in her voice clip, if it said. Null when it
  /// answered without a final reply (a staged-only turn) or heard no clip.
  final String? heardText;

  /// The single customer this message was clearly about, if there was one.
  final String? discussedCustomerId;

  const GenieResult({
    required this.responseText,
    required this.uiComponents,
    this.quickReplies = const [],
    required this.proposedActions,
    required this.toolCalls,
    required this.usage,
    required this.modelCalls,
    required this.skillsLoaded,
    required this.stoppedEarly,
    this.heardText,
    this.discussedCustomerId,
  });
}

/// The one agent behind the chat: model call, run the tools it asks for, feed
/// the results back, repeat until it answers. Everything environmental (the
/// LLM, the database, the clock) is injected, so the same loop runs in the app
/// and in tests.
class GenieAgent {
  final GenieModel model;
  final GenieToolRegistry registry;
  final GenieData data;
  final DateTime Function() now;
  final int maxModelCalls;
  final Duration maxDuration;

  /// When a step only stages changes, answer with [GenieStagedReply] instead
  /// of spending another model call on a sentence the cards already say.
  final bool fastFinishOnStage;

  GenieAgent({
    required this.model,
    required this.data,
    GenieToolRegistry? registry,
    DateTime Function()? now,
    this.maxModelCalls = 6,
    this.maxDuration = const Duration(seconds: 60),
    this.fastFinishOnStage = true,
  })  : registry = registry ?? GenieToolRegistry.standard(),
        now = now ?? DateTime.now;

  Future<GenieResult> run(GenieRequest request) async {
    final clock = now();
    final env = GenieToolEnv(data: data, now: clock);
    final skills = GenieSkillSet.forRequest(
      request.userMessage,
      canWrite: request.canWrite,
      extra: request.carriedSkills,
    );
    final shop = await _snapshot(clock);
    final candidates = await _candidates(request);

    String systemPrompt() => GeniePrompt.buildSystem(
          skills,
          canWrite: request.canWrite,
          languageNames: request.languageNames,
        );

    final liveData = GeniePrompt.buildLiveData(GenieContext(
      now: clock,
      shop: shop,
      screen: request.screen,
      focusCustomer: request.focusCustomer,
      justDiscussed: request.focusCustomer == null
          ? await _justDiscussed(request.justDiscussedCustomerId)
          : null,
      candidates: candidates,
      // Real earlier turns replace the text recap; the recap stays only as a
      // fallback for callers that still pass one.
      historyText: request.priorMessages.isEmpty ? request.historyText : null,
    ));

    final messages = <ChatMessage>[
      ChatMessage.system(systemPrompt()),
      ...request.priorMessages,
      ChatMessage.humanText(request.audio == null
          ? '$liveData\n\n[HER MESSAGE]\n${request.userMessage}'
          : '$liveData\n\n[HER MESSAGE: a voice clip is attached. The text below '
              'is only a rough live transcript and may have wrong or missing '
              'words, especially names. Trust the audio. Put what she actually '
              'said in "heard".]\n${request.userMessage}'),
    ];
    final runId = const Uuid().v4();
    final clockwatch = Stopwatch()..start();
    final records = <ToolCallRecord>[];
    final staged = <ProposedAction>[];
    final seenCalls = <String, int>{};
    var usage = AiTokenUsage.zero;
    var calls = 0;
    var forceText = false;
    var fastFinished = false;
    var nudgedAboutClaim = false;
    Set<String>? forceNext;
    String? lastStageError;
    var audioInUse = request.audio != null;
    AIChatMessage reply;

    while (true) {
      final tools = registry.specsFor(skills.toolNames,
          canWrite: request.canWrite);
      // The clip goes with the first call only; later calls carry the text.
      final clip = calls == 0 && audioInUse ? request.audio : null;
      final forced = forceNext;
      forceNext = null;
      final GenieModelReply r;
      try {
        r = await _generate(
          messages: messages,
          tools: tools,
          runId: runId,
          forceText: forceText,
          clip: clip,
          onPartialAnswer: request.onPartialAnswer,
          forceToolNames: forced,
        );
      } catch (e) {
        // A clip the model or network can't take must never block her
        // request: fall back to the live transcript alone.
        if (clip == null) rethrow;
        AppLogger.warning('GENIE: voice clip rejected ($e); retrying with text only');
        audioInUse = false;
        continue;
      }
      calls++;
      usage = usage + r.usage;
      reply = r.message;
      messages.add(reply);
      if (reply.toolCalls.isEmpty) {
        // Smaller models sometimes say "I've staged it" without calling the
        // tool, which would leave her believing something was done. Ask once.
        if (!nudgedAboutClaim &&
            !forceText &&
            request.canWrite &&
            staged.isEmpty &&
            (lastStageError != null ||
                _claimsAChange(_parse(reply.contentAsString), stagingRefused: false))) {
          nudgedAboutClaim = true;
          messages.add(ChatMessage.humanText(_claimNudge(lastStageError)));
          // Telling it was not enough with smaller models: the retry may only
          // answer with one of the change tools, so it cannot write "done"
          // again without staging anything.
          forceNext = {
            for (final t in tools)
              if (registry[t.name]?.kind == GenieToolKind.stage) t.name,
          };
          continue;
        }
        break;
      }
      if (forceText) break; // asked for text only but it still wants tools

      for (final call in reply.toolCalls) {
        request.onStep?.call(GenieStep(
          id: call.id,
          name: call.name,
          arguments: call.arguments,
          status: GenieStepStatus.running,
        ));
      }
      final outcomes = await Future.wait([
        for (final call in reply.toolCalls)
          if (seenCalls.containsKey(_signature(call)))
            Future.value(const GenieToolResult(
                '{"note": "You already made this exact call and have its '
                'result above. Use it; do not repeat the call."}'))
          else
            _execute(call, env, canWrite: request.canWrite),
      ]);
      for (var i = 0; i < reply.toolCalls.length; i++) {
        final call = reply.toolCalls[i];
        var out = outcomes[i];

        if (out.unlockSkill != null && !skills.load(out.unlockSkill!)) {
          out = GenieToolResult.error(
              'Skill "${out.unlockSkill}" is not available on this device.');
        }
        final staging = out.staged;
        if (staging != null) {
          _addStaged(staged, staging);
          lastStageError = null;
        } else if (out.isError && registry[call.name]?.kind == GenieToolKind.stage) {
          lastStageError = out.content;
        }

        final signature = _signature(call);
        seenCalls[signature] = (seenCalls[signature] ?? 0) + 1;

        request.onStep?.call(GenieStep(
          id: call.id,
          name: call.name,
          arguments: call.arguments,
          status: GenieStepStatus.running,
        ).finished(
          failed: out.isError,
          result: HistoryReplay.storedResult(out.content),
        ));
        records.add(ToolCallRecord(
          id: call.id,
          name: call.name,
          arguments: call.arguments,
          response: HistoryReplay.storedResult(out.content),
          // The first call of a model turn carries the turn's raw parts, so
          // the turn can be replayed later exactly as the model wrote it.
          turnParts: i == 0 ? GeminiRestSerializer.rawTurnFor(call.id) : null,
        ));
        messages.add(ChatMessage.tool(toolCallId: call.id, content: out.content));
      }

      // Only changes were staged, all of them accepted: nothing left to ask
      // the model. (Any rejected call needs it to fix its arguments.)
      final anyError = records.any((r) => r.response.contains('"error"'));
      final stagedOnly = fastFinishOnStage &&
          !anyError &&
          reply.toolCalls.every((c) => registry[c.name]?.kind == GenieToolKind.stage) &&
          outcomes.every((o) => !o.isError && o.staged != null);
      if (stagedOnly) {
        fastFinished = true;
        break;
      }

      // A loop (same call three times) or the budget running out: make the
      // model answer with what it has rather than spin.
      final looping = seenCalls.values.any((n) => n >= 2);
      final overBudget =
          calls >= maxModelCalls || clockwatch.elapsed >= maxDuration;
      forceText = looping || overBudget;
      messages[0] = ChatMessage.system(systemPrompt());
    }

    final stoppedEarly = reply.toolCalls.isNotEmpty && !fastFinished;
    final parsed = fastFinished
        ? (
            text: GenieStagedReply.forActions(staged),
            components: <UiComponent>[],
            quickReplies: <String>[],
            heard: null as String?,
          )
        : _parse(reply.contentAsString);
    var text = parsed.text.trim();
    // Even after being told, the model may still claim a change it never
    // staged. She must not be left believing it, so say so plainly.
    if (request.canWrite &&
        staged.isEmpty &&
        !fastFinished &&
        _claimsAChange(parsed, stagingRefused: lastStageError != null)) {
      AppLogger.warning('GENIE: reply claims a change but nothing is staged '
          '(last staging error: ${lastStageError ?? 'none'}); reply was: ${text.length > 200 ? text.substring(0, 200) : text}');
      text = _nothingChangedNotice;
    }
    if (text.isEmpty) {
      text = staged.isNotEmpty
          ? 'Ready. Tap Confirm to apply.'
          : (stoppedEarly
              ? 'That took too many steps. Please try again, a bit simpler.'
              : '');
    }

    AppLogger.info('GENIE: calls=$calls tools=${records.map((r) => r.name).join(',')} '
        'skills=${skills.loadedIds.join(',')} staged=${staged.length} '
        'tokens=${usage.totalTokens} cached=${usage.cachedTokens} ms=${clockwatch.elapsedMilliseconds}');

    return GenieResult(
      responseText: text,
      uiComponents: parsed.components,
      quickReplies: fastFinished ? const [] : parsed.quickReplies,
      proposedActions: staged,
      toolCalls: records,
      usage: usage,
      modelCalls: calls,
      skillsLoaded: skills.loadedIds,
      stoppedEarly: stoppedEarly,
      heardText: parsed.heard,
      discussedCustomerId: request.focusCustomer?.id ??
          (candidates.length == 1 ? candidates.first.customer.id : null),
    );
  }

  Future<GenieCustomer?> _justDiscussed(String? id) async {
    if (id == null) return null;
    try {
      return await data.customerById(id);
    } catch (_) {
      return null;
    }
  }

  Future<List<GenieCandidate>> _candidates(GenieRequest r) async {
    try {
      return await data.candidates(r.userMessage,
          alsoId: r.focusCustomer?.id ?? r.justDiscussedCustomerId);
    } catch (e) {
      AppLogger.warning('GENIE: candidate lookup failed: $e');
      return const [];
    }
  }

  static String _signature(AIChatMessageToolCall call) =>
      '${call.name}:${jsonEncode(call.arguments)}';

  Future<GenieShopSnapshot> _snapshot(DateTime clock) async {
    try {
      return await data.snapshot(clock);
    } catch (e) {
      // A bad count must never stop her asking a question.
      AppLogger.warning('GENIE: shop snapshot failed: $e');
      return GenieShopSnapshot.empty;
    }
  }

  Future<GenieToolResult> _execute(
    AIChatMessageToolCall call,
    GenieToolEnv env, {
    required bool canWrite,
  }) async {
    final tool = registry[call.name];
    if (tool == null) {
      return GenieToolResult.error(
          '"${call.name}" is not a tool. Available: ${registry.names.join(', ')}.');
    }
    // Hiding a tool from the model is not enough: a made-up call must not run.
    if (!canWrite && tool.mutatesData) {
      return GenieToolResult.error(
          'This device is read-only; "${call.name}" is not available.');
    }
    try {
      return await tool.run(call.arguments, env);
    } catch (e) {
      AppLogger.warning('GENIE: tool ${call.name} failed: $e');
      return GenieToolResult.error('${call.name} failed: $e');
    }
  }

  static const _nothingChangedNotice =
      "I couldn't set that up, so nothing was changed. Please say it again, "
      'a little more fully (for example the customer and what to change).';

  static String _claimNudge(String? stagingError) => stagingError == null
      ? 'STOP. Your last reply said a change was staged or ready, but you did '
          'not call any tool, so NOTHING was staged and she would be misled. '
          'Do not write another sentence about it. Call the propose_ tool that '
          'makes the change (for example propose_set_status, propose_set_price, '
          'propose_set_due_date, propose_record_payment) now, as a function '
          'call. Only if the change truly cannot be made, say plainly that '
          'nothing was changed and why.'
      : 'Your staging call failed, so nothing was staged: $stagingError\n'
          'If that was a mistake in your arguments, fix them and call the tool '
          'again now, as a function call. If it cannot be done, say plainly that '
          'nothing was changed and why. Never say a change is ready when it is not.';

  /// "Tap Confirm" and its Hindi/Gujarati forms: the reply says a card is
  /// waiting for her.
  static final _strongClaim = RegExp(
      r'tap confirm|confirm to apply|please confirm|confirm the change|तैयार|તૈયાર'
      r'|कन्फर्म (करें|कीजिए|करो)|पुष्टि करें|કન્ફર્મ કરો|પુષ્ટિ કરો',
      caseSensitive: false);

  /// Past-tense verbs that also appear in honest refusals ("nothing can be
  /// drafted"), so they only count when no staging call was refused.
  static final _weakClaim = RegExp(
      r'\b(staged|drafted|proposed|prepared|set up|marked|recorded|created|updated|added|saved)\b',
      caseSensitive: false);

  /// A reply that says a change is made or ready. A question, or one offering
  /// tappable choices, is the model asking her something. When a staging call
  /// was refused, the reply is most likely the explanation, so only an
  /// unmistakable "tap Confirm" counts.
  static bool _claimsAChange(
    ({String text, List<UiComponent> components, List<String> quickReplies, String? heard}) p, {
    required bool stagingRefused,
  }) {
    if (p.quickReplies.isNotEmpty) return false;
    if (p.text.contains('?') || p.text.contains('？')) return false;
    if (_strongClaim.hasMatch(p.text)) return true;
    return !stagingRefused && _weakClaim.hasMatch(p.text);
  }

  Future<GenieModelReply> _generate({
    required List<ChatMessage> messages,
    required List<ToolSpec> tools,
    required String runId,
    required bool forceText,
    required ChatAudioPart? clip,
    void Function(String answerSoFar)? onPartialAnswer,
    Set<String>? forceToolNames,
  }) =>
      model.generate(
        messages: messages,
        tools: tools,
        responseSchema: aiResponseSchema,
        runId: runId,
        forceTextOnly: forceText,
        userAudio: clip,
        onPartialAnswer: onPartialAnswer,
        forceToolNames: forceToolNames,
      );

  /// Adds [action] unless it duplicates a staged one; same-change order
  /// actions merge into a single card with the union of their orders.
  static void _addStaged(List<ProposedAction> staged, ProposedAction action) {
    if (action.isStandalone) {
      final dup = staged.any((a) =>
          a.kind == action.kind && jsonEncode(a.params) == jsonEncode(action.params));
      if (!dup) staged.add(action);
      return;
    }
    final i = staged.indexWhere((a) => a.sameChange(action));
    if (i < 0) {
      staged.add(action);
      return;
    }
    staged[i] = staged[i].copyWith(candidateOrderIds: {
      ...staged[i].candidateOrderIds,
      ...action.candidateOrderIds,
    }.toList());
  }

  static ({String text, List<UiComponent> components, List<String> quickReplies, String? heard})
      _parse(String raw) {
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final text = json['response_text'] as String? ?? raw;
      final components = (json['ui_components'] as List<dynamic>?)
              ?.map((e) => UiComponent.fromJson(e as Map<String, dynamic>))
              .toList() ??
          <UiComponent>[];
      final replies = [
        for (final r in (json['quick_replies'] as List<dynamic>?) ?? const [])
          if (r is String && r.trim().isNotEmpty) r.trim(),
      ].take(3).toList();
      final heard = (json['heard'] as String?)?.trim();
      return (
        text: text,
        components: components,
        quickReplies: replies,
        heard: (heard == null || heard.isEmpty) ? null : heard,
      );
    } catch (_) {
      return (
        text: raw,
        components: <UiComponent>[],
        quickReplies: <String>[],
        heard: null as String?,
      );
    }
  }
}
