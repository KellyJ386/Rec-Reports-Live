import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('server-only', () => ({}));

let blocked = false;
let fetchResult: () => Promise<unknown> = async () => ({});
const fetchedUrls: string[] = [];
vi.mock('@/lib/net/pinned-fetch', () => ({
  pinnedFetchBlockedByProxy: () => blocked,
  pinnedFetch: async (url: string, opts: unknown) => {
    fetchedUrls.push(url);
    expect(opts).toMatchObject({ timeoutMs: 10_000, maxBytes: 5 * 1024 * 1024, maxRedirects: 3 });
    return fetchResult();
  },
}));

import { FetchError } from '@/lib/net/pinned-fetch-core';
import { PortError } from '@/lib/cron/error-class';
import {
  DAYSMART_HOST,
  createSyncPorts,
  daysmartHttp,
  fetchFeedText,
  parseApplyResult,
  parseRunSecret,
  parseStartResult,
  runDueImports,
  syncSource,
} from './sync';

const SOURCE = '11111111-1111-4111-8111-111111111111';
const RUN = '22222222-2222-4222-8222-222222222222';
const SPACE = '33333333-3333-4333-8333-333333333333';

const config = {
  source_id: SOURCE,
  location_id: '44444444-4444-4444-8444-444444444444',
  provider: 'ical_feed',
  timezone: 'America/Toronto',
  window_past_days: 7,
  window_future_days: 180,
  default_space_id: null,
  default_kind: 'other',
  daysmart_company: null,
  place_rules: [
    { match_type: 'exact', pattern: 'Main Rink', space_id: SPACE, priority: 10 },
    { match_type: 'prefix', pattern: 'Rink', space_id: SPACE, priority: 0 },
  ],
  kind_rules: [{ match_type: 'contains', pattern: 'game', kind: 'game', priority: 1 }],
};

describe('parseStartResult', () => {
  it('converts the config to camelCase and gives each rule a stable id', () => {
    const r = parseStartResult({ status: 'started', run_id: RUN, config });
    expect(r).toEqual({
      status: 'started',
      runId: RUN,
      config: {
        provider: 'ical_feed',
        timeZone: 'America/Toronto',
        windowPastDays: 7,
        windowFutureDays: 180,
        defaultSpaceId: null,
        defaultKind: 'other',
        daysmartCompany: null,
        placeRules: [
          { id: 'p000000', matchType: 'exact', pattern: 'Main Rink', spaceId: SPACE, priority: 10 },
          { id: 'p000001', matchType: 'prefix', pattern: 'Rink', spaceId: SPACE, priority: 0 },
        ],
        kindRules: [
          { id: 'k000000', matchType: 'contains', pattern: 'game', kind: 'game', priority: 1 },
        ],
      },
    });
  });

  it('passes the not-started statuses with their retry time', () => {
    expect(parseStartResult({ status: 'locked', retry_after_seconds: 30 })).toEqual({
      status: 'locked',
      retryAfterSeconds: 30,
    });
    for (const status of ['inactive', 'not_found', 'no_secret', 'rate_limited']) {
      expect(parseStartResult({ status })).toEqual({ status });
    }
  });

  it('refuses an answer it does not understand', () => {
    expect(() => parseStartResult({ status: 'weird' })).toThrow();
    expect(() => parseStartResult(null)).toThrow();
    expect(() => parseStartResult({ status: 'started', run_id: 'nope', config })).toThrow();
  });
});

describe('parseRunSecret', () => {
  it('reads a feed link or a DaySmart key pair', () => {
    expect(parseRunSecret({ feed_url: 'https://a.example.com/x.ics' })).toEqual({
      feedUrl: 'https://a.example.com/x.ics',
    });
    expect(parseRunSecret({ api_key: 'k', api_secret: 's' })).toEqual({
      apiKey: 'k',
      apiSecret: 's',
    });
    expect(parseRunSecret({ status: 'stopped' })).toEqual({ stopped: true });
    expect(() => parseRunSecret({})).toThrow();
  });
});

