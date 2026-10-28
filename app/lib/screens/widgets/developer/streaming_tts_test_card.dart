import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../config/app_config.dart';
import '../../../domain/domain.dart';

/// Developer-only tool to exercise the streaming TTS path (Sarvam WebSocket)
/// with the speaker chosen in [AiModelsCard]. Real usage is billed
/// to the wallet.
class StreamingTtsTestCard extends StatefulWidget {
  const StreamingTtsTestCard({super.key});

  @override
  State<StreamingTtsTestCard> createState() => _StreamingTtsTestCardState();
}

class _StreamingTtsTestCardState extends State<StreamingTtsTestCard> {
  static const _sampleText = 'નમસ્તે, આ એક ટેસ્ટ સંદેશ છે. તમારું સ્વાગત છે.';

  final _tts = TtsService();
  final _controller = TextEditingController(text: _sampleText);
  StreamSubscription<TtsPlaybackState>? _sub;
  TtsPlaybackState _state = TtsPlaybackState.idle;

  @override
  void initState() {
    super.initState();
    _sub = _tts.stateChanges.listen((s) {
      if (mounted) setState(() => _state = s);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _tts.dispose();
    _controller.dispose();
    super.dispose();
  }

  bool get _busy =>
      _state == TtsPlaybackState.connecting ||
      _state == TtsPlaybackState.buffering ||
      _state == TtsPlaybackState.playing;

  void _toggle(String speaker) {
    if (_busy) {
      _tts.stop();
    } else {
      _tts.speak(_controller.text, speaker: speaker);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final speaker = context.watch<SettingsState>().settings.ttsSpeaker;
    final model = TtsConfig.modelForSpeaker(speaker);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppConfig.spacing16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.record_voice_over, color: theme.colorScheme.primary),
                const SizedBox(width: AppConfig.spacing8),
                Text('Streaming TTS', style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: AppConfig.spacing12),
            Text(
              'Test text-to-speech via Sarvam WebSocket ($model, $speaker). '
              'Pick the speaker in AI Models above. Uses wallet balance.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppConfig.spacing12),
            TextField(
              controller: _controller,
              minLines: 2,
              maxLines: 5,
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
            const SizedBox(height: AppConfig.spacing12),
            Row(
              children: [
                FilledButton.icon(
                  onPressed: () => _toggle(speaker),
                  icon: Icon(_busy ? Icons.stop : Icons.play_arrow),
                  label: Text(_busy ? 'Stop' : 'Play'),
                ),
                const SizedBox(width: AppConfig.spacing12),
                Text(_state.name, style: theme.textTheme.bodySmall),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
