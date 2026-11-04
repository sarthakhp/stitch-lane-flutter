import { describe, expect, it } from 'vitest';
import {
  costMinorForGemini,
  costMinorForSarvamStt,
  costMinorForSarvamTts,
  isKnownChatModel,
} from './pricing';
import { allowanceOf, DEFAULT_ALLOWANCE_MINOR } from './firestore';

// ₹ per USD used by the Worker; paise = ceil(usd * 83 * 100).
const paise = (usd: number) => Math.ceil(usd * 83 * 100);

describe('Gemini pricing', () => {
  it('bills text input and output at the published per-million rates', () => {
    // gemini-3.1-flash-lite: $0.25 in, $1.50 out per 1M tokens
    expect(costMinorForGemini('gemini-3.1-flash-lite', { promptTokenCount: 1_000_000 }).costMinor).toBe(paise(0.25));
    expect(costMinorForGemini('gemini-3.1-flash-lite', { candidatesTokenCount: 1_000_000 }).costMinor).toBe(paise(1.5));
  });

  it('bills audio input at the audio rate and flags the call as having audio', () => {
    const r = costMinorForGemini('gemini-3.1-flash-lite', {
      promptTokenCount: 1_000_000,
      promptTokensDetails: [
        { modality: 'AUDIO', tokenCount: 1_000_000 },
      ],
    });
    expect(r.hasAudio).toBe(true);
    expect(r.costMinor).toBe(paise(0.5)); // audio $0.50, not text $0.25
  });

  it('bills thinking tokens as output', () => {
    const r = costMinorForGemini('gemini-3.1-flash-lite', {
      candidatesTokenCount: 500_000,
      thoughtsTokenCount: 500_000,
    });
    expect(r.costMinor).toBe(paise(1.5));
  });

  it('charges the 3.5 flash-lite rate that was once under-billed 3-6x', () => {
    // $0.30 in, $2.50 out
    expect(costMinorForGemini('gemini-3.5-flash-lite', { promptTokenCount: 1_000_000 }).costMinor).toBe(paise(0.3));
    expect(costMinorForGemini('gemini-3.5-flash-lite', { candidatesTokenCount: 1_000_000 }).costMinor).toBe(paise(2.5));
  });

  it('bills tokens read from cache at a tenth of the input rate', () => {
    // 3.5 flash-lite: 1M prompt tokens, 800k of them cached: 0.2M at $0.30 + 0.8M at $0.03
    const r = costMinorForGemini('gemini-3.5-flash-lite', {
      promptTokenCount: 1_000_000,
      cachedContentTokenCount: 800_000,
    });
    expect(r.costMinor).toBe(paise(0.2 * 0.3 + 0.8 * 0.03));
  });

  it('never bills more than the prompt for cached tokens, nor less than zero', () => {
    const r = costMinorForGemini('gemini-3.5-flash-lite', {
      promptTokenCount: 1000,
      cachedContentTokenCount: 5000,
    });
    expect(r.costMinor).toBe(paise((1000 / 1e6) * 0.3 * 0.1));
  });

  it('a call with no cache field is billed exactly as before', () => {
    expect(costMinorForGemini('gemini-3.5-flash-lite', { promptTokenCount: 1_000_000 }).costMinor)
      .toBe(paise(0.3));
  });

  it('rounds up so a call is never free, and a tiny call still costs a paisa', () => {
    expect(costMinorForGemini('gemini-3.1-flash-lite', { promptTokenCount: 1 }).costMinor).toBe(1);
  });

  it('knows every model the app may ask for, and refuses unknown ones', () => {
    for (const m of [
      'gemini-3.1-flash-lite', 'gemini-3.5-flash-lite', 'gemini-3.6-flash',
      'gemini-3.8-flash', 'gemini-3-flash-preview', 'gemini-2.5-flash', 'gemini-2.5-flash-lite',
    ]) {
      expect(isKnownChatModel(m), m).toBe(true);
      expect(costMinorForGemini(m, { promptTokenCount: 1000, candidatesTokenCount: 100 }).costMinor, m).toBeGreaterThan(0);
    }
    expect(isKnownChatModel('gpt-5')).toBe(false);
    expect(isKnownChatModel(undefined)).toBe(false);
    expect(() => costMinorForGemini('gpt-5', {})).toThrow();
  });

  it('a typical agent turn costs well under a rupee', () => {
    // ~3.3k prompt tokens + 100 output on the default model (measured in evals)
    const r = costMinorForGemini('gemini-3.1-flash-lite', { promptTokenCount: 3300, candidatesTokenCount: 100 });
    expect(r.costMinor).toBeLessThan(100);
  });
});

describe('Sarvam pricing', () => {
  it('speech to text is ₹30 per hour of audio', () => {
    expect(costMinorForSarvamStt(3_600_000)).toBe(3000);
  });

  it('text to speech is ₹30 per 10k characters (v3) and ₹20 for v4-flash', () => {
    expect(costMinorForSarvamTts(10_000)).toBe(3000);
    expect(costMinorForSarvamTts(10_000, 'bulbul:v3')).toBe(3000);
    expect(costMinorForSarvamTts(10_000, 'bulbul:v4-flash')).toBe(2000);
  });
});

describe('monthly allowance', () => {
  it('defaults to ₹50', () => {
    expect(DEFAULT_ALLOWANCE_MINOR).toBe(5000);
    expect(allowanceOf(undefined)).toBe(5000);
    expect(allowanceOf({})).toBe(5000);
  });

  it('a per-user override wins', () => {
    expect(allowanceOf({ allowanceMinor: { integerValue: '10000' } })).toBe(10000);
    expect(allowanceOf({ allowanceMinor: { integerValue: '0' } })).toBe(0);
  });

  it('a corrupt override falls back to the default', () => {
    expect(allowanceOf({ allowanceMinor: { integerValue: 'abc' } })).toBe(5000);
    expect(allowanceOf({ allowanceMinor: { integerValue: '-5' } })).toBe(5000);
  });
});
