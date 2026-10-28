import 'backup_health.dart';

/// Signing out wipes this phone's data, so before the usual two confirmations
/// we check whether anything would be lost for good: changes that never synced,
/// or no recent backup. If so the user is steered to back up first.
class SignOutGuard {
  final int unsyncedChanges;
  final DateTime? lastBackup;
  final DateTime now;

  const SignOutGuard({
    required this.unsyncedChanges,
    required this.lastBackup,
    required this.now,
  });

  /// Backups older than this count as "not safe" for signing out.
  static const freshEnough = Duration(hours: 24);

  bool get hasUnsynced => unsyncedChanges > 0;

  bool get backupIsStale =>
      lastBackup == null || now.difference(lastBackup!) >= freshEnough;

  /// True when signing out now could lose something permanently.
  bool get risky => hasUnsynced || backupIsStale;

  /// Plain-words reason shown in the "back up first" dialog.
  String get warning {
    final parts = <String>[
      if (lastBackup == null)
        'No backup has been made yet.'
      else if (backupIsStale)
        'Your last backup was ${BackupHealth.ago(now.difference(lastBackup!))}.',
      if (hasUnsynced)
        '$unsyncedChanges change${unsyncedChanges == 1 ? '' : 's'} '
            '${unsyncedChanges == 1 ? 'has' : 'have'} not synced yet.',
    ];
    return '${parts.join(' ')} Signing out clears everything on this phone, '
        'so anything not backed up would be lost.';
  }
}
