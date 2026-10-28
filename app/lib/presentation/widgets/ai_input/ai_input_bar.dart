import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../config/app_config.dart';
import '../../../domain/state/wallet_state.dart';

/// Text-mode bar with mic + text field + send button. The mic is purely a
/// trigger — callers wire it however they want (inline voice swap via
/// [AiInputArea], or a modal bottom sheet, or anything else).
///
/// [inline] = false (default) is for chat-style screens where the bar lives
/// stuck to the bottom of the viewport — adds safe-area bottom padding and a
/// top divider so the bar reads as the page footer. [inline] = true is for
/// screens that embed the bar mid-column with their own content below
/// (e.g. the order-creator refinement section followed by a CTA) — drops the
/// safe-area padding and the top divider for visual continuity.
class AiInputBar extends StatelessWidget {
  final TextEditingController controller;
  final bool isLoading;
  final void Function(String) onSend;
  final VoidCallback onMicTap;

  /// Press-and-hold on the mic: start talking now, release to send. The
  /// parent has to catch the release, since this bar is swapped out for the
  /// recording UI as soon as the hold begins.
  final VoidCallback? onMicHoldStart;
  final bool inline;

  /// Placeholder shown when the field is empty.
  final String hintText;

  const AiInputBar({
    super.key,
    required this.controller,
    required this.isLoading,
    required this.onSend,
    required this.onMicTap,
    this.onMicHoldStart,
    this.inline = false,
    this.hintText = 'Ask anything...',
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // Allowance used up: disable up front instead of letting a send bounce.
    final outOfFunds = context.select<WalletState, bool>((w) => w.isEmpty);
    final disabled = isLoading || outOfFunds;
    return Container(
      padding: EdgeInsets.only(
        left: AppConfig.spacing12,
        right: AppConfig.spacing4,
        top: AppConfig.spacing8,
        bottom: inline
            ? AppConfig.spacing8
            : (MediaQuery.of(context).viewInsets.bottom > 0
                    ? 0.0
                    : MediaQuery.of(context).padding.bottom) +
                AppConfig.spacing8,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: inline
            ? null
            : Border(top: BorderSide(color: colorScheme.outlineVariant)),
      ),
      child: Row(
        children: [
          _MicButton(
            onTap: disabled ? null : onMicTap,
            onHoldStart: disabled ? null : onMicHoldStart,
            colorScheme: colorScheme,
          ),
          const SizedBox(width: AppConfig.spacing4),
          Expanded(
            child: TextField(
              controller: controller,
              decoration: InputDecoration(
                hintText:
                    outOfFunds ? 'Monthly AI allowance used up' : hintText,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
                filled: true,
                fillColor: colorScheme.surfaceContainerHighest,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: AppConfig.spacing16,
                  vertical: AppConfig.spacing12,
                ),
              ),
              textInputAction: TextInputAction.send,
              onSubmitted: onSend,
              enabled: !disabled,
              maxLines: null,
            ),
          ),
          const SizedBox(width: AppConfig.spacing4),
          IconButton.filled(
            onPressed: disabled ? null : () => onSend(controller.text),
            icon: const Icon(Icons.send),
          ),
        ],
      ),
    );
  }
}

class _MicButton extends StatelessWidget {
  final VoidCallback? onTap;
  final VoidCallback? onHoldStart;
  final ColorScheme colorScheme;

  const _MicButton({
    required this.onTap,
    required this.onHoldStart,
    required this.colorScheme,
  });

  @override
  Widget build(BuildContext context) {
    const size = 40.0;
    const borderWidth = 1.5;
    return GestureDetector(
      onTap: onTap,
      onLongPressStart: onHoldStart == null ? null : (_) => onHoldStart!(),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              colorScheme.primary,
              colorScheme.tertiary,
            ],
          ),
        ),
        child: Container(
          margin: const EdgeInsets.all(borderWidth),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: colorScheme.surface,
          ),
          child: Icon(
            Icons.mic,
            size: 20,
            color: onTap != null
                ? colorScheme.primary
                : colorScheme.onSurface.withValues(alpha: 0.38),
          ),
        ),
      ),
    );
  }
}
