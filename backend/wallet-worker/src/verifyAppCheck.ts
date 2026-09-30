import { createRemoteJWKSet, jwtVerify } from 'jose';

const JWKS = createRemoteJWKSet(new URL('https://firebaseappcheck.googleapis.com/v1/jwks'));

/**
 * Verifies a Firebase App Check token (Play Integrity on real installs,
 * debug provider on registered tester devices). Proves the request comes
 * from the genuine app, so a stolen ID token alone can't drive the Worker
 * from a script.
 */
export async function verifyAppCheckToken(token: string | null, projectNumber: string): Promise<void> {
  if (!token) throw new Error('Missing X-Firebase-AppCheck header');
  await jwtVerify(token, JWKS, {
    issuer: `https://firebaseappcheck.googleapis.com/${projectNumber}`,
    audience: `projects/${projectNumber}`,
  });
}
