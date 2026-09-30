import { getFirestoreAccessToken } from './firestoreAuth';

const MONTHLY_ALLOWANCE_MINOR = 2000; // ₹20.00 in paise

export class WalletEmptyError extends Error {
  constructor(readonly balanceMinor: number) {
    super('Wallet balance is zero or negative');
  }
}

interface FirestoreValue {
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
 * Throws `WalletEmptyError` (no deduction happens) if funds are
 * insufficient — callers must not have already made the paid provider call
 * before calling this... except this project's actual flow calls the
 * provider first to get the real cost, then deducts; the pre-flight check
 * in `index.ts` (`ensureFunds`) is what prevents calling the provider at
 * all when the wallet is already empty.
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
  let balanceMinor = MONTHLY_ALLOWANCE_MINOR;

  if (getRes.status === 200) {
    const doc = (await getRes.json()) as { fields: Record<string, FirestoreValue> };
    const storedMonth = doc.fields.resetMonth?.stringValue;
    const storedBalance = Number(doc.fields.balanceMinor?.integerValue ?? '0');
    balanceMinor = storedMonth === month ? storedBalance : MONTHLY_ALLOWANCE_MINOR;
  } else if (getRes.status !== 404) {
    throw new Error(`Failed to read wallet: ${getRes.status} ${await getRes.text()}`);
  }
  // 404 (no doc yet) also falls through with the fresh-month default above.

  if (balanceMinor - costMinor < 0) {
    // Roll back the transaction we opened — Firestore auto-expires unused
    // transactions, but there's no reason to hold one open.
    await fetch(`${base}:rollback`, { method: 'POST', headers, body: JSON.stringify({ transaction }) }).catch(() => {});
    throw new WalletEmptyError(balanceMinor);
  }

  const newBalance = balanceMinor - costMinor;
  const ledgerId = crypto.randomUUID();
  const nowIso = new Date().toISOString();

  const commitRes = await fetch(`${base}:commit`, {
    method: 'POST',
    headers,
    body: JSON.stringify({
      transaction,
      writes: [
        {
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
  if (res.status === 404) return MONTHLY_ALLOWANCE_MINOR;
  if (!res.ok) throw new Error(`Failed to read wallet: ${res.status} ${await res.text()}`);
  const doc = (await res.json()) as { fields: Record<string, FirestoreValue> };
  const storedMonth = doc.fields.resetMonth?.stringValue;
  const storedBalance = Number(doc.fields.balanceMinor?.integerValue ?? '0');
  return storedMonth === currentMonthKey() ? storedBalance : MONTHLY_ALLOWANCE_MINOR;
}
