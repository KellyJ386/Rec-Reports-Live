import { describe, expect, it } from 'vitest';

import {
  FETCH_LIMITS,
  normalizeHttpsUrl,
  pinnedFetchCore,
  FetchError,
  type PinnedFetchDeps,
  type PinnedFetchOptions,
  type ResolvedAddress,
  type TransportRequest,
  type TransportResponse,
  type UrlCheck,
} from './pinned-fetch-core';

// The generic guarded transport, driven through its injectable lookup and
// transport (no sockets). The iCal feed's own suite (external-schedule/
// fetch-core.test.ts) exercises the same core through its wrapper; this file
// pins the rules that every caller inherits.

const PUBLIC: ResolvedAddress = { address: '93.184.216.34', family: 4 };

function body(bytes: Uint8Array | string, chunk = 1024): AsyncIterable<Uint8Array> {
  const b = typeof bytes === 'string' ? new TextEncoder().encode(bytes) : bytes;
  return {
    async *[Symbol.asyncIterator]() {
      for (let i = 0; i < b.length; i += chunk) yield b.slice(i, i + chunk);
    },
  };
}

const ok = (
  content: Uint8Array | string,
  headers: Record<string, string> = {},
): TransportResponse => ({
  status: 200,
  headers,
  body: body(content),
});
const redirect = (to: string, status = 302): TransportResponse => ({
  status,
  headers: { location: to },
  body: body(''),
});

// A deliberately plain policy: https, nothing else. The real policies (feed,
// image) are tested with their own suites.
const httpsOnly = (raw: string): UrlCheck => {
  try {
    const u = new URL(raw);
    return u.protocol === 'https:' ? { ok: true, url: u.href } : { ok: false, error: 'https only' };
  } catch {
    return { ok: false, error: 'bad url' };
  }
};

const OPTS: PinnedFetchOptions = {
  normalizeUrl: httpsOnly,
  timeoutMs: 5_000,
  maxBytes: 1024,
  maxRedirects: 3,
};

type Script = {
  dns?: Record<string, ResolvedAddress[]>;
  responses: Record<string, TransportResponse | (() => Promise<TransportResponse>)>;
};

function deps(s: Script) {
  const requests: TransportRequest[] = [];
  const lookups: string[] = [];
  const d: PinnedFetchDeps = {
    async lookup(host) {
      lookups.push(host);
      return s.dns?.[host] ?? [PUBLIC];
    },
    async transport(req) {
      requests.push(req);
      const r = s.responses[req.url.href];
      if (!r) throw new Error(`no scripted response for ${req.url.href}`);
      return typeof r === 'function' ? r() : r;
    },
  };
  return { d, requests, lookups };
}

const code = async (p: Promise<unknown>) => {
  try {
    await p;
  } catch (e) {
    if (e instanceof FetchError) return e.code;
    throw e;
  }
  return 'no error';
};