describe('parseApplyResult', () => {
  const base = {
    run_id: RUN,
    events_seen: 5,
    inserted: 3,
    updated: 1,
    removed: 1,
    skipped: 2,
    clashes: 1,
  };
  it('an ok answer is the counts', () => {
    expect(parseApplyResult({ ...base, status: 'ok' }, 5)).toEqual({
      eventsSeen: 5,
      inserted: 3,
      updated: 1,
      removed: 1,
      skipped: 2,
      clashes: 1,
    });
  });
  it('a refusal for an empty read', () => {
    expect(
      parseApplyResult(
        {
          ...base,
          status: 'refused',
          refused_removals: 12,
          error: 'The schedule came back empty, so its 12 upcoming bookings were kept.',
        },
        0,
      ),
    ).toEqual({ refused: 'empty_feed', wouldRemove: 12 });
  });
  it('a refusal for a mass removal reads the upcoming count out of the sentence', () => {
    expect(
      parseApplyResult(
        {
          ...base,
          status: 'refused',
          refused_removals: 30,
          error: 'This sync would remove 30 of 40 upcoming bookings, so nothing was changed.',
        },
        10,
      ),
    ).toEqual({ refused: 'mass_removal', wouldRemove: 30, upcoming: 40 });
  });
  it('a failed answer (paused during the sync) is thrown in plain words', () => {
    expect(() =>
      parseApplyResult(
        { ...base, status: 'failed', error: 'The source was paused or archived during the sync.' },
        5,
      ),
    ).toThrow('The source was paused or archived during the sync.');
  });
});

describe('fetchFeedText', () => {
  beforeEach(() => {
    blocked = false;
    fetchedUrls.length = 0;
  });
  it('decodes the guarded fetch as UTF-8', async () => {
    fetchResult = async () => ({
      body: new TextEncoder().encode('BEGIN:VCALENDAR é'),
      bytes: 1,
      redirects: 0,
      headers: {},
    });
    expect(await fetchFeedText('https://a.example.com/x.ics')).toBe('BEGIN:VCALENDAR é');
    expect(fetchedUrls).toEqual(['https://a.example.com/x.ics']);
  });
  it('refuses to run behind a proxy, and fetches nothing', async () => {
    blocked = true;
    await expect(fetchFeedText('https://a.example.com/x.ics')).rejects.toBeInstanceOf(FetchError);
    expect(fetchedUrls).toEqual([]);
  });
});

describe('daysmartHttp', () => {
  const real = globalThis.fetch;
  const seen: { url: string; init: RequestInit }[] = [];
  beforeEach(() => {
    seen.length = 0;
    globalThis.fetch = (async (url: URL, init: RequestInit) => {
      seen.push({ url: String(url), init });
      return new Response('{"ok":true}', { status: 200, headers: { 'retry-after': '1' } });
    }) as typeof fetch;
  });
  afterEach(() => {
    globalThis.fetch = real;
  });
  const req = (url: string) => ({
    method: 'GET' as const,
    url,
    headers: { Authorization: 'Bearer x' },
    signal: new AbortController().signal,
  });

  it('talks to the one fixed host only, and never follows a redirect', async () => {
    const res = await daysmartHttp(req(`https://${DAYSMART_HOST}/v1/events?company=a`));
    expect(res.status).toBe(200);
    expect(res.headers.get('retry-after')).toBe('1');
    expect(await res.text()).toBe('{"ok":true}');
    expect(seen[0]?.init.redirect).toBe('error');
  });
  it('refuses any other host, scheme or port without a request', async () => {
    for (const url of [
      'https://evil.example.com/v1/events',
      `http://${DAYSMART_HOST}/v1/events`,
      `https://${DAYSMART_HOST}:8443/v1/events`,
      `https://${DAYSMART_HOST}.evil.example.com/`,
      'not a url',
    ]) {
      await expect(daysmartHttp(req(url))).rejects.toThrow();
    }
    expect(seen).toEqual([]);
  });
});

