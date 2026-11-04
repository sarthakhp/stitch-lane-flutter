import 'dart:convert';

import 'eval_cost.dart';

/// One graded run of one case.
class EvalRun {
  final String caseName;
  final int run;
  final bool aspirational;
  final List<String> problems;
  final int latencyMs;
  final int modelCalls;
  final int promptTokens;
  final int cachedTokens;
  final int outputTokens;
  final double? usd;
  final List<String> tools;
  final String reply;

  const EvalRun({
    required this.caseName,
    required this.run,
    required this.aspirational,
    required this.problems,
    required this.latencyMs,
    required this.modelCalls,
    required this.promptTokens,
    required this.cachedTokens,
    required this.outputTokens,
    required this.usd,
    required this.tools,
    required this.reply,
  });

  bool get passed => problems.isEmpty;

  Map<String, dynamic> toJson() => {
        'case': caseName,
        'run': run,
        'aspirational': aspirational,
        'problems': problems,
        'latencyMs': latencyMs,
        'modelCalls': modelCalls,
        'promptTokens': promptTokens,
        'cachedTokens': cachedTokens,
        'outputTokens': outputTokens,
        'usd': usd,
        'tools': tools,
        'reply': reply,
      };

  factory EvalRun.fromJson(Map<String, dynamic> j) => EvalRun(
        caseName: j['case'] as String,
        run: j['run'] as int,
        aspirational: j['aspirational'] as bool? ?? false,
        problems: List<String>.from(j['problems'] as List),
        latencyMs: j['latencyMs'] as int,
        modelCalls: j['modelCalls'] as int,
        promptTokens: j['promptTokens'] as int,
        cachedTokens: j['cachedTokens'] as int,
        outputTokens: j['outputTokens'] as int,
        usd: (j['usd'] as num?)?.toDouble(),
        tools: List<String>.from(j['tools'] as List),
        reply: j['reply'] as String? ?? '',
      );
}

/// A whole eval run: every graded run, plus the numbers worth looking at.
class EvalReport {
  final String model;
  final String thinking;
  final int runsPerCase;
  final DateTime when;
  final List<EvalRun> runs;

  /// True when the run stopped early because it hit the cost budget.
  final bool stoppedOnBudget;

  const EvalReport({
    required this.model,
    required this.thinking,
    required this.runsPerCase,
    required this.when,
    required this.runs,
    this.stoppedOnBudget = false,
  });

  Iterable<EvalRun> get _scored => runs.where((r) => !r.aspirational);
  Iterable<EvalRun> get _aspirational => runs.where((r) => r.aspirational);

  int get scoredTotal => _scored.length;
  int get scoredPassed => _scored.where((r) => r.passed).length;
  double get passRate => scoredTotal == 0 ? 1 : scoredPassed / scoredTotal;
  int get aspirationalTotal => _aspirational.length;
  int get aspirationalPassed => _aspirational.where((r) => r.passed).length;

  /// Null if no run had a known price.
  double? get totalUsd {
    final priced = runs.where((r) => r.usd != null);
    if (priced.isEmpty) return null;
    return priced.fold<double>(0, (a, r) => a + r.usd!);
  }

  double? get totalInr => totalUsd == null ? null : EvalCost.inr(totalUsd!);
  double? get inrPerRun =>
      (totalInr == null || runs.isEmpty) ? null : totalInr! / runs.length;

  int get promptTokens => runs.fold(0, (a, r) => a + r.promptTokens);
  int get cachedTokens => runs.fold(0, (a, r) => a + r.cachedTokens);
  int get outputTokens => runs.fold(0, (a, r) => a + r.outputTokens);

  int latencyPercentile(double p) {
    if (runs.isEmpty) return 0;
    final sorted = runs.map((r) => r.latencyMs).toList()..sort();
    return sorted[(sorted.length * p).floor().clamp(0, sorted.length - 1)];
  }

  double get avgModelCalls => runs.isEmpty
      ? 0
      : runs.fold<int>(0, (a, r) => a + r.modelCalls) / runs.length;