describe('pinnedFetchCore — SSRF', () => {
  it('refuses a public host that 302s to the cloud metadata address, and never connects to it', async () => {
    const { d, requests, lookups } = deps({
      responses: {
        'https://cdn.example.com/logo.png': redirect('https://169.254.169.254/latest/meta-data/'),
      },
    });
    expect(await code(pinnedFetchCore('https://cdn.example.com/logo.png', d, OPTS))).toBe(
      'blocked_address',
    );
    expect(requests.map((r) => r.url.hostname)).toEqual(['cdn.example.com']);
    expect(lookups).toEqual(['cdn.example.com']); // the literal needs no DNS
  });

  it('refuses a redirect to a private IP literal in any common form', async () => {
    for (const to of [
      'https://10.0.0.5/x',
      'https://192.168.1.1/x',
      'https://172.16.0.1/x',
      'https://127.0.0.1/x',
      'https://[::1]/x',
      'https://[::ffff:169.254.169.254]/x',
    ]) {
      const { d, requests } = deps({ responses: { 'https://cdn.example.com/a': redirect(to) } });
      expect(await code(pinnedFetchCore('https://cdn.example.com/a', d, OPTS))).toBe(
        'blocked_address',
      );
      expect(requests).toHaveLength(1);
    }
  });

  it('re-resolves after a redirect and refuses a public host that redirects to a name resolving to RFC1918', async () => {
    const { d, requests } = deps({
      dns: { 'internal.example.com': [{ address: '10.1.2.3', family: 4 }] },
      responses: { 'https://cdn.example.com/a': redirect('https://internal.example.com/secret') },
    });
    expect(await code(pinnedFetchCore('https://cdn.example.com/a', d, OPTS))).toBe(
      'blocked_address',
    );
    expect(requests).toHaveLength(1);
  });

  it('refuses a host that resolves to a private address before connecting', async () => {
    for (const address of [
      '10.0.0.5',
      '172.20.0.1',
      '192.168.0.10',
      '169.254.169.254',
      '127.0.0.1',
      '100.64.0.1',
    ]) {
      const { d, requests } = deps({
        dns: { 'cdn.example.com': [{ address, family: 4 }] },
        responses: {},
      });
      expect(await code(pinnedFetchCore('https://cdn.example.com/a', d, OPTS))).toBe(
        'blocked_address',
      );
      expect(requests).toHaveLength(0);
    }
  });

  it('refuses a host with mixed public + private records, whichever order DNS returns them', async () => {
    const priv: ResolvedAddress = { address: '10.0.0.7', family: 4 };
    for (const records of [
      [PUBLIC, priv],
      [priv, PUBLIC],
    ]) {
      const { d, requests } = deps({
        dns: { 'cdn.example.com': records },
        responses: { 'https://cdn.example.com/a': ok('x') },
      });
      expect(await code(pinnedFetchCore('https://cdn.example.com/a', d, OPTS))).toBe(
        'blocked_address',
      );
      expect(requests).toHaveLength(0);
    }
  });

  it('refuses a host whose IPv6 record is private (loopback, ULA, link-local, mapped)', async () => {
    for (const address of ['::1', 'fd00::1', 'fe80::1', '::ffff:10.0.0.1']) {
      const { d } = deps({
        dns: { 'cdn.example.com': [PUBLIC, { address, family: 6 }] },
        responses: {},
      });
      expect(await code(pinnedFetchCore('https://cdn.example.com/a', d, OPTS))).toBe(
        'blocked_address',
      );
    }
  });

  it('pins the connection to the address it checked, not to a later re-resolution (DNS rebinding)', async () => {
    // First answer is public; a second lookup would answer 10.0.0.1. The core
    // must hand the transport the first, checked address and never ask again.
    let calls = 0;
    const requests: TransportRequest[] = [];
    const d: PinnedFetchDeps = {
      async lookup() {
        calls++;
        return calls === 1 ? [PUBLIC] : [{ address: '10.0.0.1', family: 4 }];
      },
      async transport(req) {
        requests.push(req);
        return ok('hello');
      },
    };
    const r = await pinnedFetchCore('https://rebind.example.com/a', d, OPTS);
    expect(new TextDecoder().decode(r.body)).toBe('hello');
    expect(calls).toBe(1);
    expect(requests).toHaveLength(1);
    expect(requests[0]!.address).toEqual(PUBLIC);
  });

  it("answers 'resolves to a private address' and 'does not resolve' with the SAME message", async () => {
    const msg = async (kind: 'private' | 'nxdomain') => {
      const d: PinnedFetchDeps = {
        lookup: async () => {
          if (kind === 'nxdomain') throw new Error('ENOTFOUND internal.example.com');
          return [{ address: '10.0.0.9', family: 4 }];
        },
        transport: async () => ok('x'),
      };
      try {
        await pinnedFetchCore('https://internal.example.com/a', d, OPTS);
      } catch (e) {
        return (e as FetchError).message;
      }
      return 'no error';
    };
    expect(await msg('private')).toBe(await msg('nxdomain'));
    expect(await msg('private')).not.toContain('internal.example.com');
  });

  it("applies the caller's URL policy to the typed URL (no lookup) and to every redirect target", async () => {
    const typed = deps({ responses: {} });
    expect(await code(pinnedFetchCore('http://cdn.example.com/a', typed.d, OPTS))).toBe(
      'invalid_url',
    );
    expect(typed.lookups).toHaveLength(0);

    const hop = deps({
      responses: { 'https://cdn.example.com/a': redirect('http://cdn.example.com/b') },
    });
    expect(await code(pinnedFetchCore('https://cdn.example.com/a', hop.d, OPTS))).toBe(
      'redirect_invalid',
    );
    expect(hop.requests).toHaveLength(1);
  });

  it('treats an unparseable Location as its own failure', async () => {
    const { d } = deps({ responses: { 'https://cdn.example.com/a': redirect('https://[bad') } });
    expect(await code(pinnedFetchCore('https://cdn.example.com/a', d, OPTS))).toBe(
      'redirect_unparseable',
    );
  });
});