type RpcResult = { data: unknown; error: { code: string } | null };
function fakeClient(results: Record<string, RpcResult>) {
  const calls: { name: string; args: Record<string, unknown> }[] = [];
  const client = {
    rpc: async (name: string, args: Record<string, unknown> = {}) => {
      calls.push({ name, args });
      return results[name] ?? { data: null, error: null };
    },
  };
  return { client: client as never, calls };
}

describe('createSyncPorts', () => {
  const now = () => new Date('2027-03-01T12:00:00Z');

  it('start uses the starter client (the person), the rest use the service role', async () => {
    const person = fakeClient({
      start_import_run: { data: { status: 'started', run_id: RUN, config }, error: null },
    });
    const service = fakeClient({
      import_run_secret: { data: { feed_url: 'https://a.example.com/x.ics' }, error: null },
      apply_import_run: {
        data: {
          status: 'ok',
          events_seen: 0,
          inserted: 0,
          updated: 0,
          removed: 0,
          skipped: 0,
          clashes: 0,
        },
        error: null,
      },
    });
    const ports = createSyncPorts({ admin: service.client, starter: person.client, now });
    expect((await ports.start(SOURCE, 'manual')).status).toBe('started');
    await ports.secret(RUN);
    await ports.apply(RUN, {
      events: [],
      windowStart: new Date('2027-02-22T12:00:00Z'),
      windowEnd: new Date('2027-08-28T12:00:00Z'),
      complete: true,
      unreadableUids: ['u1'],
      skipped: 2,
      unmatchedPlaces: [{ name: 'Pool', count: 3 }],
      warnings: ['w'],
    });
    await ports.fail(RUN, 'Could not connect to the feed.');
    expect(person.calls).toEqual([
      { name: 'start_import_run', args: { p_source_id: SOURCE, p_trigger: 'manual' } },
    ]);
    expect(service.calls.map((c) => c.name)).toEqual([
      'import_run_secret',
      'apply_import_run',
      'fail_import_run',
    ]);
    expect(service.calls[1]?.args).toEqual({
      p_run_id: RUN,
      p_events: [],
      p_window_start: '2027-02-22T12:00:00.000Z',
      p_window_end: '2027-08-28T12:00:00.000Z',
      p_complete: true,
      p_unreadable_uids: ['u1'],
      p_skipped: 2,
      p_unmatched_places: [{ name: 'Pool', count: 3 }],
      p_warnings: ['w'],
    });
    expect(service.calls[2]?.args).toEqual({
      p_run_id: RUN,
      p_error: 'Could not connect to the feed.',
    });
  });

  it('a database error carries the code only', async () => {
    const person = fakeClient({ start_import_run: { data: null, error: { code: '42501' } } });
    const ports = createSyncPorts({ admin: fakeClient({}).client, starter: person.client, now });
    await expect(ports.start(SOURCE, 'manual')).rejects.toBeInstanceOf(PortError);
    await expect(ports.start(SOURCE, 'manual')).rejects.toMatchObject({ code: '42501' });
  });
});

