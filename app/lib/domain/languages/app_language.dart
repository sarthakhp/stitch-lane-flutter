/// One supported language. Everything language-specific in the app (speech
/// codes, TTS voices, LLM vocabulary, script detection) lives here, so adding
/// a language is one new const + one line in [LanguageRegistry.selectable].
class AppLanguage {
  /// BCP-47 code, e.g. `gu-IN`. Stored in settings.
  final String code;

  /// Short tag used inside Sarvam voice ids (`pooja_gu_conversational`).
  final String tag;

  /// Used inside LLM prompts.
  final String englishName;

  /// Shown in the UI picker and as a script hint in prompts.
  final String nativeName;

  /// Inclusive Unicode ranges of this language's script. Empty for Latin
  /// languages, which are detected as "whatever isn't a native script".
  final List<(int, int)> scriptRanges;

  /// Language code sent to speech-to-text.
  final String sttCode;

  /// Bulbul v4-flash voice id, or null when TTS isn't available yet (the
  /// English voice is used instead).
  final String? ttsDefaultVoice;

  /// Short sentence used to audition a voice for this language.
  final String sampleText;

  /// Transliterated English terms (as an STT model writes them in this
  /// script) → the English term. Only terms that should become English.
  final Map<String, String> nativeToEnglish;

  /// Genuine native garment/sewing nouns that must stay in native script.
  final List<String> keepNativeExamples;

  const AppLanguage({
    required this.code,
    required this.tag,
    required this.englishName,
    required this.nativeName,
    required this.sttCode,
    required this.sampleText,
    this.scriptRanges = const [],
    this.ttsDefaultVoice,
    this.nativeToEnglish = const {},
    this.keepNativeExamples = const [],
  });

  bool containsScript(int rune) {
    for (final (lo, hi) in scriptRanges) {
      if (rune >= lo && rune <= hi) return true;
    }
    return false;
  }
}
