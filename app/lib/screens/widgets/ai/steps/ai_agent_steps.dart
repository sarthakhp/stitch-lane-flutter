import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../../config/app_config.dart';
import '../../../../domain/services/ai_chat_history.dart' show ToolCallRecord;
import '../../../../domain/services/genie/genie_step.dart';
import '../../../../domain/services/genie/genie_step_labels.dart';

/// The steps the agent is taking right now, one line each, with a spinner on
/// the one in progress. Shown above the typing dots while she waits.
class AiLiveSteps extends StatelessWidget {
  final List<GenieStep> steps;
  const AiLiveSteps({super.key, required this.steps});

  @override
  Widget build(BuildContext context) {
    if (steps.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 28, bottom: AppConfig.spacing4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [for (final s in steps) _LiveStepLine(step: s)],
      ),
    );
  }
}

class _LiveStepLine extends StatelessWidget {
  final GenieStep step;
  const _LiveStepLine({required this.step});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final running = step.status == GenieStepStatus.running;
    final failed = step.status == GenieStepStatus.failed;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: running
                ? const CircularProgressIndicator(strokeWidth: 2)
                : Icon(failed ? Icons.error_outline : Icons.check,
                    size: 14, color: failed ? scheme.error : scheme.primary),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              running
                  ? GenieStepLabels.running(step.name, step.arguments)
                  : GenieStepLabels.done(step.name, step.arguments),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: failed ? scheme.error : scheme.onSurfaceVariant,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Under a finished answer: "Used 3 steps", tap to see each one and, per step,
/// the exact payload sent and what came back.
class AiStepsSummary extends StatelessWidget {
  final List<ToolCallRecord> steps;
  const AiStepsSummary({super.key, required this.steps});

  @override
  Widget build(BuildContext context) {
    if (steps.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(left: 28, bottom: AppConfig.spacing4),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          dense: true,
          visualDensity: VisualDensity.compact,
          childrenPadding: EdgeInsets.zero,
          expandedAlignment: Alignment.centerLeft,
          title: Text(
            steps.length == 1 ? 'Used 1 step' : 'Used ${steps.length} steps',
            style: text.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
          children: [for (final s in steps) _StepDetail(step: s)],
        ),
      ),
    );
  }
}

class _StepDetail extends StatelessWidget {
  final ToolCallRecord step;
  const _StepDetail({required this.step});

  static const _encoder = JsonEncoder.withIndent('  ');

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = Theme.of(context).textTheme.bodySmall?.copyWith(
          fontFamily: 'monospace',
          fontSize: 11,
          color: scheme.onSurfaceVariant,
        );
    final failed = step.response.contains('"error"');
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        dense: true,
        visualDensity: VisualDensity.compact,
        leading: Icon(failed ? Icons.error_outline : Icons.check,
            size: 14, color: failed ? scheme.error : scheme.primary),
        title: Text(
          GenieStepLabels.done(step.name, step.arguments),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppConfig.spacing8),
            margin: const EdgeInsets.only(bottom: AppConfig.spacing8),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(8),
            ),
            child: SelectableText(
              '${step.name}(${_encoder.convert(step.arguments)})\n\n→ ${step.response}',
              style: mono,
            ),
          ),
        ],
      ),
    );
  }
}
