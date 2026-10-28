import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../backend/backend.dart';
import '../../../config/app_config.dart';
import '../../../domain/domain.dart';
import '../../../domain/languages/languages.dart';

/// Lets the user choose which languages besides English the app should handle.
/// Only selected languages are mentioned to the AI (transcription, formatting,
/// extraction prompts) and used for voice input. English is always on.
class LanguagesCard extends StatelessWidget {
  const LanguagesCard({super.key});

  Future<void> _save(BuildContext context, AppSettings next) async {
    await SettingsService.updateSettings(
      context.read<SettingsState>(),
      context.read<SettingsRepository>(),
      next,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = context.watch<SettingsState>().settings;
    final enabled = settings.enabledLanguages;
    final enabledLanguages = [
      for (final l in LanguageRegistry.selectable)
        if (enabled.contains(l.code)) l,
    ];
    final primary = LanguageRegistry.primary;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppConfig.spacing16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.translate, color: theme.colorScheme.primary),
                const SizedBox(width: AppConfig.spacing8),
                Text('Languages', style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: AppConfig.spacing4),
            Text(
              'English is always on. Pick the other languages you speak or '
              'write in; the AI only handles the ones selected here.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppConfig.spacing8),
            for (final language in LanguageRegistry.selectable)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(language.englishName),
                subtitle: Text(language.nativeName),
                value: enabled.contains(language.code),
                onChanged: (on) {
                  final next = on
                      ? [...enabled, language.code]
                      : enabled.where((c) => c != language.code).toList();
                  _save(context, settings.copyWith(enabledLanguages: next));
                },
              ),
            if (enabledLanguages.length > 1) ...[
              const SizedBox(height: AppConfig.spacing8),
              Text(
                'Voice input language',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppConfig.spacing4),
              DropdownButtonFormField<String>(
                initialValue: primary?.code,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  for (final l in enabledLanguages)
                    DropdownMenuItem(value: l.code, child: Text(l.englishName)),
                ],
                onChanged: (code) {
                  if (code != null) {
                    _save(context, settings.copyWith(primaryLanguage: code));
                  }
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}
