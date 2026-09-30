import { createRemoteJWKSet, jwtVerify } from 'jose';

// Google's published JWKS for verifying Firebase Auth ID tokens. Cached by
// `jose` across requests within the same Worker isolate.
const JWKS = createRemoteJWKSet(
  new URL('https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com'),
);

/**
 * Verifies a Firebase Auth ID token and returns the user's uid.
 * Throws if the token is missing, expired, malformed, or signed for a
 * different Firebase project — callers must catch this and respond 401.
 * This is the only thing that establishes "who is calling," so the wallet
 * deduction below it can never be attributed to the wrong user.
 */
export async function verifyFirebaseIdToken(
  authHeader: string | null,
  projectId: string,
): Promise<string> {
  if (!authHeader?.startsWith('Bearer ')) {
    throw new Error('Missing Authorization: Bearer <token> header');
  }
  const token = authHeader.slice('Bearer '.length);
  const { payload } = await jwtVerify(token, JWKS, {
    issuer: `https://securetoken.google.com/${projectId}`,
    audience: projectId,
  });
  if (typeof payload.sub !== 'string' || payload.sub.length === 0) {
    throw new Error('Token has no subject (uid)');
  }
  return payload.sub;
}
