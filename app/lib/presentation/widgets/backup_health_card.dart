import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../backend/backend.dart';
import '../../config/app_config.dart';
import '../../domain/domain.dart';
import '../../domain/services/backup_safety/auto_backup_toggle.dart';
import '../../domain/services/backup_safety/backup_health.dart';
import '../../domain/state/sync_state.dart';
import '../backup_flow.dart';

/// "Is my data safe in the cloud?" banner on the home screen. It only draws
/// what [BackupHealth] decides, and hides itself while backups are healthy.
///
/// The main button runs the shared [runManualBackup] flow (or reconnects Google
/// Drive first when sign-in is the problem). When auto backup is off and the
/// data has gone stale, which is always the case after a restore, a second
/// button turns it back on in one tap.
class BackupHealthCard extends StatefulWidget {
  const BackupHealthCard({super.key});

  @override
  State<BackupHealthCard> createState() => _BackupHealthCardState();
}

class _BackupHealthCardState extends State<BackupHealthCard> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() task) async {
    setState(() => _busy = true);
    try {
      await task();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _backupNow() => _run(() => runManualBackup(context));

  /// A plain "Back up now" would hit the same dead Drive token, so reconnect
  /// first (touches only the Drive grant, never the app session or local data).
  Future<void> _reconnectAndBackup() => _run(() async {
        final reconnected = await DriveAuthService.reconnect();
        if (!reconnected) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Google Drive sign-in cancelled. Your data and '
                    'app sign-in are untouched.'),
              ),
            );
          }
          return;
        }
        if (!mounted) return;
        await runManualBackup(context);
      });

  Future<void> _turnOnAuto() => _run(() async {
        final state = context.read<SettingsState>();
        final repo = context.read<SettingsRepository>();
        await AutoBackupToggle.turnOn(state, repo);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Auto backup is on again.')),
        );
      });

  @override
  Widget build(BuildContext context) {
    // A reader device doesn't own the cloud backup, so never nudge it.
    final canWrite = context.select<SyncState, bool>((s) => s.canWrite);
    if (!canWrite) return const SizedBox.shrink();

    // A brand-new account has nothing to lose yet.
    final hasData = context.watch<OrderState>().orders.isNotEmpty ||
        context.watch<CustomerState>().customers.isNotEmpty;
    if (!hasData) return const SizedBox.shrink();

    return Consumer<SettingsState>(
      builder: (context, state, _) {
        final s = state.settings;
        final health = BackupHealth.evaluate(
          lastBackup: state.lastBackupTime,
          status: s.lastBackupStatus,
          error: s.lastBackupError,
          autoBackupEnabled: s.autoBackupEnabled,
          now: DateTime.now(),
        );
        if (!health.needsAttention) return const SizedBox.shrink();

        final scheme = Theme.of(context).colorScheme;
        final theme = Theme.of(context);
        final critical = health.level == BackupLevel.critical;
        final bg = critical ? scheme.errorContainer : Colors.amber.shade100;
        final fg = critical ? scheme.onErrorContainer : Colors.amber.shade900;

        final mainPressed = switch (health.action) {
          BackupAction.backupNow => _backupNow,
          BackupAction.reconnectDrive => _reconnectAndBackup,
        };

        return Card(
          color: bg,
          margin: const EdgeInsets.only(bottom: AppConfig.spacing16),
          elevation: 0,
          child: Padding(
            padding: const EdgeInsets.all(AppConfig.spacing12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      critical ? Icons.cloud_off_outlined : Icons.cloud_outlined,
                      color: fg,
                      size: 28,
                    ),
                    const SizedBox(width: AppConfig.spacing12),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            health.title,
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: fg,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (health.detail.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              health.detail,
                              style: theme.textTheme.bodySmall?.copyWith(color: fg),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: AppConfig.spacing8),
                    TextButton(
                      onPressed: _busy ? null : mainPressed,
                      style: TextButton.styleFrom(foregroundColor: fg),
                      child: _busy
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: fg,
                              ),
                            )
                          : Text(health.actionLabel),
                    ),
                  ],
                ),
                if (health.offerAutoBackup)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _busy ? null : _turnOnAuto,
                      style: TextButton.styleFrom(foregroundColor: fg),
                      icon: const Icon(Icons.autorenew, size: 18),
                      label: const Text('Turn on auto backup'),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
