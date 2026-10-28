import type { Env } from './env';
import { readBalance, deductFromWallet } from './firestore';
import { costMinorForSarvamStt, costMinorForSarvamTts } from './pricing';

type StreamKind = 'stt' | 'tts';

const UPSTREAM: Record<StreamKind, string> = {
  stt: 'wss://api.sarvam.ai/speech-to-text/ws',
  tts: 'wss://api.sarvam.ai/text-to-speech/ws',
};

// Streaming STT sends 16-bit mono PCM as base64 inside JSON frames.
const STT_BYTES_PER_SAMPLE = 2;

/**
 * Relays a Sarvam streaming WebSocket so the app never holds the Sarvam key.
 * Usage is metered here, from the frames the client actually sends (audio
 * bytes for STT, text chars for TTS), not from anything the client reports,
 * and deducted once when either side closes.
 */
export async function handleStream(
  req: Request,
  env: Env,
  uid: string,
  kind: StreamKind,
  ctx: ExecutionContext,
): Promise<Response> {
  if (req.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
    return new Response('Expected WebSocket', { status: 426 });
  }
  const balance = await readBalance(env, uid);
  if (balance <= 0) {
    return new Response(JSON.stringify({ error: 'WALLET_EMPTY', balanceMinor: balance }), {
      status: 402,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const inUrl = new URL(req.url);
  const upstreamUrl = new URL(UPSTREAM[kind]);
  inUrl.searchParams.forEach((v, k) => upstreamUrl.searchParams.set(k, v));
  const sampleRate = Number(inUrl.searchParams.get('sample_rate') ?? '16000') || 16000;
  const model = inUrl.searchParams.get('model') ?? (kind === 'stt' ? 'saaras:v4' : 'bulbul:v3');

  // fetch() needs the https scheme to open an outbound WebSocket.
  upstreamUrl.protocol = 'https:';
  const upstreamRes = await fetch(upstreamUrl.toString(), {
    headers: { Upgrade: 'websocket', 'Api-Subscription-Key': env.SARVAM_API_KEY },
  });
  const upstream = upstreamRes.webSocket;
  if (!upstream) {
    return new Response(`Upstream refused: ${upstreamRes.status}`, { status: 502 });
  }
  upstream.accept();

  const pair = new WebSocketPair();
  const [client, server] = Object.values(pair);
  server.accept();

  let meteredUnits = 0; // STT: audio bytes, TTS: chars
  let settled = false;

  const settle = () => {
    if (settled) return;
    settled = true;
    const costMinor =
      kind === 'stt'
        ? costMinorForSarvamStt((meteredUnits / (sampleRate * STT_BYTES_PER_SAMPLE)) * 1000)
        : costMinorForSarvamTts(meteredUnits, model);
    if (costMinor <= 0) return;
    ctx.waitUntil(
      deductFromWallet({
        env,
        uid,
        costMinor,
        ledger: { provider: 'sarvam', model, kind: `${kind}-stream`, costMinor },
      }).catch((e) => console.error('stream deduct failed', uid, String(e))),
    );
  };

  server.addEventListener('message', (e) => {
    if (typeof e.data === 'string') meteredUnits += meter(kind, e.data);
    try {
      upstream.send(e.data);
    } catch {
      server.close(1011, 'upstream send failed');
    }
  });
  upstream.addEventListener('message', (e) => {
    try {
      server.send(e.data);
    } catch {
      upstream.close(1011, 'client send failed');
    }
  });

  const closeBoth = (code: number, reason: string) => {
    settle();
    try { server.close(code, reason); } catch {}
    try { upstream.close(code, reason); } catch {}
  };
  server.addEventListener('close', (e) => closeBoth(e.code === 1005 ? 1000 : e.code, e.reason));
  upstream.addEventListener('close', (e) => closeBoth(e.code === 1005 ? 1000 : e.code, e.reason));
  server.addEventListener('error', () => closeBoth(1011, 'client error'));
  upstream.addEventListener('error', () => closeBoth(1011, 'upstream error'));

  return new Response(null, { status: 101, webSocket: client });
}

/** Billable units in one client frame; unparseable frames count as zero. */
function meter(kind: StreamKind, frame: string): number {
  try {
    const msg = JSON.parse(frame) as { type?: string; audio?: { data?: string }; data?: { text?: string; audio?: string } };
    if (kind === 'tts') return msg.type === 'text' ? (msg.data?.text?.length ?? 0) : 0;
    const b64 = msg.audio?.data ?? msg.data?.audio ?? '';
    return Math.floor((b64.length * 3) / 4);
  } catch {
    return 0;
  }
}
