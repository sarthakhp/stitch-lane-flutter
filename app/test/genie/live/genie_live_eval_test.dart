@Tags(['live'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_agent.dart';

import '../genie_test_kit.dart';
import 'direct_gemini_model.dart';
import 'genie_eval_cases.dart';

/// Runs the real agent against the real model on a seeded shop and grades the
/// tool calls and staged actions with code. Skipped unless a key is set:
///
///   GEMINI_API_KEY=... flutter test test/genie/live --tags live
///   EVAL_MODEL=gemini-3.1-flash-lite EVAL_THINKING=minimal EVAL_RUNS=3 ...
///
/// Costs a fraction of a rupee per case. Not part of normal CI.
void main() {
  final key = Platform.environment['GEMINI_API_KEY'];
  final modelName = Platform.environment['EVAL_MODEL'] ?? 'gemini-3.1-flash-lite';
  final thinking = Platform.environment['EVAL_THINKING'] ?? 'minimal';
  final runs = int.tryParse(Platform.environment['EVAL_RUNS'] ?? '') ?? 2;
  final only = Platform.environment['EVAL_ONLY'];

  late TestShop shop;
  setUp(() async => shop = await TestShop.open('test_genie_live.db'));
  tearDown(() => shop.close());

  test('agent evals ($modelName, thinking=$thinking, x$runs)', () async {
    final model = DirectGeminiModel(
        apiKey: key!, modelName: modelName, thinkingLevel: thinking);
    var passed = 0, total = 0, aspPassed = 0, aspTotal = 0;
    final failures = <String>[];
    final latencies = <int>[];
    final steps = <int>[];

    for (final c in evalCases) {
      if (only != null && !only.split(',').any(c.name.contains)) continue;
      for (var run = 0; run < runs; run++) {
        final sw = Stopwatch()..start();
        List<String> problems;
        GenieResult? r;
        try {
          r = await shop
              .agent(model)
              .run(GenieRequest(userMessage: c.message, canWrite: c.canWrite));
          problems = c.grade(r);
        } catch (e) {
          problems = ['threw: $e'];
        }
        sw.stop();
        if (Platform.environment['EVAL_TRACE'] != null && r != null) {
          for (final t in r.toolCalls) {
            // ignore: avoid_print
            print('  TOOL ${t.name} ${t.arguments} -> ${t.response.length > 160 ? t.response.substring(0, 160) : t.response}');
          }
          // ignore: avoid_print
          print('  REPLY ${r.responseText}');
        }
        latencies.add(sw.elapsedMilliseconds);
        if (r != null) steps.add(r.modelCalls);
        final ok = problems.isEmpty;
        if (c.aspirational) {
          aspTotal++;
          if (ok) aspPassed++;
        } else {
          total++;
          if (ok) {
            passed++;
          } else {
            failures.add('[${c.name} #${run + 1}] ${problems.join(' | ')}'
                '${r == null ? '' : '\n    tools: ${r.toolCalls.map((t) => t.name).join(', ')}'
                    '\n    reply: ${r.responseText}'}');
          }
        }
        // ignore: avoid_print
        print('${ok ? 'PASS' : 'FAIL'}${c.aspirational ? ' (aspirational)' : ''}  '
            '${c.name} #${run + 1}  ${sw.elapsedMilliseconds}ms  '
            'calls=${r?.modelCalls ?? '-'}');
      }
    }

    latencies.sort();
    final p50 = latencies.isEmpty ? 0 : latencies[latencies.length ~/ 2];
    final p90 = latencies.isEmpty ? 0 : latencies[(latencies.length * 0.9).floor().clamp(0, latencies.length - 1)];
    final avgSteps = steps.isEmpty ? 0 : steps.reduce((a, b) => a + b) / steps.length;
    // ignore: avoid_print
    print('\n=== $modelName thinking=$thinking: $passed/$total passed'
        '${aspTotal > 0 ? ' (+$aspPassed/$aspTotal aspirational)' : ''} ===\n'
        'latency p50=${p50}ms p90=${p90}ms, avg model calls=${avgSteps.toStringAsFixed(1)}, '
        'tokens in=${model.promptTokens} out=${model.outputTokens}');
    for (final f in failures) {
      // ignore: avoid_print
      print('FAILED $f');
    }
    expect(failures, isEmpty, reason: '${failures.length} eval failures');
  }, skip: key == null ? 'set GEMINI_API_KEY to run live evals' : false,
      timeout: const Timeout(Duration(minutes: 20)));
}
