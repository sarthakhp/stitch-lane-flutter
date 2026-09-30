import type { Env } from './env';
import { verifyFirebaseIdToken } from './verifyToken';
import { readBalance, deductFromWallet, WalletEmptyError } from './firestore';
import { costMinorForChat, costMinorForSarvamStt, costMinorForSarvamTts } from './pricing';

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function walletEmptyResponse(balanceMinor: number): Response {
  return json({ error: 'WALLET_EMPTY', balanceMinor }, 402);
}

async function handleChat(req: Request, env: Env, uid: string): Promise<Response> {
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
    return json({ error: 'PROVIDER_ERROR', detail: await geminiRes.text() }, 502);
  }
  const result = (await geminiRes.json()) as {
    usageMetadata?: { promptTokenCount?: number; candidatesTokenCount?: number };
  };
  const inputTokens = result.usageMetadata?.promptTokenCount ?? 0;
  const outputTokens = result.usageMetadata?.candidatesTokenCount ?? 0;
  const costMinor = costMinorForChat(body.model, inputTokens, outputTokens);

  try {
    const { balanceMinor } = await deductFromWallet({
      env,
      uid,
      costMinor,
      ledger: { provider: 'gemini', model: body.model, kind: 'chat', costMinor },
    });
    return json({ result, balanceMinor });
  } catch (e) {
    if (e instanceof WalletEmptyError) {
      // The provider call already happened and cost real money on our
      // side even though the user's wallet can't cover it (a concurrent
      // request raced us between the pre-flight check and here). This is
      // an accepted, rare edge case — see index.ts module comment.
      return walletEmptyResponse(e.balanceMinor);
    }
    throw e;
  }
}

/** Same shape as /chat — structured extraction is just a chat call with a responseSchema. */
async function handleExtract(req: Request, env: Env, uid: string): Promise<Response> {
  const body = (await req.json()) as {
    model: string;
    contents: unknown;
    responseSchema?: unknown;
  };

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
    return json({ error: 'PROVIDER_ERROR', detail: await geminiRes.text() }, 502);
  }
  const result = (await geminiRes.json()) as {
    usageMetadata?: { promptTokenCount?: number; candidatesTokenCount?: number };
  };
  const inputTokens = result.usageMetadata?.promptTokenCount ?? 0;
  const outputTokens = result.usageMetadata?.candidatesTokenCount ?? 0;
  const costMinor = costMinorForChat(body.model, inputTokens, outputTokens);

  try {
    const { balanceMinor } = await deductFromWallet({
      env,
      uid,
      costMinor,
      ledger: { provider: 'gemini', model: body.model, kind: 'multimodal', costMinor },
    });
    return json({ result, balanceMinor });
  } catch (e) {
    if (e instanceof WalletEmptyError) return walletEmptyResponse(e.balanceMinor);
    throw e;
  }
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
async function handleSttBatch(req: Request, env: Env, uid: string): Promise<Response> {
  const body = (await req.json()) as {
    audioBase64: string;
    mimeType: string;
    audioDurationMs: number;
  };

  const preflightBalance = await readBalance(env, uid);
  if (preflightBalance <= 0) return walletEmptyResponse(preflightBalance);

  const sarvamRes = await fetch('https://api.sarvam.ai/speech-to-text', {
    method: 'POST',
    headers: {
      'api-subscription-key': env.SARVAM_API_KEY,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ audio: body.audioBase64, mime_type: body.mimeType }),
  });
  if (!sarvamRes.ok) {
    return json({ error: 'PROVIDER_ERROR', detail: await sarvamRes.text() }, 502);
  }
  const result = await sarvamRes.json();
  const costMinor = costMinorForSarvamStt(body.audioDurationMs);

  try {
    const { balanceMinor } = await deductFromWallet({
      env,
      uid,
      costMinor,
      ledger: { provider: 'sarvam', model: 'saaras:v3', kind: 'stt', costMinor },
    });
    return json({ result, balanceMinor });
  } catch (e) {
    if (e instanceof WalletEmptyError) return walletEmptyResponse(e.balanceMinor);
    throw e;
  }
}

export default {
  async fetch(req: Request, env: Env): Promise<Response> {
    const url = new URL(req.url);

    if (url.pathname === '/health') return json({ ok: true });

    if (req.method !== 'POST') return json({ error: 'METHOD_NOT_ALLOWED' }, 405);

    let uid: string;
    try {
      uid = await verifyFirebaseIdToken(req.headers.get('Authorization'), env.FIREBASE_PROJECT_ID);
    } catch (e) {
      return json({ error: 'UNAUTHENTICATED', detail: String(e) }, 401);
    }

    try {
      switch (url.pathname) {
        case '/chat':
          return await handleChat(req, env, uid);
        case '/extract':
          return await handleExtract(req, env, uid);
        case '/stt-batch':
          return await handleSttBatch(req, env, uid);
        default:
          return json({ error: 'NOT_FOUND' }, 404);
      }
    } catch (e) {
      return json({ error: 'INTERNAL_ERROR', detail: String(e) }, 500);
    }
  },
};
