import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../../backend/backend.dart';
import '../../../config/app_config.dart';
import '../../../domain/services/backup_safety/backup_drill_service.dart';

/// "Check my backup": reads the cloud backup the way a restore would and says
/// whether it is good, without changing anything on the phone.
class BackupDrillTile extends StatefulWidget {
  const BackupDrillTile({super.key});

  @override
  State<BackupDrillTile> createState() => _BackupDrillTileState();
}

class _BackupDrillTileState extends State<BackupDrillTile> {
  StoredDrill? _last;
  bool _running = false;
  String? _unreachable;

  @override
  void initState() {
    super.initState();
    BackupDrillService.last().then((d) {
      if (mounted) setState(() => _last = d);
    });
  }

  Future<void> _check() async {
    setState(() {
      _running = true;
      _unreachable = null;
    });
    final customerRepo = context.read<CustomerRepository>();
    final orderRepo = context.read<OrderRepository>();
    try {
      final customers = await customerRepo.getAllCustomers();
      final orders = await orderRepo.getAllOrders();
      final result = await BackupDrillService.run(
        localCustomers: customers.length,
        localOrders: orders.length,
      );
      if (!mounted) return;
      setState(() {
        if (result == null) {
          _unreachable = 'Could not reach Google Drive. Check your internet '
              'and that you are signed in to Drive.';
        } else {
          _last = result;
        }
      });
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final last = _last;
    final line = _unreachable ??
        (last == null
            ? 'Not checked yet. This reads your cloud backup the way a restore '
                'would, and changes nothing.'
            : '${last.summary}\nChecked ${DateFormat('d MMM, h:mm a').format(last.at)}');
    final bad = _unreachable != null || (last != null && !last.ok);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppConfig.spacing16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  bad ? Icons.error_outline : Icons.verified_outlined,
                  color: bad ? scheme.error : scheme.primary,
                ),
                const SizedBox(width: AppConfig.spacing8),
                Text('Check my backup', style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: AppConfig.spacing8),
            Text(
              line,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: bad ? scheme.error : scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppConfig.spacing12),
            OutlinedButton.icon(
              onPressed: _running ? null : _check,
              icon: _running
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.fact_check_outlined),
              label: Text(_running ? 'Checking...' : 'Check now'),
            ),
          ],
        ),
      ),
    );
  }
}
