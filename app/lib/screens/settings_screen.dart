import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../config/app_config.dart';
import '../presentation/presentation.dart';
import '../utils/device_identity.dart';
import 'widgets/settings/due_date_warning_card.dart';
import 'widgets/settings/languages_card.dart';
import 'widgets/settings/notification_settings_card.dart';
import 'widgets/settings/measurement_fields_card.dart';
import 'widgets/settings/common_headings_card.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: const CustomAppBar(
        title: Text('Settings'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppConfig.spacing16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DueDateWarningCard(),
                SizedBox(height: AppConfig.spacing24),
                NotificationSettingsCard(),
                SizedBox(height: AppConfig.spacing24),
                LanguagesCard(),
                SizedBox(height: AppConfig.spacing24),
                MeasurementFieldsCard(),
                SizedBox(height: AppConfig.spacing24),
                CommonHeadingsCard(),
                SizedBox(height: AppConfig.spacing24),
                _DeviceIdReveal(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Long-press to see this device's ID, for granting it Developer-tools
/// access remotely (see DevAccessService). Purely a support/debug aid — no
/// effect on any business logic.
class _DeviceIdReveal extends StatelessWidget {
  const _DeviceIdReveal();

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onLongPress: () => _showDeviceId(context),
      child: const Center(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: AppConfig.spacing8),
          child: Text(
            'Stitch Genie',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ),
      ),
    );
  }

  Future<void> _showDeviceId(BuildContext context) async {
    final id = await DeviceIdentity.getId();
    if (!context.mounted) return;
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Device ID'),
        content: SelectableText(id),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: id));
              Navigator.pop(context);
            },
            child: const Text('Copy'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}
