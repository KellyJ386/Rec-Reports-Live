import { describe, expect, it } from 'vitest';
import { FetchError, type PinnedFetchOptions } from '@/lib/net/pinned-fetch-core';
import { createRinkClient, type RinkFetch } from './client-core';

const BASE = 'https://rink.example.com';
const SECRET = 's'.repeat(43);
const json = (v: unknown, type = 'application/json') => ({
  body: new TextEncoder().encode(JSON.stringify(v)),
  bytes: 0,
  redirects: 0,
  headers: { 'content-type': type },
});

function fake(answer: (url: string, opts: PinnedFetchOptions) => unknown): {
  fetch: RinkFetch;
  calls: { url: string; opts: PinnedFetchOptions }[];
} {
  const calls: { url: string; opts: PinnedFetchOptions }[] = [];
  return {
    calls,
    fetch: async (url, opts) => {
      calls.push({ url, opts });
      const r = answer(url, opts);
      if (r instanceof Error) throw r;
      const res = r as ReturnType<typeof json>;
      opts.acceptResponse?.({ status: 200, headers: res.headers } as never);
      return res;
    },
  };
}

describe('RinkReports client', () => {
  it('does nothing while RINKREPORTS_URL is not set', async () => {
    const f = fake(() => json({}));
    const client = createRinkClient({ baseUrl: null, fetch: f.fetch });
    expect(await client.preview('ABCD1234')).toEqual({ ok: false, error: 'not_set_up' });
    expect(f.calls).toHaveLength(0);
  });

  it('POSTs JSON to the fixed path with the secret in a header, never in the body', async () => {
    const f = fake(() => json({ version: 1, link_state: 'waiting' }));
    const client = createRinkClient({ baseUrl: BASE, fetch: f.fetch });
    const r = await client.poll(
      {
        version: 1,
        rec_link_id: 'x',
        rink_ref: 'r',
        state: 'pending',
        want_counts: false,
        end_sessions: [],
      },
      SECRET,
    );
    expect(r).toEqual({ ok: true, data: { version: 1, link_state: 'waiting' } });
    const call = f.calls[0]!;
    expect(call.url).toBe(`${BASE}/api/rec-link/v1/poll`);
    expect(call.opts.method).toBe('POST');
    expect(call.opts.headers?.Authorization).toBe(`Bearer ${SECRET}`);
    expect(new TextDecoder().decode(call.opts.body)).not.toContain(SECRET);
  });

  it('turns failures into one code from a fixed list', async () => {
    const cases: [unknown, string][] = [
      [new FetchError('timeout', 'x'), 'timeout'],
      [new FetchError('http_status', 'x', 403), 'refused'],
      [new FetchError('http_status', 'x', 500), 'http'],
      [new FetchError('redirect_invalid', 'x'), 'bad_answer'],
      [new Error('boom'), 'network'],
      [json({ version: 1, rink_name: 'Lakeside' }, 'text/html'), 'bad_answer'],
      [json({ version: 1, rink_name: 'Lakeside', extra: 1 }), 'bad_answer'],
    ];
    for (const [answer, code] of cases) {
      const f = fake(() => answer);
      const r = await createRinkClient({ baseUrl: BASE, fetch: f.fetch }).preview('ABCD1234');
      expect(r).toEqual({ ok: false, error: code });
    }
  });

  it('claims a code with the link id, the secret it will send and the names', async () => {
    const f = fake(() =>
      json({
        version: 1,
        rink_ref: 'rink_1',
        rink_name: 'Lakeside Arena',
        rink_secret: 'k'.repeat(43),
      }),
    );
    const r = await createRinkClient({ baseUrl: BASE, fetch: f.fetch }).claim({
      code: 'ABCD1234',
      linkId: 'link',
      sendSecret: SECRET,
      organizationName: 'Lakeside Parks',
      locationName: 'North Rink',
    });
    expect(r.ok).toBe(true);
    const sent = JSON.parse(new TextDecoder().decode(f.calls[0]!.opts.body)) as Record<
      string,
      unknown
    >;
    expect(sent).toEqual({
      version: 1,
      code: 'ABCD1234',
      rec_link_id: 'link',
      rec_secret: SECRET,
      organization_name: 'Lakeside Parks',
      location_name: 'North Rink',
    });
  });
});
