import 'language_registry.dart';

/// Prompt fragments derived from the languages the user enabled, so prompts
/// never mention a language the user didn't select.
class LanguagePrompts {
  LanguagePrompts._();

  static bool get hasNative => LanguageRegistry.enabled.isNotEmpty;

  static String _list(List<String> items, String conj) {
    if (items.length <= 1) return items.join();
    return '${items.sublist(0, items.length - 1).join(', ')} $conj ${items.last}';
  }

  /// "English", "English and Gujarati", "English, Gujarati and Hindi".
  static String get names => _list([
        LanguageRegistry.base.englishName,
        ...LanguageRegistry.enabled.map((l) => l.englishName),
      ], 'and');

  /// "English + Gujarati + Hindi".
  static String get namesPlus => [
        LanguageRegistry.base.englishName,
        ...LanguageRegistry.enabled.map((l) => l.englishName),
      ].join(' + ');

  /// "Gujarati words in Gujarati script (ગુજરાતી), Hindi words in …".
  static String get scriptRules => LanguageRegistry.enabled
      .map((l) => '${l.englishName} words in ${l.englishName} script (${l.nativeName})')
      .join(', ');

  /// "Gujarati and Hindi" (native languages only).
  static String get nativeNames =>
      _list(LanguageRegistry.enabled.map((l) => l.englishName).toList(), 'and');

  /// Transliterated-English → English glossary across enabled languages.
  static String get glossary => LanguageRegistry.enabled
      .expand((l) => l.nativeToEnglish.entries)
      .map((e) => '${e.key} → ${e.value}')
      .join(', ');

  /// Native garment nouns that must stay in native script.
  static String get keepNativeExamples =>
      LanguageRegistry.enabled.expand((l) => l.keepNativeExamples).join(', ');
}
