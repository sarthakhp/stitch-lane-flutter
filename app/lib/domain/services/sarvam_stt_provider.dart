import '../languages/languages.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../../utils/app_logger.dart';
import 'ai_gateway/ai_gateway.dart';
import 'ai_gateway/audio_duration_probe.dart';
import 'ai_gateway/usage_event.dart';
import 'ai_gateway/wallet_worker_client.dart';
import 'stt_provider.dart';

class SarvamSttProvider implements SttProvider {
  final String model;
  final String languageCode;
  final String mode;

  /// [languageCode] defaults to the user's primary language (Settings).
  SarvamSttProvider({
    this.model = 'saaras:v4',
    String? languageCode,
    this.mode = 'codemix',
  }) : languageCode = languageCode ?? LanguageRegistry.sttCode;

  @override
  Future<String?> transcribe(String audioFilePath) async {
    final audioFile = File(audioFilePath);
    if (!await audioFile.exists()) {
      throw Exception('Audio file not found: $audioFilePath');
    }

    AppLogger.info('Sarvam STT: starting transcription for $audioFilePath');

    // Probe duration BEFORE the network call. Sarvam bills per audio second
    // and doesn't return the duration in its response, so we measure it
    // client-side.
    final audioInputMs = await AudioDurationProbe.probeMs(audioFilePath);

    // Worker bills from this duration, so an unmeasurable file can't be sent.
    if (audioInputMs == null || audioInputMs <= 0) {
      throw Exception('Could not measure audio duration for $audioFilePath');
    }

    final sw = Stopwatch()..start();
    Map<String, dynamic> json;
    try {
      json = await WalletWorkerClient.instance.sttBatch(
        audioBase64: base64Encode(await audioFile.readAsBytes()),
        mimeType: _mimeFor(audioFilePath),
        audioDurationMs: audioInputMs,
        model: model,
        languageCode: languageCode,
        mode: mode,
      );
    } catch (e) {
      sw.stop();
      final code = e is TimeoutException
          ? 'timeout'
          : e is SocketException
              ? 'network'
              : e is WorkerHttpException
                  ? 'http_${e.statusCode}'
                  : 'error';
      AppLogger.error('Sarvam STT via Worker failed', e);
      await AiGateway.instance.recorder.recordCall(
        callerTag: UsageCallerTags.sttBatch,
        provider: UsageProvider.sarvam,
        model: model,
        kind: UsageKind.stt,
        audioInputMs: audioInputMs,
        durationMs: sw.elapsedMilliseconds,
        errorCode: code,
      );
      rethrow;
    }
    sw.stop();

    final transcript = json['transcript'] as String? ?? '';

    // Record success — even if transcript is empty, the call still cost
    // money and the dashboard should reflect that.
    await AiGateway.instance.recorder.recordCall(
      callerTag: UsageCallerTags.sttBatch,
      provider: UsageProvider.sarvam,
      model: model,
      kind: UsageKind.stt,
      audioInputMs: audioInputMs,
      durationMs: sw.elapsedMilliseconds,
    );

    if (transcript.isEmpty) {
      AppLogger.warning('Sarvam STT: empty transcript returned');
      return null;
    }

    AppLogger.info('Sarvam STT: transcription successful (${transcript.length} chars)');
    return transcript;
  }

  static String _mimeFor(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.wav')) return 'audio/wav';
    if (lower.endsWith('.mp3')) return 'audio/mpeg';
    if (lower.endsWith('.aac')) return 'audio/aac';
    if (lower.endsWith('.ogg')) return 'audio/ogg';
    return 'audio/mp4';
  }
}
