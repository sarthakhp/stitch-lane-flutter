import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/constants/gemini_prompts.dart';
import 'package:stitch_lane_app/domain/languages/languages.dart';

void main() {
  tearDown(() => LanguageRegistry.apply()); // back to defaults

  group('LanguageRegistry', () {
    test('defaults to Gujarati only (existing behaviour)', () {
      LanguageRegistry.apply();
      expect(LanguageRegistry.enabled.map((l) => l.code), ['gu-IN']);
      expect(LanguageRegistry.sttCode, 'gu-IN');
    });

    test('unknown codes are dropped; none enabled means English STT', () {
      LanguageRegistry.apply(enabledCodes: ['xx-XX']);
      expect(LanguageRegistry.enabled, isEmpty);
      expect(LanguageRegistry.sttCode, 'en-IN');
    });

    test('primary honours the user pick, else first enabled', () {
      LanguageRegistry.apply(enabledCodes: ['gu-IN', 'hi-IN'], primaryCode: 'hi-IN');
      expect(LanguageRegistry.sttCode, 'hi-IN');
      LanguageRegistry.apply(enabledCodes: ['gu-IN', 'hi-IN'], primaryCode: 'mr-IN');
      expect(LanguageRegistry.sttCode, 'gu-IN');
    });
  });

  group('LanguageDetector', () {
    test('detects each script, English by default', () {
      expect(LanguageDetector.detect('નમસ્તે કેમ છો').code, 'gu-IN');
      expect(LanguageDetector.detect('आपका ऑर्डर तैयार है').code, 'hi-IN');
      expect(LanguageDetector.detect('Hello there').code, 'en-IN');
      expect(LanguageDetector.detect('તમારો order તૈયાર છે અને પેમેન્ટ બાકી છે').code, 'gu-IN');
    });

    test('no letters uses the fallback', () {
      expect(LanguageDetector.detect('123 ?', fallback: LanguageRegistry.selectable.first).code, 'gu-IN');
    });
  });

  group('prompts only mention enabled languages', () {
    test('Gujarati only', () {
      LanguageRegistry.apply(enabledCodes: ['gu-IN']);
      expect(GeminiPrompts.systemInstruction, contains('English and Gujarati (code-switching)'));
      expect(GeminiPrompts.formattingPrompt, contains('લેન્થ → Length'));
      expect(GeminiPrompts.systemInstruction, isNot(contains('Hindi')));
      expect(GeminiPrompts.formattingPrompt, isNot(contains('Hindi')));
    });

    test('Gujarati and Hindi', () {
      LanguageRegistry.apply(enabledCodes: ['gu-IN', 'hi-IN']);
      expect(GeminiPrompts.systemInstruction, contains('English, Gujarati and Hindi'));
      expect(GeminiPrompts.formattingPrompt, contains('ब्लाउज → Blouse'));
      expect(GeminiPrompts.formattingPrompt, contains('લેન્થ → Length'));
    });

    test('English only leaves out every native-language instruction', () {
      LanguageRegistry.apply(enabledCodes: []);
      for (final p in [
        GeminiPrompts.systemInstruction,
        GeminiPrompts.formattingSystemInstruction,
        GeminiPrompts.formattingPrompt,
        GeminiPrompts.measurementExtractionSystemInstruction,
        GeminiPrompts.buildMeasurementExtractionPrompt(fields: const [], headings: const []),
      ]) {
        expect(p, isNot(contains('Gujarati')));
        expect(p, isNot(contains('Hindi')));
        expect(RegExp('[઀-૿ऀ-ॿ]').hasMatch(p), isFalse);
      }
    });

    test('formatting tasks stay numbered 1..n', () {
      LanguageRegistry.apply(enabledCodes: []);
      expect(GeminiPrompts.formattingPrompt, contains('1. Fix transcription errors'));
    });
  });
}
