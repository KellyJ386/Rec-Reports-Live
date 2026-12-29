import { isIP } from 'node:net';

import { isBlockedIp } from './ip-guard';

// The SSRF-safe HTTPS fetch, with the network injected so every rule below is
// unit-testable without a socket. It is the ONE guarded transport for any
// server-side fetch of a URL a person typed (outside schedule feeds):
// do not write a second one, and do not call a bare `fetch(userUrl)`.
//
// pinned-fetch.ts supplies the real DNS lookup and an https transport that
// CONNECTS TO THE ADDRESS WE CHECKED (pinned), so a name that re-resolves to a
// private address after the check (DNS rebinding) is never followed. Because
// the transport never follows redirects itself, each hop is validated and
// re-resolved here.
//
// Rules: every address a hostname resolves to must be public (one private
// address refuses the host); the address is re-checked after every redirect,
// and the redirect count is capped; one wall-clock budget covers DNS, every
// hop and the body; the body is capped; no content-encoding (we ask for
// identity, so a compression bomb cannot inflate past the cap).
//
// URL policy is built in (normalizeHttpsUrl: https, port 443, no credentials,
// no internal-looking names) and applied to the typed URL and to every redirect
// target; a caller may only add a stricter `normalizeUrl`. What a good response
// looks like (content type, magic bytes) is the caller's `acceptResponse` and its own
// post-checks.

export type ResolvedAddress = { address: string; family: 4 | 6 };

export type TransportRequest = {
  url: URL;
  /** The already-checked address to connect to. */
  address: ResolvedAddress;
  headers: Record<string, string>;
  signal: AbortSignal;
  /** GET unless the caller asked for POST. */
  method?: 'GET' | 'POST';
  /** The request body of a POST. */
  body?: Uint8Array;
};

export type TransportResponse = {
  status: number;
  /** Lower-cased header names. */
  headers: Record<string, string | undefined>;
  body: AsyncIterable<Uint8Array>;
  /** Release the connection without reading the rest. */
  close?: () => void;
};

export type PinnedFetchDeps = {
  lookup: (hostname: string, signal: AbortSignal) => Promise<ResolvedAddress[]>;
  transport: (req: TransportRequest) => Promise<TransportResponse>;
  /** Overridable for tests; production uses ip-guard's isBlockedIp. */
  isBlockedIp?: (ip: string) => boolean;
};

export type FetchErrorCode =
  | 'invalid_url'
  | 'blocked_address'
  | 'dns_failed'
  | 'too_many_redirects'
  | 'redirect_invalid'
  | 'redirect_unparseable'
  | 'http_status'
  | 'unsupported_encoding'
  | 'too_large'
  | 'timeout'
  | 'network'
  | 'interrupted'
  | 'rejected';

/**
 * A failure of the guarded fetch. `message` never contains the URL, a redirect
 * target, a query string or a resolved address, so callers may log or surface
 * it; they usually re-word it per code for their own audience.
 */
export class FetchError extends Error {
  readonly code: FetchErrorCode;
  /** The upstream HTTP status, for `http_status` only. */
  readonly status?: number;
  constructor(code: FetchErrorCode, message: string, status?: number) {
    super(message);
    this.name = 'FetchError';
    this.code = code;
    this.status = status;
  }
}

export type UrlCheck = { ok: true; url: string } | { ok: false; error: string };

/** The spec's numbers, in one place. */
export const FETCH_LIMITS = {
  timeoutMs: 10_000,
  maxBytes: 5 * 1024 * 1024,
  maxRedirects: 3,
} as const;

const MAX_URL_CHARS = 2048;
const BLOCKED_SUFFIXES = ['.localhost', '.local', '.internal', '.lan', '.home.arpa'];

/**
 * The built-in URL policy: https only, port 443 only, no user name or password, no fragment,
 * no obviously internal host name. The address check (ip-guard) is what really enforces the
 * network side at connect time. Error strings never echo the URL.
 */
