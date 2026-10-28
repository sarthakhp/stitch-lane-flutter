import 'app_language.dart';
import 'language_registry.dart';

/// Script-based language detection. Covers every registered language (not just
/// enabled ones) so a reply in a disabled language is still read correctly.
class LanguageDetector {
  LanguageDetector._();

  /// A native script wins when it makes up at least a third of the letters
  /// (so Gujarati with a few English words stays Gujarati); otherwise English.
  /// [fallback] is returned when the text has no letters.
  static AppLanguage detect(String text, {AppLanguage? fallback}) {
    final counts = <AppLanguage, int>{};
    var latin = 0;
    for (final r in text.runes) {
      if ((r >= 0x41 && r <= 0x5A) || (r >= 0x61 && r <= 0x7A)) {
        latin++;
        continue;
      }
      for (final l in LanguageRegistry.selectable) {
        if (l.containsScript(r)) {
          counts[l] = (counts[l] ?? 0) + 1;
          break;
        }
      }
    }
    final native = counts.values.fold(0, (a, b) => a + b);
    final total = native + latin;
    if (total == 0) return fallback ?? LanguageRegistry.base;

    AppLanguage? top;
    for (final e in counts.entries) {
      if (top == null || e.value > counts[top]!) top = e.key;
    }
    if (top != null && counts[top]! * 3 >= total) return top;
    return LanguageRegistry.base;
  }
}
