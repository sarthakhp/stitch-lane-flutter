import 'app_language.dart';
import 'definitions/english.dart';
import 'definitions/gujarati.dart';
import 'definitions/hindi.dart';

/// Single source of truth for which languages exist and which the user turned
/// on. Add a language: create `definitions/<name>.dart`, add it to
/// [selectable]. Nothing else changes.
///
/// [enabled] mirrors `AppSettings.enabledLanguages`; `SettingsState` pushes
/// changes in via [apply] so non-UI code (prompt builders, STT) can read it
/// without a BuildContext.
class LanguageRegistry {
  LanguageRegistry._();

  static const AppLanguage base = english;

  /// Languages the user can switch on, in display order.
  static const List<AppLanguage> selectable = [gujarati, hindi];

  /// Default for users who never touched the setting: today's behaviour.
  static const List<String> defaultEnabledCodes = ['gu-IN'];

  static List<AppLanguage> _enabled = const [gujarati];
  static String? _primaryCode;

  static List<AppLanguage> get enabled => _enabled;

  /// Language used for voice input: the user's pick if still enabled,
  /// otherwise the first enabled one, otherwise null (English only).
  static AppLanguage? get primary {
    for (final l in _enabled) {
      if (l.code == _primaryCode) return l;
    }
    return _enabled.isEmpty ? null : _enabled.first;
  }

  static String get sttCode => primary?.sttCode ?? base.sttCode;

  static AppLanguage? byCode(String code) {
    for (final l in [base, ...selectable]) {
      if (l.code == code) return l;
    }
    return null;
  }

  static AppLanguage? byTag(String tag) {
    for (final l in [base, ...selectable]) {
      if (l.tag == tag) return l;
    }
    return null;
  }

  /// Unknown codes (e.g. a language removed in a later release) are dropped.
  static void apply({List<String>? enabledCodes, String? primaryCode}) {
    final codes = enabledCodes ?? defaultEnabledCodes;
    _enabled = [
      for (final l in selectable)
        if (codes.contains(l.code)) l,
    ];
    _primaryCode = primaryCode;
  }
}
