// Cross-site and size checks for /api/offline-sync. A route handler does not get the Server
// Action origin check, so it makes its own: JSON only (a cross-site form cannot send it without a
// CORS preflight, which this route never answers), an Origin header equal to this site's origin
// and, where the browser sends it, Sec-Fetch-Site same-origin. The expected origin comes from
// SITE_URL in production; request headers (Host, X-Forwarded-Host) are never trusted for it.
// Pure, so vitest tests it.

export const MAX_BODY_BYTES = 512 * 1024;

export type RequestHeaders = {
  origin: string | null;
  contentType: string | null;
  fetchSite: string | null;
};

/**
 * The origin a request must come from. Production: SITE_URL's origin, or null when it is missing
 * or not a URL (every request is then refused). Development only: SITE_URL when set, else the
 * origin the request was made to.
 */
export function expectedOrigin(input: {
  production: boolean;
  siteUrl: string | undefined;
  requestOrigin: string;
}): string | null {
  const fromSite = (() => {
    try {
      return input.siteUrl ? new URL(input.siteUrl).origin : null;
    } catch {
      return null;
    }
  })();
  if (input.production) return fromSite;
  return fromSite ?? input.requestOrigin;
}

export function sameOriginJson(
  h: RequestHeaders,
  expected: string | null,
): { ok: true } | { ok: false; status: 403 | 415; error: string } {
  const type = (h.contentType ?? '').split(';')[0]?.trim().toLowerCase();
  if (type !== 'application/json') return { ok: false, status: 415, error: 'json_only' };
  return sameOrigin(h, expected);
}

/** The Origin and Sec-Fetch-Site checks alone (also used for the GET). */
export function sameOrigin(
  h: Pick<RequestHeaders, 'origin' | 'fetchSite'>,
  expected: string | null,
): { ok: true } | { ok: false; status: 403; error: string } {
  if (h.fetchSite && h.fetchSite !== 'same-origin')
    return { ok: false, status: 403, error: 'cross_site' };
  if (!expected) return { ok: false, status: 403, error: 'cross_site' };
  if (!h.origin) return { ok: false, status: 403, error: 'cross_site' };
  let origin: string;
  try {
    origin = new URL(h.origin).origin;
  } catch {
    return { ok: false, status: 403, error: 'cross_site' };
  }
  return origin === expected && origin !== 'null'
    ? { ok: true }
    : { ok: false, status: 403, error: 'cross_site' };
}

/** True when a Content-Length header announces more than `max` bytes (or is not a number). */
export function declaredTooLarge(contentLength: string | null, max = MAX_BODY_BYTES): boolean {
  if (contentLength === null || contentLength.trim() === '') return false;
  if (!/^\d+$/.test(contentLength.trim())) return true;
  return Number(contentLength) > max;
}

/** The size of a text in bytes as UTF-8. */
export function byteLength(text: string): number {
  return new TextEncoder().encode(text).length;
}

/**
 * Reads a request body as UTF-8 text, stopping as soon as it passes `max` bytes, so a body
 * without (or with a false) Content-Length is never read whole into memory.
 */
export async function readBodyLimited(
  body: ReadableStream<Uint8Array> | null,
  max = MAX_BODY_BYTES,
): Promise<{ ok: true; text: string } | { ok: false }> {
  if (!body) return { ok: true, text: '' };
  const reader = body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > max) {
      await reader.cancel().catch(() => undefined);
      return { ok: false };
    }
    chunks.push(value);
  }
  const all = new Uint8Array(size);
  let at = 0;
  for (const c of chunks) {
    all.set(c, at);
    at += c.byteLength;
  }
  const text = new TextDecoder().decode(all);
  return byteLength(text) > max ? { ok: false } : { ok: true, text };
}
