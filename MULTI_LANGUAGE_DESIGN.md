# Multi-language support: design

Goal: adding a language (Hindi now, more later) is **one new file + one registry line**, and every
AI feature (STT, TTS, chat agent, order creator, measurement extraction, formatting) picks it up.

## 1. Audit: where language is hard-coded today

| Area | Where | What is Gujarati-specific |
|---|---|---|
| STT (batch + stream) | `sarvam_stt_provider.dart`, `sarvam_streaming_stt_provider.dart`, worker `index.ts` | default `languageCode = 'gu-IN'` in 3 places |
| TTS | `streaming_tts_provider.dart`, `tts_voice_resolver.dart` | default `gu-IN`, voice fallback map, script detection, `'gu-IN'` fallbacks |
| Transcription / formatting prompts | `constants/gemini_prompts.dart` | "English and Gujarati" wording, Gujarati examples (મોરી, ડગલો…) in 4 prompts |
| Glossary | `constants/tailoring_glossary.dart` | `gujaratiToEnglish` map (native script → English term) |
| Order creator agent | `order_creator_prompts.dart`, `order_creator_tools.dart` | "even in Gujarati", "keep it in Gujarati script" |
| Measurement fields | `backend/seed/default_measurement_fields.dart`, `measurement_fields_screen.dart` | Gujarati aliases (`મોરી`, `પિંડલી`) and hint text |
| AI chat agent | system prompt | no explicit reply-language policy |
| App UI locale | `app_root.dart` | `supportedLocales: [en]` (UI stays English; out of scope) |

Nothing is user-configurable: there is no "language" setting at all.

## 2. Core idea: a language registry

One immutable descriptor per language. Everything else *derives* from the registry; no feature
branches on a language code.

```dart
// lib/domain/languages/app_language.dart
class AppLanguage {
  final String code;          // BCP-47: 'gu-IN'
  final String tag;           // short tag used in Sarvam voice ids: 'gu'
  final String englishName;   // 'Gujarati'   (used inside LLM prompts)
  final String nativeName;    // 'ગુજરાતી'    (used in the UI picker)
  final List<(int, int)> scriptRanges; // Unicode ranges for detection

  // Speech
  final String sttCode;                // code sent to Sarvam STT ('gu-IN')
  final String? ttsDefaultVoice;       // bulbul:v4-flash id, null = no TTS yet
  final String? ttsV3Fallback;         // optional v3 speaker

  // LLM vocabulary
  final Map<String, String> nativeToEnglish;  // transliterated English terms → English
  final List<String> keepNativeExamples;      // genuine native garment nouns to keep in script
}
```

Files:

```
lib/domain/languages/
  app_language.dart            // the class above
  language_registry.dart       // static list + lookups (byCode, detect, enabled)
  language_detector.dart       // script-based detection, driven by registry ranges
  languages/gujarati.dart      // const AppLanguage gujarati = ...
  languages/hindi.dart         // const AppLanguage hindi = ...
  languages/english.dart       // fixed base language (always on)
```

Adding Marathi later = add `languages/marathi.dart` and one line in `LanguageRegistry.all`.

## 3. How each feature consumes it

| Feature | Today | After |
|---|---|---|
| Detection | `TtsVoiceResolver.detectLanguage` with hard-coded ranges | `LanguageDetector.detect(text)` loops `registry.enabled` and their `scriptRanges` (dominant script wins, same rule as now) |
| TTS | fallback map + tags in resolver | `registry.byCode(lang).ttsDefaultVoice`; resolver keeps only the voice-compatibility rule |
| STT | `'gu-IN'` default x3 | `sttCode` of `settings.primaryLanguage`; Sarvam also accepts `unknown` for auto-detect (option, see §6) |
| Transcription / formatting / extraction prompts | static `const` strings | `PromptBuilder` functions taking the enabled languages: "English, Gujarati and Hindi (code-switching)", merged glossary, merged keep-native examples |
| Glossary | `TailoringGlossary.gujaratiToEnglish` | union of every enabled language's `nativeToEnglish` |
| Chat agent / order creator | Gujarati wording | `PromptBuilder.languagePolicy()`: "Reply in the language the user wrote in; keep native garment nouns in their script" |
| Measurement seeds | aliases inline | `aliases: {'gu': [...], 'hi': [...]}`, flattened per enabled language |
| Worker | defaults `gu-IN` | requires `languageCode` from the client (no default); Sarvam validates the code |

Prompts stop being `const` strings with a language baked in and become small builder functions.
That is the largest refactor, but it is mechanical.

## 4. Settings and enabling

- `AppSettings.primaryLanguage` (default `gu-IN`) and `enabledLanguages` (default `[gu-IN, hi-IN]`; English always on).
- DB v15: `primary_language TEXT`, `enabled_languages TEXT` (JSON), same pattern as `tts_enabled`.
- Developer screen: a "Languages" card with a toggle per registry entry and a primary-language picker
  (later promoted to a normal Settings screen).
- Disabling a language removes it from prompts, detection and voice fallbacks, so it also works as a
  kill switch if a language misbehaves.

## 5. Adding a language: checklist

1. Create `languages/<name>.dart` (code, tag, names, script range, Sarvam STT code, TTS voice).
2. Add 10 to 15 transliterated tailoring terms to `nativeToEnglish`.
3. Add native garment nouns to `keepNativeExamples`.
4. Add its alias lists to measurement seeds, if wanted.
5. Add the entry to `LanguageRegistry.all`.
6. Add one test row to the registry test (detect + voice + prompt contains the name).

No other file changes.

## 6. Open decisions (need your call)

1. **STT language:** fixed `primaryLanguage` code, or Sarvam auto-detect (`unknown`) when more than one
   language is enabled? Auto-detect handles Gujarati and Hindi customers without a setting, but fixed is
   usually more accurate for code-mixed speech. Proposal: fixed primary, `codemix` mode, as now.
2. **Hindi vocabulary:** I can draft the Hindi glossary (ब्लाउज़ → Blouse, आस्तीन…) and keep-native nouns, but you
   should review them for how your tailors actually speak.
3. **Per-language voices:** Hindi has 14+ conversational voices; Gujarati only 3. One voice setting per
   language (picker per language) or one global speaker with automatic fallback (today)? Proposal: per-language
   voice in the registry default, optional override in settings later.
4. **Reply language:** always reply in the user's language, or in the primary language regardless? Proposal: mirror the user.

## 7. Phases

**Status (2026-10-14):** phases 1 and 2 are done, plus the user-facing Settings picker and the prompt builders from
phase 3 (needed so unselected languages never appear in prompts). Code: `app/lib/domain/languages/`.
Settings: `enabledLanguages` / `primaryLanguage` (DB v15), Settings > Languages. Default is Gujarati only (unchanged
behaviour); Hindi is opt-in. The Hindi glossary is a first draft that needs review. Still open: measurement-seed
aliases per language (phase 4), the per-language TTS voice picker, and the open decisions below.

1. **Registry + detector** (no behavior change): registry, Gujarati/English/Hindi entries, move TTS detection onto it, tests.
2. **Speech:** STT codes from settings, TTS voices from registry, worker default removed. Add the settings columns (v15) and the dev toggles.
3. **Prompts:** `PromptBuilder` for transcription / formatting / extraction / agent / order creator, merged glossary.
4. **Data:** measurement seed aliases per language, hint text.
5. **Later:** user-facing language settings screen; optional UI localisation.

Each phase is independently shippable and testable on the phone.