export function normalizeHttpsUrl(raw: string): UrlCheck {
  const trimmed = (raw ?? '').trim();
  if (!trimmed) return { ok: false, error: 'Enter an address.' };
  if (trimmed.length > MAX_URL_CHARS) return { ok: false, error: 'That address is too long.' };
  if (!/^https:\/\//i.test(trimmed)) {
    return { ok: false, error: 'The address must start with https://.' };
  }
  let u: URL;
  try {
    u = new URL(trimmed);
  } catch {
    return { ok: false, error: 'That does not look like a valid address.' };
  }
  if (u.protocol !== 'https:') return { ok: false, error: 'The address must use https.' };
  if (u.username || u.password) {
    return { ok: false, error: 'The address must not contain a user name or password.' };
  }
  if (u.port && u.port !== '443') {
    return { ok: false, error: 'Only the standard HTTPS port is supported.' };
  }
  const host = u.hostname
    .toLowerCase()
    .replace(/^\[|\]$/g, '')
    .replace(/\.+$/, '');
  if (!host) return { ok: false, error: 'That address has no host name.' };
  if (host === 'localhost' || BLOCKED_SUFFIXES.some((x) => host.endsWith(x))) {
    return { ok: false, error: 'That host name is not allowed.' };
  }
  if (!isIP(host) && !host.includes('.')) {
    return { ok: false, error: 'That host name is not allowed.' };
  }
  u.hash = '';
  return { ok: true, url: u.href };
}

function checkUrl(raw: string, extra?: (raw: string) => UrlCheck): UrlCheck {
  const base = normalizeHttpsUrl(raw);
  if (!base.ok || !extra) return base;
  return extra(base.url);
}

export type PinnedFetchOptions = {
  /**
   * An extra URL policy, applied AFTER the built-in one (normalizeHttpsUrl) to
   * the typed URL AND every redirect target. It can only tighten the rules.
   * The error text may be shown to a person, so it must never echo the URL.
   */
  normalizeUrl?: (raw: string) => UrlCheck;
  /** Wall-clock budget for the WHOLE fetch, redirects included. Default 10 s. */
  timeoutMs?: number;
  /** Default 5 MB. */
  maxBytes?: number;
  /** Default 3. Always 0 for a POST. */
  maxRedirects?: number;
  /**
   * POST sends `body` once and follows NO redirect at all (a 3xx is refused), so whatever the body
   * carries (a link secret, for the RinkReports add-on) can never follow a redirect to another
   * address. Default GET.
   */
  method?: 'GET' | 'POST';
  /** The body of a POST (at most 64 KB). Refused for a GET. */
  body?: Uint8Array;
  /** Extra request headers. `Accept-Encoding: identity` is always set. */
  headers?: Record<string, string>;
  /**
   * Called for a 200 response before any body byte is read. Throw to refuse
   * (a FetchError, ideally code "rejected"); the connection is released.
   */
  acceptResponse?: (head: { status: number; headers: Record<string, string | undefined> }) => void;
};

export type PinnedFetchResult = {
  body: Uint8Array;
  bytes: number;
  redirects: number;
  /** The final response's headers, lower-cased names. */
  headers: Record<string, string | undefined>;
};

function abortable<T>(p: Promise<T>, signal: AbortSignal): Promise<T> {
  if (signal.aborted) return Promise.reject(timeoutError());
  return new Promise<T>((resolve, reject) => {
    const onAbort = () => reject(timeoutError());
    signal.addEventListener('abort', onAbort, { once: true });
    p.then(
      (v) => {
        signal.removeEventListener('abort', onAbort);
        resolve(v);
      },
      (e) => {
        signal.removeEventListener('abort', onAbort);
        reject(e);
      },
    );
  });
}

const UNREACHABLE_HOST = 'The host could not be reached.';

function timeoutError(): FetchError {
  return new FetchError('timeout', 'The server took too long to respond.');
}

