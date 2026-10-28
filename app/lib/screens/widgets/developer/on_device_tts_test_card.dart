import 'package:flutter/material.dart';
import '../../../config/app_config.dart';
import '../../../domain/languages/languages.dart';
import '../../../domain/services/on_device_tts.dart';

/// Developer tool: audition the phone's built-in (free, offline) voices for
/// every supported language, to decide whether they are good enough to use
/// instead of the paid Sarvam voice for auto-play. Costs nothing.
class OnDeviceTtsTestCard extends StatefulWidget {
  const OnDeviceTtsTestCard({super.key});

  @override
  State<OnDeviceTtsTestCard> createState() => _OnDeviceTtsTestCardState();
}

class _OnDeviceTtsTestCardState extends State<OnDeviceTtsTestCard> {
  final _tts = OnDeviceTts();
  final _statuses = <String, OnDeviceVoiceStatus>{};
  List<String> _engines = const [];
  String? _playing;
  String? _message;

  static final _languages = [LanguageRegistry.base, ...LanguageRegistry.selectable];

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _tts.stop();
    super.dispose();
  }

  Future<void> _refresh() async {
    final engines = await _tts.engines();
    final statuses = <String, OnDeviceVoiceStatus>{};
    for (final l in _languages) {
      statuses[l.code] = await _tts.status(l.code);
    }
    if (!mounted) return;
    setState(() {
      _engines = engines;
      _statuses
        ..clear()
        ..addAll(statuses);
    });
  }

  Future<void> _play(AppLanguage language) async {
    setState(() {
      _playing = language.code;
      _message = null;
    });
    final ok = await _tts.speak(language.sampleText, language.code);
    if (!mounted) return;
    setState(() {
      _playing = null;
      if (!ok) {
        _message = 'The phone could not speak ${language.englishName}. Install '
            'its voice in Android Settings > Text-to-speech output.';
      }
    });
  }

  String _label(OnDeviceVoiceStatus? s) => switch (s) {
        null => 'checking…',
        OnDeviceVoiceStatus.installed => 'installed',
        OnDeviceVoiceStatus.notInstalled => 'voice data not installed',
        OnDeviceVoiceStatus.unsupported => 'not supported',
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppConfig.spacing16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.phone_android, color: theme.colorScheme.primary),
                const SizedBox(width: AppConfig.spacing8),
                Text('On-device TTS (free)', style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: AppConfig.spacing4),
            Text(
              'Audition the phone\'s built-in voices. No wallet cost.'
              '${_engines.isEmpty ? '' : ' Engine: ${_engines.join(', ')}'}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppConfig.spacing8),
            for (final l in _languages)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${l.englishName} (${l.nativeName})'),
                subtitle: Text(_label(_statuses[l.code])),
                trailing: _playing == l.code
                    ? IconButton(
                        icon: const Icon(Icons.stop),
                        onPressed: () {
                          _tts.stop();
                          setState(() => _playing = null);
                        },
                      )
                    : IconButton(
                        icon: const Icon(Icons.play_arrow),
                        onPressed: _statuses[l.code] == null ? null : () => _play(l),
                      ),
              ),
            if (_message != null) ...[
              const SizedBox(height: AppConfig.spacing4),
              Text(
                _message!,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
              ),
            ],
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(onPressed: _refresh, child: const Text('Re-check')),
            ),
          ],
        ),
      ),
    );
  }
}
