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

// Audio rates: 3.1-flash-lite 0.50 is from pricing.dart (Google's page).
// 2.5-flash 1.00, 2.5-flash-lite 0.30, 2.0-flash 0.70 per Google's pricing
// page. 3.5-flash-lite's audio rate isn't confirmed: 0.50 matches the 3.1
// tier and errs toward over-charging. VERIFY on the pricing page.
const CHAT_RATES: Record<string, RateUsdPerMillion> = {
  'gemini-3.5-flash-lite': { inputPerMillion: 0.10, audioInputPerMillion: 0.50, outputPerMillion: 0.40 },
  'gemini-3.1-flash-lite': { inputPerMillion: 0.25, audioInputPerMillion: 0.50, outputPerMillion: 1.50 },
  'gemini-2.5-flash': { inputPerMillion: 0.30, audioInputPerMillion: 1.00, outputPerMillion: 2.50 },
  'gemini-2.5-flash-lite': { inputPerMillion: 0.10, audioInputPerMillion: 0.30, outputPerMillion: 0.40 },
  'gemini-2.0-flash': { inputPerMillion: 0.10, audioInputPerMillion: 0.70, outputPerMillion: 0.40 },
};

export interface GeminiUsage {
  promptTokenCount?: number;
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
  const output = (usage?.candidatesTokenCount ?? 0) + (usage?.thoughtsTokenCount ?? 0);
  const usd =
    ((prompt - audio) / 1e6) * rate.inputPerMillion +
    (audio / 1e6) * rate.audioInputPerMillion +
    (output / 1e6) * rate.outputPerMillion;
  return { costMinor: Math.ceil(usd * USD_TO_INR * 100), hasAudio: audio > 0 };
}

const SARVAM_STT_INR_PER_SEC = 30.0 / 3600.0; // ₹30/hour
const SARVAM_TTS_INR_PER_CHAR = 30.0 / 10000.0; // ₹30/10k chars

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

export function costMinorForSarvamTts(inputChars: number): number {
  const inr = inputChars * SARVAM_TTS_INR_PER_CHAR;
  return Math.ceil(inr * 100);
}