describe('pinnedFetchCore — redirects', () => {
  it('follows redirects (relative ones too), re-checking the host each hop, and reports the count', async () => {
    const { d, lookups } = deps({
      responses: {
        'https://a.example.com/1': redirect('https://b.example.com/2', 301),
        'https://b.example.com/2': redirect('/3', 307),
        'https://b.example.com/3': ok('done'),
      },
    });
    const r = await pinnedFetchCore('https://a.example.com/1', d, OPTS);
    expect(r.redirects).toBe(2);
    expect(lookups).toEqual(['a.example.com', 'b.example.com', 'b.example.com']);
  });

  it('caps redirects and cannot loop forever', async () => {
    const { d, requests } = deps({
      responses: { 'https://a.example.com/f': redirect('https://a.example.com/f') },
    });
    expect(await code(pinnedFetchCore('https://a.example.com/f', d, OPTS))).toBe(
      'too_many_redirects',
    );
    expect(requests).toHaveLength(4); // the first request plus three followed redirects
  });

  it('honours a lower maxRedirects', async () => {
    const { d } = deps({
      responses: {
        'https://a.example.com/1': redirect('https://a.example.com/2'),
        'https://a.example.com/2': ok('x'),
      },
    });
    expect(
      await code(pinnedFetchCore('https://a.example.com/1', d, { ...OPTS, maxRedirects: 0 })),
    ).toBe('too_many_redirects');
  });

  it('treats a 3xx with no Location as an HTTP error carrying the status', async () => {
    const { d } = deps({
      responses: { 'https://a.example.com/f': { status: 302, headers: {}, body: body('') } },
    });
    try {
      await pinnedFetchCore('https://a.example.com/f', d, OPTS);
      expect.unreachable();
    } catch (e) {
      expect((e as FetchError).code).toBe('http_status');
      expect((e as FetchError).status).toBe(302);
    }
  });
});

describe('pinnedFetchCore — POST (RinkReports add-on)', () => {
  const json = new TextEncoder().encode('{"version":1}');

  it('sends the method and the body once, and reads the answer', async () => {
    const { d, requests } = deps({ responses: { 'https://rink.example.com/api': ok('{"ok":1}') } });
    const r = await pinnedFetchCore('https://rink.example.com/api', d, {
      ...OPTS,
      method: 'POST',
      body: json,
    });
    expect(new TextDecoder().decode(r.body)).toBe('{"ok":1}');
    expect(requests).toHaveLength(1);
    expect(requests[0]!.method).toBe('POST');
    expect(requests[0]!.body).toEqual(json);
  });

  it('follows no redirect at all, even when redirects are allowed, so the body never moves', async () => {
    const { d, requests } = deps({
      responses: { 'https://rink.example.com/api': redirect('https://other.example.com/api', 307) },
    });
    expect(
      await code(
        pinnedFetchCore('https://rink.example.com/api', d, {
          ...OPTS,
          maxRedirects: 3,
          method: 'POST',
          body: json,
        }),
      ),
    ).toBe('redirect_invalid');
    expect(requests).toHaveLength(1);
  });

  it('refuses a body on a GET and a body over 64 KB', async () => {
    const { d, requests } = deps({ responses: {} });
    expect(
      await code(pinnedFetchCore('https://rink.example.com/api', d, { ...OPTS, body: json })),
    ).toBe('invalid_url');
    expect(
      await code(
        pinnedFetchCore('https://rink.example.com/api', d, {
          ...OPTS,
          method: 'POST',
          body: new Uint8Array(64 * 1024 + 1),
        }),
      ),
    ).toBe('too_large');
    expect(requests).toHaveLength(0);
  });

  it('keeps a GET a GET with no body', async () => {
    const { d, requests } = deps({ responses: { 'https://rink.example.com/api': ok('x') } });
    await pinnedFetchCore('https://rink.example.com/api', d, OPTS);
    expect(requests[0]!.method).toBeUndefined();
    expect(requests[0]!.body).toBeUndefined();
  });
});

