import 'backup_health.dart';

/// When a broken backup is worth telling the developer about. The in-app card
/// already tells the user; this is for the people who can fix a cause that
/// retrying will not (an expired Drive grant, a bug, a full Drive).
///
/// Pure so the rules can be tested; [BackupAlerts] does the reporting.
class BackupAlertPolicy {
  BackupAlertPolicy._();

  /// Report at most once per this long per device, however often the check runs.
  static const cooldown = Duration(hours: 24);

  /// A Drive sign-in problem is reported only after this long, since the user
  /// can usually fix it in one tap when they next open the app.
  static const reauthGrace = Duration(hours: 72);

  static bool shouldReport({
    required BackupHealth health,
    required DateTime? lastBackup,
    required String? error,
    required DateTime now,
    required DateTime? lastReportedAt,
  }) {
    if (lastReportedAt != null && now.difference(lastReportedAt) < cooldown) {
      return false;
    }
    if (!health.repeatedFailure) return false;
    if (health.action == BackupAction.reconnectDrive) {
      // Only if it has been this way for days.
      return lastBackup == null || now.difference(lastBackup) >= reauthGrace;
    }
    return true;
  }
}
