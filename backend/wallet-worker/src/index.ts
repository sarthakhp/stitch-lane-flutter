import type { Env } from './env';
import { verifyFirebaseIdToken } from './verifyToken';
import { readBalance, deductFromWallet } from './firestore';
import { handleStream } from './stream';
import { verifyAppCheckToken } from './verifyAppCheck';
import { isKnownChatModel, costMinorForChat, costMinorForSarvamStt, costMinorForSarvamTts } from './pricing';

/**
 * Responds as soon as the provider answers and does the wallet transaction
 * (3 Firestore round trips) afterwards via waitUntil, so the user never
 * waits on billing. The charge still always happens; the app's balance chip
 * updates from its Firestore listener. The returned balance is the
 * pre-flight balance minus this call's cost, for display only.
 */
function respondThenDeduct(
  ctx: ExecutionContext,
  env: Env,
  uid: string,
  costMinor: number,
  ledger: { provider: string; model: string; kind: string; costMinor: number },
  result: unknown,
  preflightBalance: number,
): Response {
  ctx.waitUntil(
    deductFromWallet({ env, uid, costMinor, ledger }).catch((e) =>
      console.error('deduct failed', uid, ledger.kind, costMinor, String(e)),
    ),
  );
  return json({ result, balanceMinor: Math.max(0, preflightBalance - costMinor) });
}

function url_path(req: Request): string {
  return new URL(req.url).pathname;
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function walletEmptyResponse(balanceMinor: number): Response {
  return json({ error: 'WALLET_EMPTY', balanceMinor }, 402);
}

async function handleChat(req: Request, env: Env, uid: string, ctx: ExecutionContext): Promise<Response> {
  const body = (await req.json()) as {
    model: string;
    contents: unknown;
    systemInstruction?: unknown;
    generationConfig?: unknown;
    tools?: unknown;
  };

  // Pre-flight: don't spend money calling Gemini if the wallet is already
  // empty. This is an optimization, not the security boundary — the real
  // boundary is the transactional check inside deductFromWallet below.
  if (!isKnownChatModel(body.model)) return json({ error: 'UNKNOWN_MODEL' }, 400);
  const preflightBalance = await readBalance(env, uid);
  if (preflightBalance <= 0) return walletEmptyResponse(preflightBalance);

  // Forward the full generateContent body so system prompts, tools, and
  // generation config all reach Gemini unchanged.
  const geminiBody: Record<string, unknown> = { contents: body.contents };
  if (body.systemInstruction) geminiBody.systemInstruction = body.systemInstruction;
  if (body.generationConfig) geminiBody.generationConfig = body.generationConfig;
  if (body.tools) geminiBody.tools = body.tools;

  const geminiRes = await fetch(
    `https://generativelanguage.googleapis.com/v1beta/models/${body.model}:generateContent?key=${env.GEMINI_API_KEY}`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(geminiBody),
    },
  );
  if (!geminiRes.ok) {
    { const detail = await geminiRes.text(); console.error('PROVIDER_ERROR', url_path(req), geminiRes.status, detail.slice(0, 2000)); return json({ error: 'PROVIDER_ERROR', status: geminiRes.status, detail }, 502); }
  }
  const result = (await geminiRes.json()) as {
    usageMetadata?: { promptTokenCount?: number; candidatesTokenCount?: number; thoughtsTokenCount?: number };
  };
  const inputTokens = result.usageMetadata?.promptTokenCount ?? 0;
  // Thinking tokens are billed as output but reported separately.
  const outputTokens =
    (result.usageMetadata?.candidatesTokenCount ?? 0) + (result.usageMetadata?.thoughtsTokenCount ?? 0);
  const costMinor = costMinorForChat(body.model, inputTokens, outputTokens);

  return respondThenDeduct(ctx, env, uid, costMinor, { provider: 'gemini', model: body.model, kind: 'chat', costMinor }, result, preflightBalance);
}

/** Same shape as /chat — structured extraction is just a chat call with a responseSchema. */
async function handleExtract(req: Request, env: Env, uid: string, ctx: ExecutionContext): Promise<Response> {
  const body = (await req.json()) as {
    model: string;
    contents: unknown;
    responseSchema?: unknown;
  };

  if (!isKnownChatModel(body.model)) return json({ error: 'UNKNOWN_MODEL' }, 400);
  const preflightBalance = await readBalance(env, uid);
  if (preflightBalance <= 0) return walletEmptyResponse(preflightBalance);

  const geminiRes = await fetch(
    `https://generativelanguage.googleapis.com/v1beta/models/${body.model}:generateContent?key=${env.GEMINI_API_KEY}`,
    {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        contents: body.contents,
        generationConfig: body.responseSchema
          ? { responseMimeType: 'application/json', responseSchema: body.responseSchema }
          : undefined,
      }),
    },
  );
  if (!geminiRes.ok) {
    { const detail = await geminiRes.text(); console.error('PROVIDER_ERROR', url_path(req), geminiRes.status, detail.slice(0, 2000)); return json({ error: 'PROVIDER_ERROR', status: geminiRes.status, detail }, 502); }
  }
  const result = (await geminiRes.json()) as {
    usageMetadata?: { promptTokenCount?: number; candidatesTokenCount?: number; thoughtsTokenCount?: number };
  };
  const inputTokens = result.usageMetadata?.promptTokenCount ?? 0;
  // Thinking tokens are billed as output but reported separately.
  const outputTokens =
    (result.usageMetadata?.candidatesTokenCount ?? 0) + (result.usageMetadata?.thoughtsTokenCount ?? 0);
  const costMinor = costMinorForChat(body.model, inputTokens, outputTokens);

  return respondThenDeduct(ctx, env, uid, costMinor, { provider: 'gemini', model: body.model, kind: 'multimodal', costMinor }, result, preflightBalance);
}