describe('pinnedFetchCore — limits and responses', () => {
  it('returns the body, headers and byte count of a 200', async () => {
    const { d, requests } = deps({
      responses: { 'https://a.example.com/f': ok('hello', { 'content-type': 'text/plain' }) },
    });
    const r = await pinnedFetchCore('https://a.example.com/f', d, {
      ...OPTS,
      headers: { Accept: 'x/y' },
    });
    expect(new TextDecoder().decode(r.body)).toBe('hello');
    expect(r.bytes).toBe(5);
    expect(r.headers['content-type']).toBe('text/plain');
    expect(requests[0]!.headers).toEqual({ Accept: 'x/y', 'Accept-Encoding': 'identity' });
  });

  it('always asks for an uncompressed body, even if the caller asks otherwise', async () => {
    const { d, requests } = deps({ responses: { 'https://a.example.com/f': ok('x') } });
    await pinnedFetchCore('https://a.example.com/f', d, {
      ...OPTS,
      headers: { 'Accept-Encoding': 'gzip' },
    });
    expect(requests[0]!.headers['Accept-Encoding']).toBe('identity');
  });

  it('refuses a body over the cap while streaming, and releases the connection', async () => {
    let closed = false;
    const { d } = deps({
      responses: {
        'https://a.example.com/f': {
          status: 200,
          headers: {},
          body: body(new Uint8Array(4096).fill(65), 512),
          close: () => (closed = true),
        },
      },
    });
    expect(await code(pinnedFetchCore('https://a.example.com/f', d, OPTS))).toBe('too_large');
    expect(closed).toBe(true);
  });

  it('refuses on Content-Length alone, before reading a byte', async () => {
    let read = false;
    const { d } = deps({
      responses: {
        'https://a.example.com/f': {
          status: 200,
          headers: { 'content-length': '999999' },
          body: {
            async *[Symbol.asyncIterator]() {
              read = true;
              yield new Uint8Array(1);
            },
          },
        },
      },
    });
    expect(await code(pinnedFetchCore('https://a.example.com/f', d, OPTS))).toBe('too_large');
    expect(read).toBe(false);
  });

  it('accepts a body exactly at the cap', async () => {
    const { d } = deps({
      responses: { 'https://a.example.com/f': ok(new Uint8Array(1024).fill(65)) },
    });
    expect((await pinnedFetchCore('https://a.example.com/f', d, OPTS)).bytes).toBe(1024);
  });

  it('rejects non-200 statuses and compressed responses', async () => {
    for (const status of [204, 401, 404, 500]) {
      const { d } = deps({
        responses: { 'https://a.example.com/f': { status, headers: {}, body: body('') } },
      });
      expect(await code(pinnedFetchCore('https://a.example.com/f', d, OPTS))).toBe('http_status');
    }
    const { d } = deps({
      responses: { 'https://a.example.com/f': ok('x', { 'content-encoding': 'gzip' }) },
    });
    expect(await code(pinnedFetchCore('https://a.example.com/f', d, OPTS))).toBe(
      'unsupported_encoding',
    );
  });

  it('lets the caller refuse a response from its headers BEFORE the body is read', async () => {
    let read = false;
    let closed = false;
    const { d } = deps({
      responses: {
        'https://a.example.com/f': {
          status: 200,
          headers: { 'content-type': 'text/html' },
          body: {
            async *[Symbol.asyncIterator]() {
              read = true;
              yield new Uint8Array(1);
            },
          },
          close: () => (closed = true),
        },
      },
    });
    const refuse: PinnedFetchOptions['acceptResponse'] = ({ headers }) => {
      if (headers['content-type'] !== 'image/png') throw new FetchError('rejected', 'not an image');
    };
    expect(
      await code(
        pinnedFetchCore('https://a.example.com/f', d, { ...OPTS, acceptResponse: refuse }),
      ),
    ).toBe('rejected');
    expect(read).toBe(false);
    expect(closed).toBe(true);
  });

  it('times out a server that never answers, across the WHOLE fetch', async () => {
    const { d } = deps({
      responses: { 'https://a.example.com/f': () => new Promise<TransportResponse>(() => {}) },
    });
    const t0 = Date.now();
    expect(
      await code(pinnedFetchCore('https://a.example.com/f', d, { ...OPTS, timeoutMs: 50 })),
    ).toBe('timeout');
    expect(Date.now() - t0).toBeLessThan(2000);
  });

  it('times out a server that stalls mid-body and a DNS lookup that never returns', async () => {
    const stalled: TransportResponse = {
      status: 200,
      headers: {},
      body: {
        async *[Symbol.asyncIterator]() {
          yield new Uint8Array(1);
          await new Promise(() => {});
        },
      },
    };
    const { d } = deps({ responses: { 'https://a.example.com/f': stalled } });
    expect(
      await code(pinnedFetchCore('https://a.example.com/f', d, { ...OPTS, timeoutMs: 50 })),
    ).toBe('timeout');

    const hung: PinnedFetchDeps = {
      lookup: () => new Promise(() => {}),
      transport: async () => ok('x'),
    };
    expect(
      await code(pinnedFetchCore('https://a.example.com/f', hung, { ...OPTS, timeoutMs: 50 })),
    ).toBe('timeout');
  });

  it('maps a transport failure to a generic error that leaks nothing', async () => {
    const d: PinnedFetchDeps = {
      lookup: async () => [PUBLIC],
      transport: async () => {
        throw new Error(
          'connect ECONNREFUSED 93.184.216.34:443 https://a.example.com/f?token=hunter2hunter2',
        );
      },
    };
    try {
      await pinnedFetchCore('https://a.example.com/f?token=hunter2hunter2', d, OPTS);
      expect.unreachable();
    } catch (e) {
      expect((e as FetchError).code).toBe('network');
      expect((e as FetchError).message).not.toMatch(/hunter2|93\.184|ECONNREFUSED/);
    }
  });
});

