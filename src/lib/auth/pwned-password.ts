import { createHash } from 'node:crypto';

/**
 * Leaked-password check (the free-plan stand-in for Supabase's own "leaked password protection",
 * which is Pro plan only). Uses the Have I Been Pwned "Pwned Passwords" range API with
 * k-anonymity: only the first 5 hex characters of the password's SHA-1 leave the server; the
 * rest of the hash is compared here. Padding is asked for so the answer's size says nothing.
 *
 * Fails open: if the service is slow or down, the password is allowed (the 12-character
 * minimum and two-step sign-in for the admin tier still apply). Never log the password or its hash.
 */
export const PWNED_PASSWORD_MESSAGE =
  'This password has appeared in a data breach. Choose a different one.';

const RANGE_URL = 'https://api.pwnedpasswords.com/range/';
const TIMEOUT_MS = 3000;

export type PwnedResult = 'pwned' | 'not_found' | 'unknown';

export async function checkPwnedPassword(
  password: string,
  fetchImpl: typeof fetch = fetch,
): Promise<PwnedResult> {
  const hash = createHash('sha1').update(password, 'utf8').digest('hex').toUpperCase();
  const prefix = hash.slice(0, 5);
  const suffix = hash.slice(5);
  try {
    const res = await fetchImpl(RANGE_URL + prefix, {
      headers: { 'Add-Padding': 'true' },
      signal: AbortSignal.timeout(TIMEOUT_MS),
      cache: 'no-store',
    });
    if (!res.ok) {
      console.error('pwned-password: check unavailable');
      return 'unknown';
    }
    const body = await res.text();
    for (const line of body.split('\n')) {
      const [lineSuffix, countText] = line.trim().split(':');
      if (lineSuffix?.toUpperCase() !== suffix) continue;
      // Padding lines carry a count of 0: they are not real breaches.
      return Number.parseInt(countText ?? '0', 10) > 0 ? 'pwned' : 'not_found';
    }
    return 'not_found';
  } catch {
    console.error('pwned-password: check unavailable');
    return 'unknown';
  }
}
