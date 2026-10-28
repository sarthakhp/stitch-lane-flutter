#!/usr/bin/env node
// Owner-only wallet admin. Raise one user's AI limit, top up, or inspect a
// wallet, using the Firebase CLI login already on this machine (`firebase login`).
//
//   node scripts/wallet-admin.mjs show <email|uid>
//   node scripts/wallet-admin.mjs set-allowance <email|uid> <rupees> [--now]
//   node scripts/wallet-admin.mjs topup <email|uid> <rupees>
//   node scripts/wallet-admin.mjs reset <email|uid>
//
// set-allowance changes the amount the wallet refills to each month; with
// --now the current balance is raised by the same difference immediately.
// topup adds to this month's balance only (next month goes back to the allowance).

import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';

const PROJECT = process.env.FIREBASE_PROJECT_ID ?? 'stitch-lane-flutter';
const DEFAULT_ALLOWANCE_MINOR = 5000; // keep in sync with src/firestore.ts
// Public OAuth client of firebase-tools itself (same constants as its source).
const CLIENT_ID = '563584335869-fgrhgmd47bqnekij5i8b5pr03ho849e6.apps.googleusercontent.com';
const CLIENT_SECRET = 'j9iVZfS8kkCEFUPaAeJV0sAi';
const DOCS = `https://firestore.googleapis.com/v1/projects/${PROJECT}/databases/(default)/documents`;

async function accessToken() {
  const path = `${homedir()}/.config/configstore/firebase-tools.json`;
  const refresh = JSON.parse(readFileSync(path, 'utf8')).tokens?.refresh_token;
  if (!refresh) throw new Error('No Firebase CLI login found. Run `npx firebase-tools login`.');
  const res = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'refresh_token',
      refresh_token: refresh,
      client_id: CLIENT_ID,
      client_secret: CLIENT_SECRET,
    }),
  });
  if (!res.ok) throw new Error(`Token refresh failed: ${await res.text()}`);
  return (await res.json()).access_token;
}

async function resolveUid(who, token) {
  if (!who.includes('@')) return who;
  const res = await fetch(
    `https://identitytoolkit.googleapis.com/v1/projects/${PROJECT}/accounts:lookup`,
    {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: [who] }),
    },
  );
  if (!res.ok) throw new Error(`User lookup failed: ${await res.text()}`);
  const user = (await res.json()).users?.[0];
  if (!user) throw new Error(`No Firebase user with email ${who}`);
  return user.localId;
}

const monthKey = () => {
  const d = new Date();
  return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}`;
};
const int = (f, k) => (f?.[k]?.integerValue === undefined ? undefined : Number(f[k].integerValue));
const rupees = (minor) => `₹${(minor / 100).toFixed(2)}`;

async function readWallet(uid, token) {
  const res = await fetch(`${DOCS}/wallets/${uid}`, { headers: { Authorization: `Bearer ${token}` } });
  if (res.status === 404) return null;
  if (!res.ok) throw new Error(`Read failed: ${await res.text()}`);
  return (await res.json()).fields ?? {};
}

async function writeWallet(uid, token, values) {
  const fields = {};
  for (const [k, v] of Object.entries(values)) {
    fields[k] = typeof v === 'string' ? { stringValue: v } : { integerValue: String(v) };
  }
  const mask = Object.keys(values).map((k) => `updateMask.fieldPaths=${k}`).join('&');
  const res = await fetch(`${DOCS}/wallets/${uid}?${mask}`, {
    method: 'PATCH',
    headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ fields }),
  });
  if (!res.ok) throw new Error(`Write failed: ${await res.text()}`);
}

/** Wallet as the Worker would see it right now (applies the monthly reset). */
function effective(fields) {
  const allowance = int(fields, 'allowanceMinor') ?? DEFAULT_ALLOWANCE_MINOR;
  const sameMonth = fields?.resetMonth?.stringValue === monthKey();
  const balance = sameMonth ? (int(fields, 'balanceMinor') ?? allowance) : allowance;
  return { allowance, balance };
}

const [cmd, who, amount, flag] = process.argv.slice(2);
if (!cmd || !who) {
  console.error('Usage: wallet-admin.mjs show|set-allowance|topup|reset <email|uid> [rupees] [--now]');
  process.exit(1);
}

const token = await accessToken();
const uid = await resolveUid(who, token);
const current = effective(await readWallet(uid, token));
console.log(`uid ${uid}\nbefore: balance ${rupees(current.balance)}, monthly allowance ${rupees(current.allowance)}`);

const toMinor = () => {
  const r = Number(amount);
  if (!Number.isFinite(r) || r < 0) throw new Error('Give an amount in rupees, e.g. 100');
  return Math.round(r * 100);
};

if (cmd === 'set-allowance') {
  const allowance = toMinor();
  const balance = flag === '--now' ? Math.max(0, current.balance + (allowance - current.allowance)) : current.balance;
  await writeWallet(uid, token, {
    allowanceMinor: allowance,
    balanceMinor: balance,
    resetMonth: monthKey(),
  });
} else if (cmd === 'topup') {
  await writeWallet(uid, token, {
    balanceMinor: current.balance + toMinor(),
    resetMonth: monthKey(),
  });
} else if (cmd === 'reset') {
  await writeWallet(uid, token, { balanceMinor: current.allowance, resetMonth: monthKey() });
} else if (cmd !== 'show') {
  throw new Error(`Unknown command ${cmd}`);
}

if (cmd !== 'show') {
  const after = effective(await readWallet(uid, token));
  console.log(`after:  balance ${rupees(after.balance)}, monthly allowance ${rupees(after.allowance)}`);
}
