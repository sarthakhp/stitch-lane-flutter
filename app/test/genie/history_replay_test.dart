import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:langchain/langchain.dart';
import 'package:stitch_lane_app/domain/services/ai_action/proposed_action.dart';
import 'package:stitch_lane_app/domain/services/ai_chat_history.dart';
import 'package:stitch_lane_app/domain/services/ai_gateway/gemini_rest_serializer.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_agent.dart';
import 'package:stitch_lane_app/domain/services/genie/history_replay.dart';

import 'genie_test_kit.dart';

ChatExchange _plain(int i, {int answerChars = 40}) => ChatExchange(
      userText: 'question $i',
      assistantText: List.filled(answerChars, 'a').join(),
    );

ChatExchange _withTool(int i, {bool signed = true}) => ChatExchange(
      userText: 'who is meena $i',
      assistantText: 'Meena Patel',
      toolCalls: [
        ToolCallRecord(
          id: 'find_customers#$i',
          name: 'find_customers',
          arguments: {'nameLike': 'meena'},
          response: '{"customers":[{"id":"c1","name":"Meena Patel"}]}',
          turnParts: signed
              ? [
                  {
                    'functionCall': {'name': 'find_customers', 'args': {'nameLike': 'meena'}},
                    'thoughtSignature': 'sig-$i',
                  }
                ]
              : null,
        ),
      ],
    );

String _bytes(List<ChatMessage> m) =>
    jsonEncode(GeminiRestSerializer.serializeContents(m));

