@Tags(['live'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../eval/eval_report.dart';
import '../eval/eval_runner.dart';
import '../genie_test_kit.dart';
import 'direct_gemini_model.dart';
import 'genie_eval_cases.dart';

/// Runs the real agent against the real model on a seeded shop and grades the
/// tool calls and staged actions with code. Skipped unless a key is set.
///
///   cd app && set -a && . ./.env && set +a && EVAL_RUNS=3 \
///     flutter test test/genie/live/genie_live_eval_test.dart --tags live
///
/// A full run is about 75 to 100 runs and costs roughly ₹10 to ₹18 priced like
/// the Worker bills. While iterating, use EVAL_ONLY with a few case names.
///
/// Every run ends with what it COST (in rupees, priced like the Worker bills),
/// a per-case breakdown, and a comparison with the committed baseline.
///
/// Options (environment):
///   EVAL_MODEL, EVAL_THINKING   model and thinking level (default 3.5-flash-lite, minimal)
///   EVAL_RUNS                   runs per case (default 2)
///   EVAL_ONLY=a,b               only cases whose name contains one of these
///   EVAL_MAX_INR                stop starting new runs past this many rupees (default 20)
///   EVAL_MIN_PASS               fail below this pass rate, 0 to 1 (default 0.85)
///   EVAL_SAVE_BASELINE=1        save this run as test/genie/live/baseline.json
///   EVAL_TRACE=1                print tools and reply for every run
///
/// Each run is also saved to test/genie/live/results/ (git-ignored).
void main() {
  final env = Platform.environment;
  final key = env['GEMINI_API_KEY'];
  final modelName = env['EVAL_MODEL'] ?? 'gemini-3.5-flash-lite';
  final thinking = env['EVAL_THINKING'] ?? 'minimal';
  final runs = int.tryParse(env['EVAL_RUNS'] ?? '') ?? 2;
  final only = env['EVAL_ONLY']?.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  final maxInr = double.tryParse(env['EVAL_MAX_INR'] ?? '') ?? 20;
  final minPass = double.tryParse(env['EVAL_MIN_PASS'] ?? '') ?? 0.85;
  final trace = env['EVAL_TRACE'] != null;

  const baselinePath = 'test/genie/live/baseline.json';

  late TestShop shop;
  setUp(() async => shop = await TestShop.open('test_genie_live.db'));
  tearDown(() => shop.close());

  test('agent evals ($modelName, thinking=$thinking, x$runs)', () async {
    final model = DirectGeminiModel(
        apiKey: key!, modelName: modelName, thinkingLevel: thinking);

    final runner = EvalRunner(
      newAgent: () => shop.agent(model),
      model: modelName,
      thinking: thinking,
      maxInr: maxInr,
      onRun: (r) {
        // ignore: avoid_print
        print('${r.passed ? 'PASS' : 'FAIL'}${r.aspirational ? ' (aspirational)' : ''}  '
            '${r.caseName} #${r.run}  ${r.latencyMs}ms  calls=${r.modelCalls}'
            '${r.usd == null ? '' : '  ₹${(r.usd! * 83).toStringAsFixed(3)}'}');
        if (!r.passed) {
          // ignore: avoid_print
          print('     FAILED: ${r.problems.join(' | ')}\n'
              '     tools: ${r.tools.join(', ')}\n     reply: ${r.reply}');
        } else if (trace) {
          // ignore: avoid_print
          print('     tools: ${r.tools.join(', ')}\n     reply: ${r.reply}');
        }
      },
    );

    final report = await runner.run(
      evalCases,
      runs: runs,
      include: only == null ? null : (c) => only.any(c.name.contains),
    );

    EvalReport? baseline;
    final baselineFile = File(baselinePath);
    if (baselineFile.existsSync()) {
      try {
        baseline = EvalReport.fromJson(
            jsonDecode(baselineFile.readAsStringSync()) as Map<String, dynamic>);
      } catch (_) {}
    }
    // ignore: avoid_print
    print('\n${report.render(baseline: only == null ? baseline : null)}');

    final stamp = report.when.toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final saved = File('test/genie/live/results/${stamp}_${modelName}_$thinking.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(report.toJsonString());
    // ignore: avoid_print
    print('saved: ${saved.path}');
    if (env['EVAL_SAVE_BASELINE'] != null && only == null && !report.stoppedOnBudget) {
      baselineFile.writeAsStringSync(report.toJsonString());
      // ignore: avoid_print
      print('baseline updated: $baselinePath');
    }

    expect(report.passRate, greaterThanOrEqualTo(minPass),
        reason: 'pass rate ${(report.passRate * 100).round()}% is under the '
            '${(minPass * 100).round()}% bar');
  }, skip: key == null ? 'set GEMINI_API_KEY to run live evals' : false,
      timeout: const Timeout(Duration(minutes: 30)));
}
