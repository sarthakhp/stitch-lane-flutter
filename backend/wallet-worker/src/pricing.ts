/**
 * Mirrors `app/lib/domain/services/ai_gateway/pricing.dart` — same numbers,
 * same source (https://ai.google.dev/gemini-api/docs/pricing /
 * https://www.sarvam.ai/api-pricing). Keep the two in sync when a provider
 * changes rates; this file is the one that actually determines what gets
 * deducted, `pricing.dart`'s copy is display-only for the on-device
 * dashboard.
 */

const USD_TO_INR = 83.0; // matches _inrToUsd inverse used in pricing.dart

interface RateUsdPerMillion {
  inputPerMillion: number;
  /** Audio input tokens are billed higher than text/image by Gemini. */
  audioInputPerMillion: number;
  outputPerMillion: number;
}

// USD per million tokens, from https://ai.google.dev/gemini-api/docs/pricing
// (checked 2026-10-28). 3.6/3.8 Flash double to $1.50 in / $7.50 out on
// 2027-01-01: update then. Models with no separate audio price use the text
// price for audio.
const CHAT_RATES: Record<string, RateUsdPerMillion> = {
  'gemini-3.8-flash': { inputPerMillion: 0.75, audioInputPerMillion: 0.75, outputPerMillion: 3.75 },
  'gemini-3.6-flash': { inputPerMillion: 0.75, audioInputPerMillion: 0.75, outputPerMillion: 3.75 },
  'gemini-3-flash-preview': { inputPerMillion: 0.50, audioInputPerMillion: 1.00, outputPerMillion: 3.00 },
  'gemini-3.5-flash-lite': { inputPerMillion: 0.30, audioInputPerMillion: 0.30, outputPerMillion: 2.50 },
  'gemini-3.1-flash-lite': { inputPerMillion: 0.25, audioInputPerMillion: 0.50, outputPerMillion: 1.50 },
  'gemini-2.5-flash': { inputPerMillion: 0.30, audioInputPerMillion: 1.00, outputPerMillion: 2.50 },
  'gemini-2.5-flash-lite': { inputPerMillion: 0.10, audioInputPerMillion: 0.30, outputPerMillion: 0.40 },
  'gemini-2.0-flash': { inputPerMillion: 0.10, audioInputPerMillion: 0.70, outputPerMillion: 0.40 },
};

/**
 * Prompt tokens served from Google's cache are billed at a tenth of the input
 * rate (Gemini 3.5 Flash-Lite: $0.03 against $0.30, checked 2026-11-04; the
 * other models follow the same 10% pattern). Only appears in usage when the
 * provider actually reused a cached prefix.
 */
const CACHED_INPUT_SHARE = 0.1;

export interface GeminiUsage {
  promptTokenCount?: number;
  /** Prompt tokens read from cache; already included in promptTokenCount. */
  cachedContentTokenCount?: number;
  candidatesTokenCount?: number;
  thoughtsTokenCount?: number;
  promptTokensDetails?: { modality?: string; tokenCount?: number }[];
}

/**
 * Cost of one Gemini call from its real usageMetadata: audio prompt tokens
 * at the audio rate, the remaining prompt tokens at the text rate, and
 * visible + thinking output tokens at the output rate.
 */
export function costMinorForGemini(model: string, usage: GeminiUsage | undefined): {
  costMinor: number;
  hasAudio: boolean;
} {
  const rate = CHAT_RATES[model];
  if (!rate) throw new Error(`No pricing entry for chat model "${model}" — refusing to charge $0`);
  const prompt = usage?.promptTokenCount ?? 0;
  const audio = (usage?.promptTokensDetails ?? [])
    .filter((d) => d.modality === 'AUDIO')
    .reduce((sum, d) => sum + (d.tokenCount ?? 0), 0);
  // Cached tokens are a share of the prompt, never more than the text part.
  const cached = Math.min(usage?.cachedContentTokenCount ?? 0, Math.max(0, prompt - audio));
  const output = (usage?.candidatesTokenCount ?? 0) + (usage?.thoughtsTokenCount ?? 0);
  const usd =
    ((prompt - audio - cached) / 1e6) * rate.inputPerMillion +
    (cached / 1e6) * rate.inputPerMillion * CACHED_INPUT_SHARE +
    (audio / 1e6) * rate.audioInputPerMillion +
    (output / 1e6) * rate.outputPerMillion;
  return { costMinor: Math.ceil(usd * USD_TO_INR * 100), hasAudio: audio > 0 };
}

const SARVAM_STT_INR_PER_SEC = 30.0 / 3600.0; // ₹30/hour
const SARVAM_TTS_INR_PER_CHAR = 30.0 / 10000.0; // ₹30/10k chars (bulbul:v3)
const SARVAM_TTS_V4_FLASH_INR_PER_CHAR = 20.0 / 10000.0; // ₹20/10k chars

export function isKnownChatModel(model: unknown): model is string {
  return typeof model === 'string' && Object.prototype.hasOwnProperty.call(CHAT_RATES, model);
}

/** Returns cost in paise (integer, rounded up so we never under-charge). */
export function costMinorForChat(
  model: string,
  inputTokens: number,
  outputTokens: number,
): number {
  const rate = CHAT_RATES[model];
  if (!rate) {
    throw new Error(`No pricing entry for chat model "${model}" — refusing to charge $0`);
  }
  const usd =
    (inputTokens / 1e6) * rate.inputPerMillion + (outputTokens / 1e6) * rate.outputPerMillion;
  return Math.ceil(usd * USD_TO_INR * 100);
}

export function costMinorForSarvamStt(audioInputMs: number): number {
  const inr = (audioInputMs / 1000) * SARVAM_STT_INR_PER_SEC;
  return Math.ceil(inr * 100);
}

export function costMinorForSarvamTts(inputChars: number, model?: string): number {
  const rate = model === 'bulbul:v4-flash' ? SARVAM_TTS_V4_FLASH_INR_PER_CHAR : SARVAM_TTS_INR_PER_CHAR;
  const inr = inputChars * rate;
  return Math.ceil(inr * 100);
}
