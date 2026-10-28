import '../app_language.dart';

/// Always-on base language; not selectable and never listed in prompts as an
/// "extra" language.
const english = AppLanguage(
  code: 'en-IN',
  tag: 'en',
  englishName: 'English',
  nativeName: 'English',
  sttCode: 'en-IN',
  sampleText: 'Hello, this is a test message.',
  ttsDefaultVoice: 'roopa_en_conversational',
);
