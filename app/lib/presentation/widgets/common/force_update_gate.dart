import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../domain/services/min_version_service.dart';

/// Full-screen "update required" block shown over the whole app when
/// [MinVersionService] says this build is too old. Otherwise returns the
/// child untouched.
class ForceUpdateGate extends StatelessWidget {
  const ForceUpdateGate({super.key, required this.child});

  final Widget child;

  static final _storeUri = Uri.parse(
    'https://play.google.com/store/apps/details?id=com.stitchlane.app',
  );

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: MinVersionService.updateRequired,
      builder: (context, message, _) {
        if (message == null) return child;
        final theme = Theme.of(context);
        return Material(
          color: theme.colorScheme.surface,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.system_update, size: 64, color: theme.colorScheme.primary),
                  const SizedBox(height: 24),
                  Text('Update required', style: theme.textTheme.headlineSmall),
                  const SizedBox(height: 12),
                  Text(message, textAlign: TextAlign.center, style: theme.textTheme.bodyLarge),
                  const SizedBox(height: 32),
                  FilledButton.icon(
                    onPressed: () => launchUrl(_storeUri, mode: LaunchMode.externalApplication),
                    icon: const Icon(Icons.shop),
                    label: const Text('Update on Play Store'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
