import '../languages/languages.dart';
import 'streaming_tts_provider.dart';

/// Picks the Bulbul language code and a matching voice for a piece of text, so
/// each reply is read by a native-language voice. Language data comes from
/// [LanguageRegistry]; this class only holds the voice-compatibility rule.
class TtsVoicePlan {
  final String languageCode;
  final String speaker;

  const TtsVoicePlan(this.languageCode, this.speaker);

  /// Identity of a warm connection: same plan ⇒ same config message.
  String get key => '$languageCode|$speaker';

  static TtsVoicePlan resolve(String text, String configuredSpeaker) =>
      TtsVoiceResolver.plan(text: text, configuredSpeaker: configuredSpeaker);

  TtsConfig toConfig() => TtsConfig(targetLanguageCode: languageCode, speaker: speaker);
}

class TtsVoiceResolver {
  /// Language of a configured v4-flash voice id (`name_lang_style`), or null
  /// for legacy v3 names, which are multilingual.
  static AppLanguage? _speakerLanguage(String speaker) {
    final parts = speaker.split('_');
    if (parts.length < 3) return null;
    return LanguageRegistry.byTag(parts[1]);
  }

  static TtsVoicePlan plan({required String text, required String configuredSpeaker}) {
    final configured = _speakerLanguage(configuredSpeaker);
    final isV4Voice = configuredSpeaker.split('_').length >= 3;
    final language = LanguageDetector.detect(
      text,
      fallback: configured ?? LanguageRegistry.primary ?? LanguageRegistry.base,
    );
    // v3 names speak any language; a v4 voice only its own.
    if (!isV4Voice || configured == language) {
      return TtsVoicePlan(language.code, configuredSpeaker);
    }
    final voice = language.ttsDefaultVoice ?? LanguageRegistry.base.ttsDefaultVoice!;
    return TtsVoicePlan(language.code, voice);
  }
}
