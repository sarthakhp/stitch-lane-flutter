import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/state/wallet_state.dart';

void main() {
  final may = DateTime.utc(2026, 5, 10);

  test('no wallet doc means a fresh default allowance', () {
    expect(WalletState.effectiveBalance(null, now: may), 5000);
  });

  test('doc from an earlier month resets to the allowance', () {
    final data = {'resetMonth': '2026-04', 'balanceMinor': 12};
    expect(WalletState.effectiveBalance(data, now: may), 5000);
  });

  test('current-month doc keeps its balance', () {
    final data = {'resetMonth': '2026-05', 'balanceMinor': 1234};
    expect(WalletState.effectiveBalance(data, now: may), 1234);
  });

  test('per-user allowance override applies on reset', () {
    final data = {
      'resetMonth': '2026-04',
      'balanceMinor': 0,
      'allowanceMinor': 10000,
    };
    expect(WalletState.effectiveBalance(data, now: may), 10000);
  });
}
