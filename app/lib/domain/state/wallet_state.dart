import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import '../../utils/app_logger.dart';

/// Read-only view of the signed-in user's AI wallet (`wallets/{uid}`), kept
/// live by a Firestore listener so every device sees the same balance.
///
/// Display only: the wallet Worker is the real enforcement and the only
/// writer. So this fails open. If the doc can't be read the UI assumes
/// funds are available and lets the Worker decide.
class WalletState extends ChangeNotifier {
  /// Must match MONTHLY_ALLOWANCE_MINOR in backend/wallet-worker/src/firestore.ts.
  static const monthlyAllowanceMinor = 2000;
  static const lowBalanceMinor = 200;

  static const emptyMessage =
      "You've used this month's free AI allowance. It resets on the 1st of "
      'next month.';

  WalletState() {
    _authSub = FirebaseAuth.instance.authStateChanges().listen(_onUser);
  }

  StreamSubscription<User?>? _authSub;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _walletSub;
  int? _balanceMinor;

  /// Null until the first read (treated as "has funds").
  int? get balanceMinor => _balanceMinor;
  bool get isEmpty => _balanceMinor != null && _balanceMinor! <= 0;
  bool get isLow =>
      !isEmpty && _balanceMinor != null && _balanceMinor! < lowBalanceMinor;

  /// "₹18.40 left" style label, or null before the first read.
  String? get label {
    final b = _balanceMinor;
    if (b == null) return null;
    final rupees = (b.clamp(0, 1 << 31)) / 100;
    return '₹${rupees.toStringAsFixed(rupees == rupees.roundToDouble() ? 0 : 2)} left';
  }

  void _onUser(User? user) {
    _walletSub?.cancel();
    _walletSub = null;
    _set(null);
    if (user == null) return;
    _walletSub = FirebaseFirestore.instance
        .collection('wallets')
        .doc(user.uid)
        .snapshots()
        .listen(
          (snap) => _set(_effectiveBalance(snap.data())),
          onError: (e) => AppLogger.warning('WalletState: listener error: $e'),
        );
  }

  /// Mirrors the Worker's lazy monthly reset: a doc from an earlier month
  /// (or no doc yet) means a fresh allowance. Uses UTC like the Worker.
  static int _effectiveBalance(Map<String, dynamic>? data) {
    final now = DateTime.now().toUtc();
    final month = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    if (data == null || data['resetMonth'] != month) {
      return monthlyAllowanceMinor;
    }
    return (data['balanceMinor'] as num?)?.toInt() ?? monthlyAllowanceMinor;
  }

  void _set(int? value) {
    if (value == _balanceMinor) return;
    _balanceMinor = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _walletSub?.cancel();
    super.dispose();
  }
}