void main() {
  test('nothing saved, nothing replayed', () {
    expect(HistoryReplay.build(const []), isEmpty);
  });

  test('a plain exchange is a user turn and an answer', () {
    final m = HistoryReplay.build([_plain(1)]);
    expect(m, hasLength(2));
    expect(m.first, isA<HumanChatMessage>());
    expect(m.last, isA<AIChatMessage>());
  });

  test('a tool exchange replays as call, result and answer, with its signature', () {
    final m = HistoryReplay.build([_withTool(1)]);
    expect(m.map((x) => x.runtimeType.toString()),
        ['HumanChatMessage', 'AIChatMessage', 'ToolChatMessage', 'AIChatMessage']);
    final sent = _bytes(m);
    expect(sent, contains('sig-1'));
    expect(sent, contains('functionResponse'));
    expect(sent, contains('find_customers'));
  });

  test('an exchange saved without raw parts is told as text, never as an unsigned call', () {
    final m = HistoryReplay.build([_withTool(1, signed: false)]);
    expect(m, hasLength(2));
    final answer = (m.last as AIChatMessage);
    expect(answer.toolCalls, isEmpty);
    expect(answer.contentAsString, contains('Steps taken: find_customers'));
    expect(_bytes(m), isNot(contains('functionCall')));
  });

  group('what she did with a card is told to the model', () {
    ChatExchange withCard(ActionStatus status, {String? result, List<String> done = const []}) =>
        ChatExchange(
          userText: 'meena price 5500',
          assistantText: 'Tap Confirm to apply.',
          proposedActions: [
            ProposedAction(
              id: 'a1',
              kind: ProposedActionKind.setPrice,
              params: const {'value': 5500},
              candidateOrderIds: const ['o-meena-suit'],
              status: status,
              resultMessage: result,
              executedOrderIds: done,
            ),
          ],
        );

    String told(ChatExchange e) => HistoryReplay.build([e]).last.contentAsString;

    test('confirmed: applied, with the result and the order', () {
      final t = told(withCard(ActionStatus.done,
          result: 'Price set to ₹5500 (was ₹6000).', done: ['o-meena-suit']));
      expect(t, contains('she tapped Confirm and it was applied'));
      expect(t, contains('Set price to ₹5500'));
      expect(t, contains('was ₹6000'));
      expect(t, contains('o-meena-suit'));
    });

    test('cancelled: nothing changed', () {
      expect(told(withCard(ActionStatus.cancelled)), contains('she cancelled it; nothing was changed'));
    });

    test('not tapped yet is said as such', () {
      expect(told(withCard(ActionStatus.proposed)), contains('has not tapped Confirm yet'));
    });

    test('undone is not left looking applied', () {
      expect(told(withCard(ActionStatus.undone)), contains('then she undid it'));
    });
  });

  test('the same chat always gives the same bytes', () {
    final chat = [_withTool(1), _plain(2), _withTool(3)];
    expect(_bytes(HistoryReplay.build(chat)), _bytes(HistoryReplay.build(chat)));
  });

  test('adding an exchange only appends: everything before is unchanged', () {
    final before = [_withTool(1), _plain(2)];
    final after = [...before, _withTool(3)];
    final a = _bytes(HistoryReplay.build(before));
    final b = _bytes(HistoryReplay.build(after));
    expect(b.startsWith(a.substring(0, a.length - 1)), isTrue);
  });

  group('a long chat', () {
    // Each exchange is about a tenth of the budget.
    const big = HistoryReplay.budgetChars ~/ 10;
    List<ChatExchange> chat(int n) => [for (var i = 0; i < n; i++) _plain(i, answerChars: big)];

    test('is folded into one short note once it passes the budget', () {
      final m = HistoryReplay.build(chat(14));
      final first = (m.first as HumanChatMessage).contentAsString;
      expect(first, startsWith('Earlier in this chat'));
      final replayedChars = m.fold<int>(0, (a, x) => a + x.contentAsString.length);
      expect(replayedChars, lessThan(HistoryReplay.budgetChars + 1000));
    });

    test('the fold only moves every few messages, so the prefix stays put', () {
      String note(int n) => (HistoryReplay.build(chat(n)).first as HumanChatMessage)
          .contentAsString;
      final notes = {for (var n = 12; n <= 32; n++) note(n)};
      // 21 messages, and the fold moves at most once per foldStep of them.
      expect(notes.length, lessThanOrEqualTo(21 ~/ HistoryReplay.foldStep + 2));
      expect(notes.length, greaterThan(1));
    });

    test('the newest exchange is always kept', () {
      final m = HistoryReplay.build(chat(40));
      expect((m[m.length - 2] as HumanChatMessage).contentAsString, 'question 39');
    });
  });

  test('stored tool results are cut once, with a marker', () {
    final long = 'x' * 5000;
    final stored = HistoryReplay.storedResult(long);
    expect(stored.length, lessThan(1700));
    expect(stored, endsWith('(cut for history)'));
    expect(HistoryReplay.storedResult('short'), 'short');
  });

  group('in the agent', () {
    late TestShop shop;
    setUp(() async => shop = await TestShop.open('test_history_replay.db'));
    tearDown(() => shop.close());

    test('earlier turns go before her new message, with no text recap', () async {
      final model = ScriptedModel([Turn.answer('ok')]);
      await shop.agent(model).run(GenieRequest(
            userMessage: 'and meena?',
            priorMessages: HistoryReplay.build([_withTool(1)]),
          ));
      final sent = model.requests.single.messages;
      expect(sent.first, isA<SystemChatMessage>());
      expect(sent.last.contentAsString, contains('and meena?'));
      expect(sent.last.contentAsString, isNot(contains('Conversation so far')));
      expect(sent.length, 1 + 4 + 1);
    });

    test('skills loaded earlier in the chat stay loaded', () async {
      final fresh = ScriptedModel([Turn.answer('ok')]);
      await shop.agent(fresh).run(const GenieRequest(userMessage: 'hello'));
      final carried = ScriptedModel([Turn.answer('ok')]);
      final r = await shop.agent(carried).run(const GenieRequest(
          userMessage: 'hello', carriedSkills: {'measurements'}));
      expect(r.skillsLoaded, contains('measurements'));
      expect(carried.requests.single.toolNames.length,
          greaterThan(fresh.requests.single.toolNames.length));
    });

    test('each tool call is announced as running, then as done or failed', () async {
      final model = ScriptedModel([
        Turn.tools([('find_customers', {'nameLike': 'meena'})]),
        Turn.answer('ok'),
      ]);
      final seen = <String>[];
      await shop.agent(model).run(GenieRequest(
            userMessage: 'meena',
            onStep: (s) => seen.add('${s.name}:${s.status.name}'),
          ));
      expect(seen, ['find_customers:running', 'find_customers:done']);
    });
  });
}
