import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/ai_chat_models.dart';

import '../genie_test_kit.dart';
import '../live/genie_eval_cases.dart';
import 'eval_cost.dart';
import 'eval_report.dart';
import 'eval_runner.dart';

EvalRun _run(String name, bool pass, {int ms = 1000, double? usd = 0.001, bool asp = false}) =>
    EvalRun(
      caseName: name,
      run: 1,
      aspirational: asp,
      problems: pass ? const [] : const ['wrong'],
      latencyMs: ms,
      modelCalls: 2,
      promptTokens: 3000,
      cachedTokens: 0,
      outputTokens: 100,
      usd: usd,
      tools: const ['find_customers'],
      reply: 'ok',
    );

EvalReport _report(List<EvalRun> runs, {String model = 'gemini-3.5-flash-lite'}) =>
    EvalReport(model: model, thinking: 'minimal', runsPerCase: 1, when: DateTime(2026, 11, 4), runs: runs);

void main() {
  group('cost', () {
    test('is priced like the Worker: input, cached at a tenth, output with thinking', () {
      const u = AiTokenUsage(promptTokens: 1000000, responseTokens: 0, totalTokens: 1500000, cachedTokens: 400000);
      // 0.6M fresh at $0.30 + 0.4M cached at $0.03 + 0.5M output at $2.50
      expect(EvalCost.usd('gemini-3.5-flash-lite', u), closeTo(0.6 * 0.3 + 0.4 * 0.03 + 0.5 * 2.5, 1e-9));
    });

    test('an unknown model has no price rather than a made-up one', () {
      expect(EvalCost.usd('mystery', AiTokenUsage.zero), isNull);
    });

    test('the rates match the Worker\'s pricing.ts', () {
      final ts = File('../backend/wallet-worker/src/pricing.ts').readAsStringSync();
      for (final e in EvalCost.rates.entries) {
        final line = RegExp("'${RegExp.escape(e.key)}': \\{[^}]*\\}").firstMatch(ts)?.group(0);
        expect(line, isNotNull, reason: '${e.key} is not in pricing.ts');
        expect(line, contains('inputPerMillion: ${e.value.input.toStringAsFixed(2)}'), reason: e.key);
        expect(line, contains('outputPerMillion: ${e.value.output.toStringAsFixed(2)}'), reason: e.key);
      }
    });
  });

  group('report', () {
    test('counts scored and aspirational runs apart', () {
      final r = _report([_run('a', true), _run('b', false), _run('c', false, asp: true), _run('d', true, asp: true)]);
      expect([r.scoredPassed, r.scoredTotal], [1, 2]);
      expect([r.aspirationalPassed, r.aspirationalTotal], [1, 2]);
      expect(r.passRate, 0.5);
    });

    test('adds up the cost in rupees', () {
      final r = _report([_run('a', true, usd: 0.01), _run('b', true, usd: 0.02)]);
      expect(r.totalUsd, closeTo(0.03, 1e-12));
      expect(r.totalInr, closeTo(0.03 * 83, 1e-9));
      expect(r.inrPerRun, closeTo(0.03 * 83 / 2, 1e-9));
      expect(r.render(), contains('COST of this run: ₹2.49'));
    });

    test('says so when there is no price', () {
      expect(_report([_run('a', true, usd: null)], model: 'mystery').render(), contains('cost: unknown'));
    });

    test('latency percentiles', () {
      final r = _report([for (var i = 1; i <= 10; i++) _run('c$i', true, ms: i * 100)]);
      expect(r.latencyPercentile(0.5), 600);
      expect(r.latencyPercentile(0.9), 1000);
    });

    test('compares with a baseline and names what got worse', () {
      final base = _report([_run('a', true), _run('b', true), _run('c', false)]);
      final now = _report([_run('a', true), _run('b', false), _run('c', true)]);
      final diff = now.compareTo(base);
      expect(diff.regressed.single, startsWith('b:'));
      expect(diff.improved.single, startsWith('c:'));
      expect(now.render(baseline: base), contains('WORSE'));
    });

    test('survives being saved and loaded', () {
      final r = _report([_run('a', true), _run('b', false, usd: null)]);
      final back = EvalReport.fromJson(jsonDecode(r.toJsonString()) as Map<String, dynamic>);
      expect(back.runs.length, 2);
      expect(back.runs.last.usd, isNull);
      expect(back.passRate, r.passRate);
      expect(back.render(), r.render());
    });
  });

  group('runner (scripted model, no network)', () {
    late TestShop shop;
    setUp(() async => shop = await TestShop.open('test_eval_framework.db'));
    tearDown(() => shop.close());

    EvalCase simple(String name, {bool pass = true}) => EvalCase(
        name, 'hello', (r) => pass ? [] : ['graded as failing']);

    test('runs every case the asked number of times and records cost', () async {
      final model = ScriptedModel([for (var i = 0; i < 6; i++) Turn.answer('hi')]);
      final report = await EvalRunner(
        newAgent: () => shop.agent(model),
        model: 'gemini-3.5-flash-lite',
        thinking: 'minimal',
      ).run([simple('one'), simple('two', pass: false)], runs: 2);

      expect(report.runs.length, 4);
      expect(report.scoredPassed, 2);
      expect(report.runs.first.promptTokens, 100);
      expect(report.totalUsd, greaterThan(0));
    });

    test('stops starting new runs once the budget is spent', () async {
      final model = ScriptedModel([for (var i = 0; i < 20; i++) Turn.answer('hi')]);
      final report = await EvalRunner(
        newAgent: () => shop.agent(model),
        model: 'gemini-3.5-flash-lite',
        thinking: 'minimal',
        maxInr: 0.0001, // a single scripted run already costs more
      ).run([simple('a'), simple('b'), simple('c')], runs: 3);

      expect(report.stoppedOnBudget, isTrue);
      expect(report.runs.length, lessThan(9));
      expect(report.render(), contains('STOPPED EARLY'));
    });

    test('a conversation case replays the earlier turns before the graded one', () async {
      final model = ScriptedModel([Turn.answer('one open order'), Turn.answer('done')]);
      final report = await EvalRunner(
        newAgent: () => shop.agent(model),
        model: 'gemini-3.5-flash-lite',
        thinking: 'minimal',
      ).run([
        EvalCase('talk', 'and her price?', (r) => [], setup: const ['how many orders does meena have?']),
      ], runs: 1);

      expect(report.runs.single.passed, isTrue);
      // The second request carries the first exchange as real messages.
      expect(model.requests[1].messages.length, 4); // system, her, answer, new
      // Both messages cost, but latency is the graded one's.
      expect(report.runs.single.promptTokens, 200);
    });

    test('a case that throws is a failure, not a crash', () async {
      final model = ScriptedModel(const []); // any call fails
      final report = await EvalRunner(
        newAgent: () => shop.agent(model),
        model: 'gemini-3.5-flash-lite',
        thinking: 'minimal',
      ).run([simple('x')], runs: 1);
      expect(report.runs.single.passed, isFalse);
      expect(report.runs.single.problems.single, startsWith('threw:'));
    });

    test('--only style filtering', () async {
      final model = ScriptedModel([Turn.answer('hi')]);
      final report = await EvalRunner(
        newAgent: () => shop.agent(model),
        model: 'gemini-3.5-flash-lite',
        thinking: 'minimal',
      ).run([simple('keep me'), simple('skip me')], runs: 1, include: (c) => c.name.contains('keep'));
      expect(report.runs.map((r) => r.caseName), ['keep me']);
    });
  });

  test('every eval case has a unique name', () {
    final names = evalCases.map((c) => c.name).toList();
    expect(names.toSet().length, names.length);
  });
}
