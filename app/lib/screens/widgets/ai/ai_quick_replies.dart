import 'package:flutter/material.dart';

import '../../../config/app_config.dart';

/// Tappable answers under the latest assistant reply, e.g. which of two
/// customers with the same name. Tapping sends that text as her message.
class AiQuickReplies extends StatelessWidget {
  final List<String> replies;
  final bool enabled;
  final void Function(String) onTap;

  const AiQuickReplies({
    super.key,
    required this.replies,
    required this.onTap,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    if (replies.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(
        left: 16.0 + AppConfig.spacing4,
        top: AppConfig.spacing4,
        bottom: AppConfig.spacing8,
      ),
      child: Wrap(
        spacing: AppConfig.spacing8,
        runSpacing: AppConfig.spacing4,
        children: [
          for (final r in replies)
            ActionChip(
              label: Text(r),
              onPressed: enabled ? () => onTap(r) : null,
            ),
        ],
      ),
    );
  }
}
