import { SignJWT, importPKCS8 } from 'jose';

interface ServiceAccount {
  client_email: string;
  private_key: string;
  project_id: string;
}

let cachedToken: { value: string; expiresAt: number } | null = null;

/**
 * Mints a short-lived Google OAuth2 access token scoped to Firestore, by
 * signing a JWT with the service account's private key and exchanging it
 * via Google's token endpoint (the standard "JWT bearer" service-account
 * flow — no Admin SDK needed, works fine in a Worker's runtime).
 *
 * This access token is what lets `firestore.ts` read/write documents that
 * Firestore security rules otherwise forbid the Flutter client from
 * writing — it is the actual enforcement boundary for the wallet. Never
 * log or return this token to the caller.
 *
 * Cached in-memory for the isolate's lifetime (tokens are valid ~1hr);
 * refreshed a minute early to avoid edge-of-expiry failures.
 */
export async function getFirestoreAccessToken(serviceAccountJson: string): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedToken && cachedToken.expiresAt > now + 60) {
    return cachedToken.value;
  }

  const sa: ServiceAccount = JSON.parse(serviceAccountJson);
  const privateKey = await importPKCS8(sa.private_key, 'RS256');

  const assertion = await new SignJWT({
    scope: 'https://www.googleapis.com/auth/datastore',
  })
    .setProtectedHeader({ alg: 'RS256', typ: 'JWT' })
    .setIssuer(sa.client_email)
    .setSubject(sa.client_email)
    .setAudience('https://oauth2.googleapis.com/token')
    .setIssuedAt(now)
    .setExpirationTime(now + 3600)
    .sign(privateKey);

  const res = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion,
    }),
  });
  if (!res.ok) {
    throw new Error(`Failed to mint Firestore access token: ${res.status} ${await res.text()}`);
  }
  const json = (await res.json()) as { access_token: string; expires_in: number };
  cachedToken = { value: json.access_token, expiresAt: now + json.expires_in };
  return json.access_token;
}
