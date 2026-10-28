import 'package:flutter_test/flutter_test.dart';
import 'package:stitch_lane_app/domain/services/tts_voice_resolver.dart';

void main() {
  const guVoice = 'pooja_gu_conversational';

  test('English text switches to an English voice', () {
    final p = TtsVoiceResolver.plan(text: "Hello! I'm doing great.", configuredSpeaker: guVoice);
    expect(p.languageCode, 'en-IN');
    expect(p.speaker, 'roopa_en_conversational');
  });

  test('Gujarati text keeps the configured Gujarati voice', () {
    final p = TtsVoiceResolver.plan(text: 'નમસ્તે, કેમ છો?', configuredSpeaker: guVoice);
    expect(p.languageCode, 'gu-IN');
    expect(p.speaker, guVoice);
  });

  test('Gujarati with a few English words stays Gujarati', () {
    final p = TtsVoiceResolver.plan(text: 'તમારો order તૈયાર છે અને પેમેન્ટ બાકી છે', configuredSpeaker: guVoice);
    expect(p.languageCode, 'gu-IN');
  });

  test('Hindi text uses a Hindi voice', () {
    final p = TtsVoiceResolver.plan(text: 'आपका ऑर्डर तैयार है', configuredSpeaker: guVoice);
    expect(p.languageCode, 'hi-IN');
    expect(p.speaker, 'kavya_hi_conversational');
  });

  test('legacy v3 speaker keeps its name for any language', () {
    final p = TtsVoiceResolver.plan(text: 'Hello there', configuredSpeaker: 'shubh');
    expect(p.languageCode, 'en-IN');
    expect(p.speaker, 'shubh');
  });

  test('empty hint falls back to the configured voice language', () {
    final p = TtsVoiceResolver.plan(text: '', configuredSpeaker: guVoice);
    expect(p.languageCode, 'gu-IN');
    expect(p.speaker, guVoice);
  });
}