  /// Pass rate per case name (scored and aspirational alike).
  Map<String, double> get passRateByCase {
    final byCase = <String, List<EvalRun>>{};
    for (final r in runs) {
      byCase.putIfAbsent(r.caseName, () => []).add(r);
    }
    return {
      for (final e in byCase.entries)
        e.key: e.value.where((r) => r.passed).length / e.value.length,
    };
  }

  /// Cases that did worse than in [baseline], and cases that did better.
  ({List<String> regressed, List<String> improved}) compareTo(
      EvalReport baseline) {
    final now = passRateByCase;
    final before = baseline.passRateByCase;
    final regressed = <String>[];
    final improved = <String>[];
    for (final e in now.entries) {
      final was = before[e.key];
      if (was == null) continue;
      if (e.value < was - 1e-9) {
        regressed.add('${e.key}: ${_pct(was)} -> ${_pct(e.value)}');
      } else if (e.value > was + 1e-9) {
        improved.add('${e.key}: ${_pct(was)} -> ${_pct(e.value)}');
      }
    }
    return (regressed: regressed, improved: improved);
  }

  static String _pct(double v) => '${(v * 100).round()}%';

  /// The summary printed at the end of a run (and kept in the saved report).
  String render({EvalReport? baseline}) {
    final b = StringBuffer()
      ..writeln('=== $model thinking=$thinking: $scoredPassed/$scoredTotal passed '
          '(${_pct(passRate)})'
          '${aspirationalTotal > 0 ? ', aspirational $aspirationalPassed/$aspirationalTotal' : ''} ===');
    if (stoppedOnBudget) {
      b.writeln('STOPPED EARLY: the cost budget was reached, so these numbers are partial.');
    }
    b
      ..writeln('runs: ${runs.length} ($runsPerCase per case)   '
          'latency p50=${latencyPercentile(0.5)}ms p90=${latencyPercentile(0.9)}ms   '
          'model calls avg=${avgModelCalls.toStringAsFixed(1)}')
      ..writeln('tokens: prompt=$promptTokens (cached=$cachedTokens) output=$outputTokens');
    final usd = totalUsd;
    if (usd == null) {
      b.writeln('cost: unknown (no price for $model)');
    } else {
      b.writeln('COST of this run: ₹${totalInr!.toStringAsFixed(2)} '
          '(\$${usd.toStringAsFixed(4)}), '
          '₹${inrPerRun!.toStringAsFixed(3)} per run');
    }

    final failing = passRateByCase.entries.where((e) => e.value < 1).toList()
      ..sort((a, c) => a.value.compareTo(c.value));
    if (failing.isNotEmpty) {
      b.writeln('\ncases below 100%:');
      for (final e in failing) {
        b.writeln('  ${_pct(e.value).padLeft(4)}  ${e.key}');
      }
    }
    if (baseline != null) {
      final diff = compareTo(baseline);
      b.writeln('\nagainst the baseline (${baseline.model}, ${_pct(baseline.passRate)}, '
          '${baseline.when.toIso8601String().substring(0, 10)}):');
      b.writeln(diff.regressed.isEmpty
          ? '  no case got worse'
          : '  WORSE:\n    ${diff.regressed.join('\n    ')}');
      if (diff.improved.isNotEmpty) {
        b.writeln('  better:\n    ${diff.improved.join('\n    ')}');
      }
    }
    return b.toString().trimRight();
  }

  Map<String, dynamic> toJson() => {
        'model': model,
        'thinking': thinking,
        'runsPerCase': runsPerCase,
        'when': when.toIso8601String(),
        'stoppedOnBudget': stoppedOnBudget,
        'runs': [for (final r in runs) r.toJson()],
      };

  String toJsonString() => const JsonEncoder.withIndent('  ').convert(toJson());

  factory EvalReport.fromJson(Map<String, dynamic> j) => EvalReport(
        model: j['model'] as String,
        thinking: j['thinking'] as String,
        runsPerCase: j['runsPerCase'] as int,
        when: DateTime.parse(j['when'] as String),
        stoppedOnBudget: j['stoppedOnBudget'] as bool? ?? false,
        runs: [
          for (final r in j['runs'] as List)
            EvalRun.fromJson(r as Map<String, dynamic>)
        ],
      );
}
