import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../domain/state/wallet_state.dart';

/// Small "₹18 left" pill for AI screens' app bars. Turns amber when low and
/// red when used up. Hidden until the first balance read.
class WalletBalanceChip extends StatelessWidget {
  const WalletBalanceChip({super.key});

  @override
  Widget build(BuildContext context) {
    final wallet = context.watch<WalletState>();
    final label = wallet.label;
    if (label == null) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    final (bg, fg) = wallet.isEmpty
        ? (scheme.errorContainer, scheme.onErrorContainer)
        : wallet.isLow
            ? (Colors.amber.shade100, Colors.brown.shade800)
            : (scheme.secondaryContainer, scheme.onSecondaryContainer);

    return Tooltip(
      message: wallet.isEmpty
          ? WalletState.emptyMessage
          : 'Free AI allowance left this month (resets on the 1st)',
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 8),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration:
            BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.auto_awesome, size: 14, color: fg),
          const SizedBox(width: 4),
          Text(label,
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w600, color: fg)),
        ]),
      ),
    );
  }
}