export async function pinnedFetchCore(
  rawUrl: string,
  deps: PinnedFetchDeps,
  opts: PinnedFetchOptions = {},
): Promise<PinnedFetchResult> {
  const timeoutMs = opts.timeoutMs ?? FETCH_LIMITS.timeoutMs;
  const maxBytes = opts.maxBytes ?? FETCH_LIMITS.maxBytes;
  const method = opts.method ?? 'GET';
  if (method === 'GET' && opts.body !== undefined) {
    throw new FetchError('invalid_url', 'A GET request has no body.');
  }
  if (method === 'POST' && (opts.body?.byteLength ?? 0) > 64 * 1024) {
    throw new FetchError('too_large', 'The request is larger than the size limit.');
  }
  // A POST never follows a redirect.
  const maxRedirects = method === 'POST' ? 0 : (opts.maxRedirects ?? FETCH_LIMITS.maxRedirects);
  const blocked = deps.isBlockedIp ?? isBlockedIp;
  const requestHeaders = { ...opts.headers, 'Accept-Encoding': 'identity' };

  const first = checkUrl(rawUrl, opts.normalizeUrl);
  if (!first.ok) throw new FetchError('invalid_url', first.error);

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  const { signal } = controller;

  try {
    let current = new URL(first.url);

    for (let hop = 0; hop <= maxRedirects; hop++) {
      const host = current.hostname.replace(/^\[|\]$/g, '');

      let addresses: ResolvedAddress[];
      const literal = isIP(host);
      if (literal) {
        addresses = [{ address: host, family: literal === 6 ? 6 : 4 }];
      } else {
        try {
          addresses = await abortable(deps.lookup(host, signal), signal);
        } catch (e) {
          if (e instanceof FetchError) throw e;
          throw new FetchError('dns_failed', UNREACHABLE_HOST);
        }
      }
      if (addresses.length === 0) {
        throw new FetchError('dns_failed', UNREACHABLE_HOST);
      }
      // Every address must be public: a host with ANY private record is refused,
      // not "the first public one".
      if (addresses.some((a) => blocked(a.address))) {
        // Same wording as an unresolvable host: telling an editor "this
        // internal name exists" would make the form a probe of the network
        // behind us. The distinct codes stay for logs and tests.
        throw new FetchError('blocked_address', UNREACHABLE_HOST);
      }

      let res: TransportResponse;
      try {
        res = await abortable(
          deps.transport({
            url: current,
            address: addresses[0]!,
            headers: requestHeaders,
            signal,
            ...(method === 'POST' ? { method, body: opts.body ?? new Uint8Array(0) } : {}),
          }),
          signal,
        );
      } catch (e) {
        if (e instanceof FetchError) throw e;
        // Node network errors embed the host/IP/URL; keep only the failure class.
        throw new FetchError('network', 'Could not connect to the server.');
      }

      if (res.status >= 300 && res.status < 400) {
        res.close?.();
        const location = res.headers['location'];
        if (!location) {
          throw new FetchError(
            'http_status',
            `The server answered with status ${res.status}.`,
            res.status,
          );
        }
        if (method === 'POST') {
          throw new FetchError(
            'redirect_invalid',
            'The server redirected a request that must not move.',
          );
        }
        if (hop === maxRedirects) {
          throw new FetchError('too_many_redirects', 'The server redirected too many times.');
        }
        let next: URL;
        try {
          next = new URL(location, current);
        } catch {
          throw new FetchError(
            'redirect_unparseable',
            'The server redirected to an invalid address.',
          );
        }
        // Same validation as a typed URL (the caller's policy).
        const checked = checkUrl(next.href, opts.normalizeUrl);
        if (!checked.ok) {
          throw new FetchError(
            'redirect_invalid',
            'The server redirected to an address that is not allowed.',
          );
        }
        current = new URL(checked.url);
        continue;
      }

      if (res.status !== 200) {
        res.close?.();
        throw new FetchError(
          'http_status',
          `The server answered with status ${res.status}.`,
          res.status,
        );
      }

      const encoding = (res.headers['content-encoding'] ?? '').trim().toLowerCase();
      if (encoding && encoding !== 'identity') {
        res.close?.();
        throw new FetchError(
          'unsupported_encoding',
          'The server sent a compressed response, which is not supported.',
        );
      }
      if (opts.acceptResponse) {
        try {
          opts.acceptResponse({ status: res.status, headers: res.headers });
        } catch (e) {
          res.close?.();
          throw e;
        }
      }
      const declaredHeader = (res.headers['content-length'] ?? '').trim();
      const declared = declaredHeader === '' ? NaN : Number(declaredHeader);
      if (Number.isFinite(declared) && declared > maxBytes) {
        res.close?.();
        throw new FetchError('too_large', 'The response is larger than the size limit.');
      }

      const chunks: Uint8Array[] = [];
      let bytes = 0;
      try {
        const iterator = res.body[Symbol.asyncIterator]();
        for (;;) {
          const next = await abortable(iterator.next(), signal);
          if (next.done) break;
          bytes += next.value.byteLength;
          if (bytes > maxBytes) {
            res.close?.();
            throw new FetchError('too_large', 'The response is larger than the size limit.');
          }
          chunks.push(next.value);
        }
      } catch (e) {
        res.close?.();
        if (e instanceof FetchError) throw e;
        throw new FetchError('interrupted', 'The connection was interrupted.');
      }

      const merged = new Uint8Array(bytes);
      let off = 0;
      for (const c of chunks) {
        merged.set(c, off);
        off += c.byteLength;
      }
      return { body: merged, bytes, redirects: hop, headers: res.headers };
    }
    // Unreachable: the loop either returns or throws.
    throw new FetchError('too_many_redirects', 'The server redirected too many times.');
  } finally {
    clearTimeout(timer);
    controller.abort();
  }
}
