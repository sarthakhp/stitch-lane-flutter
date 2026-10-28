import 'dart:typed_data';

class TtsAudioChunk {
  final Uint8List audioBytes;
  final String contentType;

  const TtsAudioChunk({required this.audioBytes, required this.contentType});
}

enum StreamingTtsEvent { connected, disconnected, error, completed }

class StreamingTtsEventData {
  final StreamingTtsEvent event;
  final String? message;

  const StreamingTtsEventData(this.event, {this.message});

  @override
  String toString() => 'StreamingTtsEventData($event, $message)';
}

class TtsConfig {
  /// Default voice: a Bulbul v4-flash Gujarati persona.
  static const String defaultSpeaker = 'pooja_gu_conversational';
  static const String modelV3 = 'bulbul:v3';
  static const String modelV4Flash = 'bulbul:v4-flash';

  final String targetLanguageCode;
  final String speaker;
  final String? _modelOverride;
  final int speechSampleRate;
  final String outputAudioCodec;

  /// [model] defaults to whichever Bulbul model [speaker] belongs to.
  const TtsConfig({
    this.targetLanguageCode = 'gu-IN',
    this.speaker = defaultSpeaker,
    String? model,
    this.speechSampleRate = 22050,
    this.outputAudioCodec = 'pcm',
  }) : _modelOverride = model;

  String get model => _modelOverride ?? modelForSpeaker(speaker);

  /// v4-flash voice IDs look like `name_lang_style` (e.g. `pooja_gu_customer`);
  /// v3 speakers are bare names (e.g. `shubh`) and are invalid on v4-flash,
  /// so the speaker ID alone decides the model. Keeps old saved speakers working.
  static String modelForSpeaker(String speaker) =>
      speaker.contains('_') ? modelV4Flash : modelV3;

  /// v3 calls the language field `target_language_code` and takes `pcm`;
  /// v4-flash uses `language_code` and the `linear16` codec name (both raw
  /// signed 16-bit PCM, which is what the player expects).
  Map<String, dynamic> toWsJson() {
    final v4 = model == modelV4Flash;
    return {
      v4 ? 'language_code' : 'target_language_code': targetLanguageCode,
      'speaker': speaker,
      'output_audio_codec':
          v4 && outputAudioCodec == 'pcm' ? 'linear16' : outputAudioCodec,
      'speech_sample_rate': speechSampleRate,
    };
  }
}

abstract class StreamingTtsProvider {
  Future<void> connect({TtsConfig config = const TtsConfig()});

  void sendConfig(TtsConfig config);

  void sendText(String textChunk);

  void sendFlush();

  Future<void> close();

  Stream<TtsAudioChunk> get audioChunks;

  Stream<StreamingTtsEventData> get events;

  bool get isConnected;
}
