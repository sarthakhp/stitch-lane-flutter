import 'package:shared_preferences/shared_preferences.dart';

import '../../../backend/backend.dart';
import '../../../utils/app_logger.dart';
import 'backup_alert_policy.dart';
import 'backup_health.dart';

/// Tells the developer (through Crashlytics, via [AppLogger.error]) when a
/// device's backups have been broken for a while, so it is noticed even if the
/// user ignores the card. Quiet by design: once a day per device, and only for
/// failures that retrying has not fixed.
class BackupAlerts {
  BackupAlerts._();

  static const _lastReportKey = 'backup_alert_last_reported';

  static Future<void> check(SettingsRepository settingsRepository) async {
    try {
      final settings = await settingsRepository.getSettings();
      final now = DateTime.now();
      final health = BackupHealth.evaluate(
        lastBackup: settings.lastBackupTime,
        status: settings.lastBackupStatus,
        error: settings.lastBackupError,
        autoBackupEnabled: settings.autoBackupEnabled,
        now: now,
      );

      final prefs = await SharedPreferences.getInstance();
      final lastMs = prefs.getInt(_lastReportKey);
      final lastReportedAt =
          lastMs == null ? null : DateTime.fromMillisecondsSinceEpoch(lastMs);

      if (!BackupAlertPolicy.shouldReport(
        health: health,
        lastBackup: settings.lastBackupTime,
        error: settings.lastBackupError,
        now: now,
        lastReportedAt: lastReportedAt,
      )) {
        return;
      }

      final sinceGood = settings.lastBackupTime == null
          ? 'never'
          : BackupHealth.ago(now.difference(settings.lastBackupTime!));
      AppLogger.error(
        'BACKUP_ALERT: backups failing, last good backup $sinceGood. '
        '${health.title}. ${settings.lastBackupError ?? ''}',
      );
      await prefs.setInt(_lastReportKey, now.millisecondsSinceEpoch);
    } catch (e) {
      // An alerting problem must never become a second problem.
      AppLogger.warning('BackupAlerts: check failed: $e');
    }
  }
}
