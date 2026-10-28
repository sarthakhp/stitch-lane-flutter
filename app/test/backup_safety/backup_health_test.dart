import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/backup_safety/backup_alert_policy.dart';
import 'package:stitch_lane_app/domain/services/backup_safety/backup_health.dart';
import 'package:stitch_lane_app/domain/services/drive_auth_service.dart';

void main() {
  final now = DateTime(2026, 10, 28, 12);
  DateTime ago(Duration d) => now.subtract(d);

  BackupHealth eval({
    Duration? age,
    String? status = 'success',
    String? error,
    bool auto = true,
  }) =>
      BackupHealth.evaluate(
        lastBackup: age == null ? null : ago(age),
        status: status,
        error: error,
        autoBackupEnabled: auto,
        now: now,
      );

  group('backup status', () {
    test('a recent good backup needs no attention', () {
      expect(eval(age: const Duration(hours: 3)).needsAttention, isFalse);
    });

    test('a day old is a warning, with auto backup on there is no extra offer', () {
      final h = eval(age: const Duration(hours: 30));
      expect(h.level, BackupLevel.warning);
      expect(h.title, 'Backup is a day old');
      expect(h.offerAutoBackup, isFalse);
    });

    test('a day old with auto backup off offers to turn it on', () {
      final h = eval(age: const Duration(hours: 30), auto: false);
      expect(h.title, 'Auto backup is off');
      expect(h.offerAutoBackup, isTrue);
      expect(h.action, BackupAction.backupNow);
    });

    test('after a restore (auto off, backup still fresh) she is not nagged', () {
      expect(eval(age: const Duration(hours: 2), auto: false).needsAttention, isFalse);
    });

    test('three days old is critical', () {
      expect(eval(age: const Duration(days: 4)).level, BackupLevel.critical);
    });

    test('never backed up is critical', () {
      final h = eval(age: null, status: null);
      expect(h.level, BackupLevel.critical);
      expect(h.title, 'No backup yet');
    });

    test('a single recent failure is critical but not "repeated"', () {
      final h = eval(age: const Duration(hours: 2), status: 'failed', error: 'timeout');
      expect(h.level, BackupLevel.critical);
      expect(h.title, 'Last backup failed');
      expect(h.repeatedFailure, isFalse);
    });

    test('a failure with no good backup for a day is "repeated"', () {
      final h = eval(age: const Duration(hours: 30), status: 'failed', error: 'timeout');
      expect(h.title, 'Backups keep failing');
      expect(h.repeatedFailure, isTrue);
    });

    test('a failure with no backup ever is repeated too', () {
      expect(eval(age: null, status: 'failed', error: 'x').repeatedFailure, isTrue);
    });

    test('a Drive sign-in failure offers to reconnect', () {
      final h = eval(
        age: const Duration(hours: 40),
        status: 'failed',
        error: const DriveAuthException(DriveAuthReason.needsReauth).toString(),
      );
      expect(h.action, BackupAction.reconnectDrive);
      expect(h.actionLabel, 'Sign in & back up');
    });

    test('a partial backup is a warning, critical once stale', () {
      expect(eval(age: const Duration(hours: 5), status: 'partial').level,
          BackupLevel.warning);
      expect(eval(age: const Duration(hours: 80), status: 'partial').level,
          BackupLevel.critical);
    });

    test('long error text is shortened', () {
      final h = eval(age: const Duration(hours: 1), status: 'failed', error: 'e' * 500);
      expect(h.detail.length, lessThan(200));
    });

    test('ago reads naturally', () {
      expect(BackupHealth.ago(const Duration(seconds: 20)), 'just now');
      expect(BackupHealth.ago(const Duration(minutes: 5)), '5 min ago');
      expect(BackupHealth.ago(const Duration(hours: 7)), '7 hours ago');
      expect(BackupHealth.ago(const Duration(days: 3)), '3 days ago');
    });
  });

  group('alerting the developer', () {
    bool report(BackupHealth h, {DateTime? last, DateTime? reportedAt}) =>
        BackupAlertPolicy.shouldReport(
          health: h,
          lastBackup: last,
          error: null,
          now: now,
          lastReportedAt: reportedAt,
        );

    final repeated = BackupHealth.evaluate(
        lastBackup: DateTime(2026, 10, 26),
        status: 'failed',
        error: 'boom',
        autoBackupEnabled: true,
        now: now);

    test('repeated failures are reported once a day', () {
      expect(report(repeated, last: DateTime(2026, 10, 26)), isTrue);
      expect(report(repeated, last: DateTime(2026, 10, 26), reportedAt: ago(const Duration(hours: 3))), isFalse);
      expect(report(repeated, last: DateTime(2026, 10, 26), reportedAt: ago(const Duration(hours: 25))), isTrue);
    });

    test('one-off failures and healthy backups are not reported', () {
      final once = eval(age: const Duration(hours: 2), status: 'failed', error: 'x');
      expect(report(once, last: ago(const Duration(hours: 2))), isFalse);
      expect(report(eval(age: const Duration(hours: 1)), last: ago(const Duration(hours: 1))), isFalse);
    });

    test('a Drive sign-in problem waits three days before it is reported', () {
      final reauth = BackupHealth.evaluate(
        lastBackup: ago(const Duration(hours: 40)),
        status: 'failed',
        error: const DriveAuthException(DriveAuthReason.expired).toString(),
        autoBackupEnabled: true,
        now: now,
      );
      expect(report(reauth, last: ago(const Duration(hours: 40))), isFalse);
      expect(report(reauth, last: ago(const Duration(hours: 80))), isTrue);
    });
  });
}