describe('syncSource end to end over fake clients', () => {
  beforeEach(() => {
    blocked = false;
    fetchedUrls.length = 0;
    vi.spyOn(console, 'error').mockImplementation(() => undefined);
  });
  afterEach(() => vi.restoreAllMocks());

  it('a second identical sync sends the same events and the database reports no change', async () => {
    const ics = [
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'BEGIN:VEVENT',
      'UID:a@test',
      `DTSTART:${new Date(Date.now() + 86_400_000)
        .toISOString()
        .replace(/[-:]/g, '')
        .replace(/\.\d{3}/, '')}`,
      `DTEND:${new Date(Date.now() + 86_400_000 + 3_600_000)
        .toISOString()
        .replace(/[-:]/g, '')
        .replace(/\.\d{3}/, '')}`,
      'SUMMARY:Adult Game',
      'LOCATION:Main Rink',
      'END:VEVENT',
      'END:VCALENDAR',
    ].join('\r\n');
    fetchResult = async () => ({
      body: new TextEncoder().encode(ics),
      bytes: ics.length,
      redirects: 0,
      headers: {},
    });
    const mk = () =>
      fakeClient({
        start_import_run: { data: { status: 'started', run_id: RUN, config }, error: null },
        import_run_secret: {
          data: { feed_url: 'https://calendar.example.com/x.ics?t=abcdef' },
          error: null,
        },
        apply_import_run: {
          data: {
            status: 'ok',
            events_seen: 1,
            inserted: 0,
            updated: 0,
            removed: 0,
            skipped: 0,
            clashes: 0,
          },
          error: null,
        },
      });
    const a = mk();
    const b = mk();
    const o1 = await syncSource({ admin: a.client, starter: a.client }, SOURCE, 'cron');
    const o2 = await syncSource({ admin: b.client, starter: b.client }, SOURCE, 'cron');
    expect(o1.status).toBe('ok');
    expect(o2.status).toBe('ok');
    const events = (c: typeof a) =>
      c.calls.find((x) => x.name === 'apply_import_run')?.args.p_events;
    expect(events(a)).toEqual(events(b));
    expect(events(a)).toEqual([
      expect.objectContaining({ uid: 'a@test', space_id: SPACE, kind: 'game', place: 'Main Rink' }),
    ]);
  });

  it('a failed read fails the run, with the link scrubbed from everything', async () => {
    fetchResult = async () => {
      throw new FetchError('dns_failed', 'no such host calendar.example.com');
    };
    const c = fakeClient({
      start_import_run: { data: { status: 'started', run_id: RUN, config }, error: null },
      import_run_secret: {
        data: { feed_url: 'https://calendar.example.com/x.ics?t=abcdef' },
        error: null,
      },
    });
    const out = await syncSource({ admin: c.client, starter: c.client }, SOURCE, 'cron');
    expect(out.status).toBe('error');
    const fail = c.calls.find((x) => x.name === 'fail_import_run');
    expect(JSON.stringify(fail)).not.toContain('calendar.example.com');
    expect(JSON.stringify(out)).not.toContain('calendar.example.com');
  });
});

describe('runDueImports', () => {
  it('asks for at most 20 due sources and syncs each with its own start', async () => {
    const c = fakeClient({
      import_sources_due: { data: [SOURCE], error: null },
      start_import_run: { data: { status: 'inactive' }, error: null },
    });
    const r = await runDueImports(c.client, { budgetMs: 35_000 });
    expect(c.calls[0]).toEqual({ name: 'import_sources_due', args: { p_limit: 20 } });
    expect(c.calls[1]).toEqual({
      name: 'start_import_run',
      args: { p_source_id: SOURCE, p_trigger: 'cron' },
    });
    expect(r).toEqual({ due: 1, synced: 0, failed: 0, skippedBusy: 1, deferred: 0 });
  });

  it('stops starting sources once the budget is spent', async () => {
    const ids = [SOURCE, RUN, SPACE];
    const c = fakeClient({
      import_sources_due: { data: ids, error: null },
      start_import_run: { data: { status: 'locked' }, error: null },
    });
    let t = 0;
    const r = await runDueImports(c.client, { budgetMs: 100, now: () => (t += 60) });
    expect(r.deferred).toBeGreaterThan(0);
    expect(r.due).toBe(3);
  });

  it('a failure of the due list is thrown with the code only', async () => {
    const c = fakeClient({ import_sources_due: { data: null, error: { code: '57014' } } });
    await expect(runDueImports(c.client, { budgetMs: 1000 })).rejects.toMatchObject({
      code: '57014',
    });
  });
});
