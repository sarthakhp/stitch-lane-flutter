import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/backup_safety/sign_out_guard.dart';

void main() {
  final now = DateTime(2026, 10, 28, 12);

  SignOutGuard guard({int unsynced = 0, DateTime? last}) =>
      SignOutGuard(unsyncedChanges: unsynced, lastBackup: last, now: now);

  test('safe: recent backup and nothing waiting to sync', () {
    expect(guard(last: now.subtract(const Duration(hours: 3))).risky, isFalse);
  });

  test('risky: unsynced changes, even with a fresh backup', () {
    final g = guard(unsynced: 3, last: now.subtract(const Duration(hours: 1)));
    expect(g.risky, isTrue);
    expect(g.warning, contains('3 changes have not synced yet'));
    expect(g.warning, isNot(contains('last backup')));
  });

  test('risky: a day-old backup, with how old it is', () {
    final g = guard(last: now.subtract(const Duration(days: 3)));
    expect(g.risky, isTrue);
    expect(g.warning, contains('3 days ago'));
  });

  test('risky: never backed up', () {
    final g = guard();
    expect(g.risky, isTrue);
    expect(g.warning, contains('No backup has been made yet'));
  });

  test('one change reads in the singular', () {
    final g = guard(unsynced: 1, last: now.subtract(const Duration(hours: 1)));
    expect(g.warning, contains('1 change has not synced yet'));
  });

  test('the warning always explains what signing out does', () {
    expect(guard().warning, contains('clears everything on this phone'));
  });
}
