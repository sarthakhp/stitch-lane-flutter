import { getFirestoreAccessToken } from './firestoreAuth';

/**
 * Default monthly allowance (₹50.00 in paise). A wallet doc can carry its own
 * `allowanceMinor` to override this for one user; see scripts/wallet-admin.mjs.
 */
export const DEFAULT_ALLOWANCE_MINOR = 5000;

/** Per-user allowance override, else the default. */
export function allowanceOf(fields: Record<string, FirestoreValue> | undefined): number {
  const raw = fields?.allowanceMinor?.integerValue;
  const n = raw === undefined ? NaN : Number(raw);
  return Number.isFinite(n) && n >= 0 ? n : DEFAULT_ALLOWANCE_MINOR;
}

export class WalletEmptyError extends Error {
  constructor(readonly balanceMinor: number) {
    super('Wallet balance is zero or negative');
  }
}

export interface FirestoreValue {
  integerValue?: string;
  stringValue?: string;
  doubleValue?: number;
  timestampValue?: string;
}

function currentMonthKey(): string {
  const d = new Date();
  return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}`;
}

/**
 * Server-authoritative wallet: reads the current balance, applies the
 * monthly reset if the server's own clock has rolled into a new month
 * (never trusts the caller for "what month is it"), checks funds, and if
 * there are enough, deducts `costMinor` and appends a usage_ledger entry —
 * all inside one Firestore transaction so two concurrent requests from the
 * same user can never both succeed past a balance that only covers one of
 * them.
 *
 * Never refuses: callers deduct after the paid provider call, so the charge
 * is clamped to the remaining balance (ledger keeps both `costMinor` and
 * `chargedMinor`). The pre-flight `readBalance` check in `index.ts` is what
 * stops the next call once the balance reaches zero.
 */
export async function deductFromWallet(opts: {
  env: { FIREBASE_PROJECT_ID: string; FIREBASE_SERVICE_ACCOUNT_JSON: string };
  uid: string;
  costMinor: number;
  ledger: {
    provider: string;
    model: string;
    kind: string;
    costMinor: number;
  };
}): Promise<{ balanceMinor: number }> {
  const { env, uid, costMinor, ledger } = opts;
  const token = await getFirestoreAccessToken(env.FIREBASE_SERVICE_ACCOUNT_JSON);
  const base = `https://firestore.googleapis.com/v1/projects/${env.FIREBASE_PROJECT_ID}/databases/(default)/documents`;
  const headers = { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' };

  const beginRes = await fetch(`${base}:beginTransaction`, {
    method: 'POST',
    headers,
    body: JSON.stringify({ options: {} }),
  });
  if (!beginRes.ok) throw new Error(`beginTransaction failed: ${await beginRes.text()}`);
  const { transaction } = (await beginRes.json()) as { transaction: string };

  const walletPath = `wallets/${uid}`;
  const getRes = await fetch(
    `${base}/${walletPath}?transaction=${encodeURIComponent(transaction)}`,
    { headers },
  );

  const month = currentMonthKey();
  let allowanceMinor = DEFAULT_ALLOWANCE_MINOR;
  let balanceMinor = DEFAULT_ALLOWANCE_MINOR;

  if (getRes.status === 200) {
    const doc = (await getRes.json()) as { fields: Record<string, FirestoreValue> };
    const storedMonth = doc.fields.resetMonth?.stringValue;
    const storedBalance = Number(doc.fields.balanceMinor?.integerValue ?? '0');
    allowanceMinor = allowanceOf(doc.fields);
    balanceMinor = storedMonth === month ? storedBalance : allowanceMinor;
  } else if (getRes.status !== 404) {
    throw new Error(`Failed to read wallet: ${getRes.status} ${await getRes.text()}`);
  }
  // 404 (no doc yet) also falls through with the fresh-month default above.

  // Every caller has already made the paid provider call, so refusing here
  // would leave the balance untouched and let a tiny leftover balance buy
  // unlimited calls (each one passes the `> 0` pre-flight). Charge what's
  // left instead; the pre-flight check then blocks the next call.
  const chargedMinor = Math.min(costMinor, Math.max(balanceMinor, 0));
  const newBalance = balanceMinor - chargedMinor;
  const ledgerId = crypto.randomUUID();
  const nowIso = new Date().toISOString();

  const commitRes = await fetch(`${base}:commit`, {
    method: 'POST',
    headers,
    body: JSON.stringify({
      transaction,
      writes: [
        {
          // updateMask keeps fields we don't write here (e.g. allowanceMinor).
          updateMask: { fieldPaths: ['balanceMinor', 'resetMonth', 'updatedAt'] },
          update: {
            name: `projects/${env.FIREBASE_PROJECT_ID}/databases/(default)/documents/${walletPath}`,
            fields: {
              balanceMinor: { integerValue: String(newBalance) },
              resetMonth: { stringValue: month },
              updatedAt: { timestampValue: nowIso },
            },
          },
        },
        {
          update: {
            name: `projects/${env.FIREBASE_PROJECT_ID}/databases/(default)/documents/wallets/${uid}/usage_ledger/${ledgerId}`,
            fields: {
              provider: { stringValue: ledger.provider },
              model: { stringValue: ledger.model },
              kind: { stringValue: ledger.kind },
              costMinor: { integerValue: String(ledger.costMinor) },
              chargedMinor: { integerValue: String(chargedMinor) },
              occurredAt: { timestampValue: nowIso },
            },
          },
        },
      ],
    }),
  });
  if (!commitRes.ok) throw new Error(`commit failed: ${await commitRes.text()}`);

  return { balanceMinor: newBalance };
}

/**
 * Cheap pre-flight read (no transaction) used to reject a request before
 * spending money calling Gemini/Sarvam at all. `deductFromWallet` above is
 * the actual source of truth and re-checks atomically — this is purely an
 * optimization to avoid paying a provider for a call we'd have to eat the
 * cost of anyway.
 */
export async function readBalance(env: {
  FIREBASE_PROJECT_ID: string;
  FIREBASE_SERVICE_ACCOUNT_JSON: string;
}, uid: string): Promise<number> {
  const token = await getFirestoreAccessToken(env.FIREBASE_SERVICE_ACCOUNT_JSON);
  const base = `https://firestore.googleapis.com/v1/projects/${env.FIREBASE_PROJECT_ID}/databases/(default)/documents`;
  const res = await fetch(`${base}/wallets/${uid}`, {
    headers: { Authorization: `Bearer ${token}` },
  });
  if (res.status === 404) return DEFAULT_ALLOWANCE_MINOR;
  if (!res.ok) throw new Error(`Failed to read wallet: ${res.status} ${await res.text()}`);
  const doc = (await res.json()) as { fields: Record<string, FirestoreValue> };
  const storedMonth = doc.fields.resetMonth?.stringValue;
  const storedBalance = Number(doc.fields.balanceMinor?.integerValue ?? '0');
  return storedMonth === currentMonthKey() ? storedBalance : allowanceOf(doc.fields);
}