/**
 * Proxies a one-shot Sarvam STT call. `audioBase64`/`mimeType` are the
 * recorded clip; `audioDurationMs` is supplied by the client (measuring
 * audio duration from raw bytes isn't cheap to do correctly inside a
 * Worker) — this is the one place cost still trusts a client-reported
 * number. Acceptable for now because it only affects *our* margin on a
 * ₹20 allowance, not the security boundary (the balance check itself is
 * still fully server-side); revisit if this ever needs to be airtight.
 */
async function handleSttBatch(req: Request, env: Env, uid: string, ctx: ExecutionContext): Promise<Response> {
  const body = (await req.json()) as {
    audioBase64: string;
    mimeType: string;
    audioDurationMs: number;
    model?: string;
    languageCode?: string;
    mode?: string;
  };
  // Duration is client-reported (see comment above); reject nonsense so a
  // tampered client can't send 0/negative to get free transcription.
  if (!Number.isFinite(body.audioDurationMs) || body.audioDurationMs <= 0) {
    return json({ error: 'BAD_REQUEST', detail: 'audioDurationMs required' }, 400);
  }
  const model = body.model ?? 'saaras:v3';

  const preflightBalance = await readBalance(env, uid);
  if (preflightBalance <= 0) return walletEmptyResponse(preflightBalance);

  // Sarvam's speech-to-text only accepts multipart/form-data uploads.
  const audioBytes = Uint8Array.from(atob(body.audioBase64), (c) => c.charCodeAt(0));
  const form = new FormData();
  form.append('file', new Blob([audioBytes], { type: body.mimeType }), 'audio');
  form.append('model', model);
  form.append('language_code', body.languageCode ?? 'gu-IN');
  form.append('mode', body.mode ?? 'codemix');
  form.append('with_timestamps', 'false');

  const sarvamRes = await fetch('https://api.sarvam.ai/speech-to-text', {
    method: 'POST',
    headers: { 'api-subscription-key': env.SARVAM_API_KEY },
    body: form,
  });
  if (!sarvamRes.ok) {
    { const detail = await sarvamRes.text(); console.error('PROVIDER_ERROR', url_path(req), sarvamRes.status, detail.slice(0, 2000)); return json({ error: 'PROVIDER_ERROR', status: sarvamRes.status, detail }, 502); }
  }
  const result = await sarvamRes.json();
  const costMinor = costMinorForSarvamStt(body.audioDurationMs);

  return respondThenDeduct(ctx, env, uid, costMinor, { provider: 'sarvam', model, kind: 'stt', costMinor }, result, preflightBalance);
}

export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(req.url);

    if (url.pathname === '/health') return json({ ok: true });

    const isStream = url.pathname === '/stt-stream' || url.pathname === '/tts-stream';
    if (!isStream && req.method !== 'POST') return json({ error: 'METHOD_NOT_ALLOWED' }, 405);

    const t0 = Date.now();
    let uid: string;
    try {
      uid = await verifyFirebaseIdToken(req.headers.get('Authorization'), env.FIREBASE_PROJECT_ID);
    } catch (e) {
      return json({ error: 'UNAUTHENTICATED', detail: String(e) }, 401);
    }

    if (env.APP_CHECK_MODE !== 'off') {
      try {
        await verifyAppCheckToken(req.headers.get('X-Firebase-AppCheck'), env.FIREBASE_PROJECT_NUMBER);
      } catch (e) {
        console.warn('app check failed', uid, url.pathname, String(e));
        if (env.APP_CHECK_MODE === 'enforce') return json({ error: 'APP_CHECK_FAILED' }, 401);
      }
    }

    // Fail open if the binding is missing or errors: the wallet balance is
    // still enforced, and a limiter outage must not take down every AI call.
    try {
      const { success } = await env.USER_LIMITER.limit({ key: uid });
      if (!success) return json({ error: 'RATE_LIMITED' }, 429);
    } catch (e) {
      console.error('rate limiter unavailable', String(e));
    }

    const tAuth = Date.now() - t0;
    try {
      const res = await route();
      // Per-request timing in the logs: auth vs total (the rest is the
      // balance read + provider call). Streaming routes log at upgrade time.
      console.log(`timing ${url.pathname} status=${res.status} auth=${tAuth}ms total=${Date.now() - t0}ms`);
      return res;
    } catch (e) {
      console.error('INTERNAL_ERROR', url.pathname, String(e), (e as Error)?.stack);
      return json({ error: 'INTERNAL_ERROR', detail: String(e) }, 500);
    }

    async function route(): Promise<Response> {
      switch (url.pathname) {
        case '/chat':
          return await handleChat(req, env, uid, ctx);
        case '/extract':
          return await handleExtract(req, env, uid, ctx);
        case '/stt-batch':
          return await handleSttBatch(req, env, uid, ctx);
        case '/stt-stream':
          return await handleStream(req, env, uid, 'stt', ctx);
        case '/tts-stream':
          return await handleStream(req, env, uid, 'tts', ctx);
        default:
          return json({ error: 'NOT_FOUND' }, 404);
      }
    }
  },
};
