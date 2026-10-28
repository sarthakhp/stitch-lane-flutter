import '../../../backend/backend.dart';
import '../../state/settings_state.dart';
import '../auto_backup_service.dart';
import '../settings_service.dart';

/// Turns scheduled backups on from anywhere (the home card, after a restore),
/// the same way the Settings switch does: save the setting, then schedule.
class AutoBackupToggle {
  AutoBackupToggle._();

  static Future<void> turnOn(
    SettingsState state,
    SettingsRepository repository,
  ) async {
    final updated = state.settings.copyWith(autoBackupEnabled: true);
    await SettingsService.updateSettings(state, repository, updated);
    await AutoBackupService.scheduleAutoBackup(updated.autoBackupTime);
  }
}
