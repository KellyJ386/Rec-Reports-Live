// Cross-site request checks for /api/offline-sync. A route handler does not get the Server Action
// origin check, so it makes its own: JSON only (a cross-site form cannot send it without a CORS
// preflight, which this route never answers), an Origin header naming this host, and, where the
// browser sends it, Sec-Fetch-Site same-origin. Pure, so vitest tests it.

export type RequestHeaders = {
  origin: string | null;
  host: string | null;
  contentType: string | null;
  fetchSite: string | null;
};

export function sameOriginJson(
  h: RequestHeaders,
): { ok: true } | { ok: false; status: 403 | 415; error: string } {
  const type = (h.contentType ?? '').split(';')[0]?.trim().toLowerCase();
  if (type !== 'application/json') return { ok: false, status: 415, error: 'json_only' };
  if (h.fetchSite && h.fetchSite !== 'same-origin')
    return { ok: false, status: 403, error: 'cross_site' };
  if (!h.origin || !h.host) return { ok: false, status: 403, error: 'cross_site' };
  let originHost: string;
  try {
    originHost = new URL(h.origin).host;
  } catch {
    return { ok: false, status: 403, error: 'cross_site' };
  }
  const host = h.host.split(',')[0]?.trim().toLowerCase();
  return originHost.toLowerCase() === host
    ? { ok: true }
    : { ok: false, status: 403, error: 'cross_site' };
}
