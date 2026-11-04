import 'package:stitch_lane_app/domain/services/ai_chat_history.dart';
import 'package:stitch_lane_app/domain/services/ai_chat_models.dart';
import 'package:stitch_lane_app/domain/services/genie/genie_agent.dart';
import 'package:stitch_lane_app/domain/services/genie/history_replay.dart';

import '../live/genie_eval_cases.dart';
import 'eval_cost.dart';
import 'eval_report.dart';

/// Runs eval cases against an agent and turns the results into an
/// [EvalReport]: pass or fail with the grader's reasons, latency, calls,
/// tokens and what it all would have cost.
///
/// A case with [EvalCase.setup] messages is a conversation: each earlier
/// message is sent first, every answer is saved and replayed to the next one
/// exactly as the app does, and only the last message is graded. The cost of
/// those earlier messages is counted.
class EvalRunner {
  final GenieAgent Function() newAgent;
  final String model;
  final String thinking;

  /// Stop starting new runs once the total passes this many rupees.
  final double? maxInr;

  /// Called after every run, for progress output.
  final void Function(EvalRun run)? onRun;

  EvalRunner({
    required this.newAgent,
    required this.model,
    required this.thinking,
    this.maxInr,
    this.onRun,
  });

  Future<EvalReport> run(
    List<EvalCase> cases, {
    required int runs,
    bool Function(EvalCase c)? include,
  }) async {
    final done = <EvalRun>[];
    var spentUsd = 0.0;
    var stoppedOnBudget = false;

    outer:
    for (final c in cases) {
      if (include != null && !include(c)) continue;
      for (var i = 0; i < runs; i++) {
        if (maxInr != null && EvalCost.inr(spentUsd) >= maxInr!) {
          stoppedOnBudget = true;
          break outer;
        }
        final r = await _runOnce(c, i + 1);
        spentUsd += r.usd ?? 0;
        done.add(r);
        onRun?.call(r);
      }
    }
    return EvalReport(
      model: model,
      thinking: thinking,
      runsPerCase: runs,
      when: DateTime.now(),
      runs: done,
      stoppedOnBudget: stoppedOnBudget,
    );
  }

  Future<EvalRun> _runOnce(EvalCase c, int runNumber) async {
    final exchanges = <ChatExchange>[];
    var usage = AiTokenUsage.zero;
    GenieResult? last;
    List<String> problems;
    var latencyMs = 0;

    try {
      final messages = [...c.setup, c.message];
      for (var m = 0; m < messages.length; m++) {
        final message = messages[m];
        final isFinal = m == messages.length - 1;
        final sw = Stopwatch()..start();
        final r = await newAgent().run(GenieRequest(
          userMessage: message,
          canWrite: c.canWrite,
          priorMessages: HistoryReplay.build(exchanges),
          justDiscussedCustomerId: HistoryReplay.lastDiscussedCustomerId(exchanges),
        ));
        sw.stop();
        usage = usage + r.usage;
        last = r;
        if (isFinal) latencyMs = sw.elapsedMilliseconds;
        exchanges.add(ChatExchange(
          userText: message,
          assistantText: r.responseText,
          toolCalls: r.toolCalls,
          proposedActions: r.proposedActions,
          customerId: r.discussedCustomerId,
        ));
      }
      problems = c.grade(last!);
    } catch (e) {
      problems = ['threw: $e'];
    }

    return EvalRun(
      caseName: c.name,
      run: runNumber,
      aspirational: c.aspirational,
      problems: problems,
      latencyMs: latencyMs,
      modelCalls: last?.modelCalls ?? 0,
      promptTokens: usage.promptTokens,
      cachedTokens: usage.cachedTokens,
      outputTokens: (usage.totalTokens - usage.promptTokens).clamp(0, 1 << 31),
      usd: EvalCost.usd(model, usage),
      tools: [for (final t in last?.toolCalls ?? const <ToolCallRecord>[]) t.name],
      reply: last?.responseText ?? '',
    );
  }
}
