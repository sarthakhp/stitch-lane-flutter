@Tags(['live'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/ai_chat_history.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_agent.dart';
import 'package:stitch_lane_app/domain/services/genie/history_replay.dart';

import '../genie_test_kit.dart';
import 'direct_gemini_model.dart';

/// A real three-message chat against the real model, each message replaying
/// the ones before it exactly as the app does. Proves the replay (tool calls,
/// results, thought signatures) is accepted by Gemini, that the model uses
/// what it did earlier, and reports how much of each request was cached.
///
///   set -a && . ./.env && set +a && flutter test test/genie/live/genie_live_history_test.dart --tags live
void main() {
  final key = Platform.environment['GEMINI_API_KEY'];
  late TestShop shop;
  setUp(() async => shop = await TestShop.open('test_genie_live_history.db'));
  tearDown(() => shop.close());

  test('a chat that replays its own history', () async {
    final model = DirectGeminiModel(apiKey: key!, modelName: 'gemini-3.5-flash-lite');
    final exchanges = <ChatExchange>[];
    var skills = <String>{};

    Future<GenieResult> say(String text) async {
      final r = await shop.agent(model).run(GenieRequest(
            userMessage: text,
            priorMessages: HistoryReplay.build(exchanges),
            carriedSkills: skills,
          ));
      skills = {...skills, ...r.skillsLoaded};
      exchanges.add(ChatExchange(
        userText: text,
        assistantText: r.responseText,
        toolCalls: r.toolCalls,
        proposedActions: r.proposedActions,
      ));
      // ignore: avoid_print
      print('  "$text" -> "${r.responseText}"  calls=${r.modelCalls} '
          'prompt=${r.usage.promptTokens} cached=${r.usage.cachedTokens}');
      return r;
    }

    await say('which orders does Priya Shah have open?');
    await say('and what does she still owe in total?');
    final third = await say('which of the two I just listed is due first?');

    expect(exchanges.every((e) => e.assistantText.trim().isNotEmpty), isTrue);
    expect(third.responseText.toLowerCase(), isNot(contains('database error')));
  }, skip: key == null ? 'GEMINI_API_KEY not set' : false);

  test('"mark the order done" after talking about one customer means that order', () async {
    final model = DirectGeminiModel(apiKey: key!, modelName: 'gemini-3.5-flash-lite');
    final exchanges = <ChatExchange>[];

    Future<GenieResult> say(String text, {String? discussed}) async {
      final r = await shop.agent(model).run(GenieRequest(
            userMessage: text,
            priorMessages: HistoryReplay.build(exchanges),
            justDiscussedCustomerId: discussed,
          ));
      exchanges.add(ChatExchange(
        userText: text,
        assistantText: r.responseText,
        toolCalls: r.toolCalls,
        proposedActions: r.proposedActions,
      ));
      return r;
    }

    await say('how many open orders does Meena Patel have?');
    final r = await say('mark the order done', discussed: TestShop.meena);

    final ids = [for (final a in r.proposedActions) ...a.candidateOrderIds];
    // ignore: avoid_print
    print('  staged for: $ids  reply="${r.responseText}"');
    for (final t in r.toolCalls) {
      // ignore: avoid_print
      print('  TOOL ${t.name} ${t.arguments} -> ${t.response.length > 200 ? t.response.substring(0, 200) : t.response}');
    }
    expect(ids, ['o-meena-suit'], reason: 'only the order she was talking about');
  }, skip: key == null ? 'GEMINI_API_KEY not set' : false);
}