describe('normalizeHttpsUrl (built-in policy)', () => {
  const bad = [
    'http://example.com/a.ics',
    'ftp://example.com/a.ics',
    'https://user:pw@example.com/a.ics',
    'https://example.com:8443/a.ics',
    'https://localhost/a.ics',
    'https://printer.local/a.ics',
    'https://intranet/a.ics',
    '',
    '   ',
    `https://example.com/${'a'.repeat(3000)}`,
  ];
  it('refuses each unsafe form without echoing the address', () => {
    for (const raw of bad) {
      const r = normalizeHttpsUrl(raw);
      expect(r.ok, raw.slice(0, 40)).toBe(false);
      if (!r.ok) expect(r.error).not.toMatch(/example|pw|8443/);
    }
  });
  it('accepts https on 443, drops the fragment', () => {
    expect(normalizeHttpsUrl('https://Example.com:443/a.ics?x=1#frag')).toEqual({
      ok: true,
      url: 'https://example.com/a.ics?x=1',
    });
  });
  it('is applied with no caller policy: a typed http URL and a redirect to port 8443 are refused', async () => {
    const a = deps({ responses: {} });
    expect(await code(pinnedFetchCore('http://example.com/a', a.d, {}))).toBe('invalid_url');
    const b = deps({
      responses: { 'https://example.com/a': redirect('https://example.com:8443/b') },
    });
    expect(await code(pinnedFetchCore('https://example.com/a', b.d, {}))).toBe('redirect_invalid');
    expect(b.requests).toHaveLength(1);
  });
  it('uses the spec defaults: 3 redirects, 5 MB', async () => {
    const hops: Record<string, TransportResponse> = {};
    for (let i = 0; i < 5; i++)
      hops[`https://example.com/${i}`] = redirect(`https://example.com/${i + 1}`);
    const a = deps({ responses: hops });
    expect(await code(pinnedFetchCore('https://example.com/0', a.d, {}))).toBe(
      'too_many_redirects',
    );
    expect(FETCH_LIMITS).toEqual({ timeoutMs: 10_000, maxBytes: 5 * 1024 * 1024, maxRedirects: 3 });
    const big = deps({
      responses: {
        'https://example.com/b': ok('x', { 'content-length': String(6 * 1024 * 1024) }),
      },
    });
    expect(await code(pinnedFetchCore('https://example.com/b', big.d, {}))).toBe('too_large');
  });
});
