# Stitch Genie wallet worker

Free, no-card Cloudflare Worker that enforces the ₹50/month AI wallet
server-side. See `WALLET_BILLING_IMPLEMENTATION_PLAN.md` and
`/Users/psarthak/.claude/plans/tingly-drifting-cocke.md` for the full design
and phasing. This directory is Phase 1: the backend, deployed but not yet
wired into the Flutter app (that's Phase 2/3).

## One-time setup

1. **Cloudflare account** (free, no card): sign up at https://dash.cloudflare.com/sign-up, then run:
   ```
   npx wrangler login
   ```
   This opens a browser to authorize the CLI — no payment info needed for the free Workers plan.

2. **Firebase service account key** (lets this Worker read/write Firestore, bypassing client security rules):
   - Firebase Console → ⚙️ Project settings → Service accounts tab → "Generate new private key" → downloads a JSON file.
   - This file is sensitive — never commit it, never put it in the Flutter app. It only ever lives as a Cloudflare secret (step 4).

3. **Install dependencies** (already done if you're reading this after setup, but for a fresh clone):
   ```
   cd backend/wallet-worker
   npm install
   ```

4. **Set secrets** (each command prompts you to paste the value, then encrypts it — never stored in this repo):
   ```
   npx wrangler secret put GEMINI_API_KEY
   npx wrangler secret put SARVAM_API_KEY
   npx wrangler secret put FIREBASE_SERVICE_ACCOUNT_JSON
   ```
   For `FIREBASE_SERVICE_ACCOUNT_JSON`, paste the **entire contents** of the downloaded service account JSON file as one line (minify it first, e.g. `cat key.json | tr -d '\n' | jq -c .` or just paste it — wrangler accepts multi-line secret input too).

5. **Deploy**:
   ```
   npm run deploy
   ```
   Prints a `*.workers.dev` URL — that's the Worker's public endpoint the Flutter app will call in Phase 2.

## Verifying it works (Phase 1 acceptance test)

You need a real Firebase ID token to test with. Easiest way: run the Flutter app in debug mode, log in, and log `await FirebaseAuth.instance.currentUser?.getIdToken()` once (remove the log line after).

```bash
curl -X POST https://<your-worker>.workers.dev/chat \
  -H "Authorization: Bearer <id-token>" \
  -H "Content-Type: application/json" \
  -d '{"model":"gemini-2.5-flash-lite","contents":[{"role":"user","parts":[{"text":"Say hi in 3 words"}]}]}'
```

Expected: a JSON response with the Gemini result and `balanceMinor` around `1990-2000` (first call of the month). Then check **Firebase Console → Firestore → `wallets/<your-uid>`** — you should see `balanceMinor` and `resetMonth` fields.

To test the empty-wallet block, temporarily edit `balanceMinor` to `0` directly in the Firestore console, re-run the same curl command, and confirm you get back `{"error":"WALLET_EMPTY","balanceMinor":0}` with HTTP 402 — and that no new `usage_ledger` entry was created (since no provider call should have been made).

## What's NOT done yet (later phases)

- The Flutter app still calls Gemini/Sarvam directly — nothing routes through this Worker yet. That's Phase 2 (chat) and Phase 3 (remaining call sites).
- No client UI for balance/low-balance/blocked state — Phase 4.
- No Google Pay/UPI top-up — deferred, Phase 5.

## App Check and rate limiting

- Every request carries an App Check token (`X-Firebase-AppCheck`). `APP_CHECK_MODE` in `wrangler.toml`:
  `monitor` logs failures and allows the request (current), `enforce` rejects them with 401.
- One-time setup: Firebase Console → App Check → register the Android app with **Play Integrity**
  (needs the SHA-256 of both the upload key and the Play App Signing key).
- Debug builds use the debug provider: run the app, copy the debug token from logcat
  (`Enter this debug secret into the allow list`), add it under App Check → Manage debug tokens.
- Sideloaded release APKs (GitHub Releases) fail Play Integrity, so they only work in `monitor` mode.
- Switch to `enforce` only after `npx wrangler tail` shows no `app check failed` lines from real users.
- `USER_LIMITER`: 30 requests per uid per minute, returns 429 `RATE_LIMITED`.

## Raising one user's limit

The default is ₹50/month (`DEFAULT_ALLOWANCE_MINOR` in `src/firestore.ts`).
To give one person more, or top up after they run out, use the admin script
(uses your existing `firebase login`; no secrets needed):

```bash
node scripts/wallet-admin.mjs show <email|uid>
node scripts/wallet-admin.mjs set-allowance <email|uid> 100 --now   # monthly limit ₹100, applied immediately
node scripts/wallet-admin.mjs topup <email|uid> 25                  # +₹25 this month only
node scripts/wallet-admin.mjs reset <email|uid>                     # refill to the allowance
```

Changing the default for everyone: edit `DEFAULT_ALLOWANCE_MINOR` here and
`WalletState.monthlyAllowanceMinor` in the app, then redeploy.
