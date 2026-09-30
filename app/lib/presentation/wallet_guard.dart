import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../domain/state/wallet_state.dart';

/// Pre-flight AI-allowance gate, same shape as [ConnectivityGuard]: call it
/// at an AI entry point before recording or sending, so the user learns the
/// allowance is used up before speaking a whole message, not after.
class WalletGuard {
  const WalletGuard._();

  /// Returns `true` if the caller should proceed. When the wallet is empty,
  /// shows [WalletState.emptyMessage] and returns `false`.
  static bool ensureFunds(BuildContext context) {
    if (!context.read<WalletState>().isEmpty) return true;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text(WalletState.emptyMessage)),
    );
    return false;
  }
}
