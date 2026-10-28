import '../app_language.dart';

// Glossary and keep-native nouns are a first draft: review them with how your
// tailors actually speak.
const hindi = AppLanguage(
  code: 'hi-IN',
  tag: 'hi',
  englishName: 'Hindi',
  nativeName: 'हिन्दी',
  sttCode: 'hi-IN',
  sampleText: 'नमस्ते, यह एक परीक्षण संदेश है।',
  scriptRanges: [(0x0900, 0x097F)],
  ttsDefaultVoice: 'kavya_hi_conversational',
  nativeToEnglish: {
    'लेंथ': 'Length',
    'ब्लाउज': 'Blouse',
    'ब्लाउज़': 'Blouse',
    'स्लीव': 'Sleeve',
    'बस्ट': 'Bust',
    'वेस्ट': 'Waist',
    'शोल्डर': 'Shoulder',
    'आर्महोल': 'Armhole',
    'हुक': 'Hook',
    'टिप': 'Tip',
    'श्रग': 'Shrug',
    'साइज': 'Size',
    'फ्रंट': 'Front',
    'बैक': 'Back',
    'नेक': 'Neck',
    'डार्ट': 'Dart',
  },
  keepNativeExamples: ['कुर्ती', 'साड़ी', 'लहंगा', 'सलवार', 'दुपट्टा'],
);
