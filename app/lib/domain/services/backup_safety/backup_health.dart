import '../drive_auth_service.dart' show DriveAuthException;

enum BackupLevel { ok, warning, critical }

/// What the one main button on the backup card does.
enum BackupAction { backupNow, reconnectDrive }

/// "Is my data safe in the cloud?", decided in one place from the last backup
/// record. The home card only renders this; it has no rules of its own.
class BackupHealth {
  final BackupLevel level;
  final String title;
  final String detail;
  final BackupAction action;
  final String actionLabel;

  /// Auto backup is off while the data is stale, so the card also offers to
  /// turn it back on (always the case after a restore, which switches it off).
  final bool offerAutoBackup;

  /// The failure has lasted long enough to be worth an alert to the developer
  /// (see [BackupAlertPolicy]).
  final bool repeatedFailure;

  const BackupHealth({
    required this.level,
    required this.title,
    required this.detail,
    this.action = BackupAction.backupNow,
    this.actionLabel = 'Back up now',
    this.offerAutoBackup = false,
    this.repeatedFailure = false,
  });

  static const ok = BackupHealth(
    level: BackupLevel.ok,
    title: 'Backup is up to date',
    detail: '',
  );

  bool get needsAttention => level != BackupLevel.ok;

  static const _staleAfter = Duration(hours: 24);
  static const _veryStaleAfter = Duration(hours: 72);

  /// A failure is "repeated" once there has been no good backup for a day: the
  /// app retries every few hours, so one miss is noise and a day of misses is
  /// a real problem.
  static const repeatedFailureAfter = Duration(hours: 24);

  static BackupHealth evaluate({
    required DateTime? lastBackup,
    required String? status,
    required String? error,
    required bool autoBackupEnabled,
    required DateTime now,
  }) {
    final age = lastBackup == null ? null : now.difference(lastBackup);
    final stale = age == null || age >= _staleAfter;
    final autoOff = !autoBackupEnabled && stale;

    if (status == 'failed' && DriveAuthException.matches(error)) {
      return BackupHealth(
        level: BackupLevel.critical,
        title: 'Sign in to keep backups safe',
        detail: _lastGood(age,
            'Google Drive needs you to sign in again before it can back up.'),
        action: BackupAction.reconnectDrive,
        actionLabel: 'Sign in & back up',
        offerAutoBackup: autoOff,
        repeatedFailure: age == null || age >= repeatedFailureAfter,
      );
    }

    if (status == 'failed') {
      final repeated = age == null || age >= repeatedFailureAfter;
      return BackupHealth(
        level: BackupLevel.critical,
        title: repeated ? 'Backups keep failing' : 'Last backup failed',
        detail: _lastGood(age, _short(error)),
        offerAutoBackup: autoOff,
        repeatedFailure: repeated,
      );
    }

    if (age == null) {
      return BackupHealth(
        level: BackupLevel.critical,
        title: 'No backup yet',
        detail: 'Back up your data so a lost or broken phone loses nothing.',
        offerAutoBackup: autoOff,
      );
    }

    if (age >= _veryStaleAfter) {
      return BackupHealth(
        level: BackupLevel.critical,
        title: autoBackupEnabled ? 'Backup is overdue' : 'Auto backup is off',
        detail: _lastGood(age, ''),
        offerAutoBackup: autoOff,
      );
    }

    if (status == 'partial') {
      return BackupHealth(
        level: BackupLevel.warning,
        title: 'Backup is incomplete',
        detail: 'Your data is saved but some photos or recordings did not '
            'upload. ${_lastGood(age, '')}'.trim(),
        offerAutoBackup: autoOff,
      );
    }

    if (age >= _staleAfter) {
      return BackupHealth(
        level: BackupLevel.warning,
        title: autoBackupEnabled ? 'Backup is a day old' : 'Auto backup is off',
        detail: _lastGood(age, ''),
        offerAutoBackup: autoOff,
      );
    }

    return ok;
  }

  static String _lastGood(Duration? age, String prefix) {
    final line = age == null
        ? 'There is no successful backup yet.'
        : 'Last good backup: ${ago(age)}.';
    return prefix.isEmpty ? line : '$prefix $line';
  }

  static String _short(String? error) {
    final text = (error ?? '').trim();
    if (text.isEmpty) return 'Something went wrong while backing up.';
    return text.length > 120 ? '${text.substring(0, 117)}...' : text;
  }

  /// "5 min ago", "7 hours ago", "3 days ago".
  static String ago(Duration age) {
    if (age.inMinutes < 1) return 'just now';
    if (age.inMinutes < 60) return '${age.inMinutes} min ago';
    if (age.inHours < 48) return '${age.inHours} hours ago';
    return '${age.inDays} days ago';
  }
}
