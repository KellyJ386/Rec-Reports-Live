import { describe, expect, it } from 'vitest';

import { FetchError } from '@/lib/net/pinned-fetch-core';

import {
  previewFeed,
  runSync,
  sweepSources,
  windowFor,
  type PreviewConfig,
  type SyncOutcome,
} from './sync-core';
import type {
  ApplyArgs,
  ApplyResult,
  DaySmartHttpRequest,
  DaySmartHttpResponse,
  RunConfig,
  RunSecret,
  StartResult,
  SyncPorts,
} from './types';

const NOW = new Date('2027-03-01T12:00:00Z');
const FEED_URL =
  'https://calendar.example.com/ical/9f8e7d6c5b4a3210/private/basic.ics?token=abcdef123456';
const SPACE_A = '11111111-1111-4111-8111-111111111111';
const SPACE_B = '22222222-2222-4222-8222-222222222222';

const config = (over: Partial<RunConfig> = {}): RunConfig => ({
  provider: 'ical_feed',
  timeZone: 'America/New_York',
  windowPastDays: 7,
  windowFutureDays: 180,
  defaultSpaceId: null,
  defaultKind: 'other',
  daysmartCompany: null,
  placeRules: [
    { id: 'p1', matchType: 'exact', pattern: 'Main Rink', spaceId: SPACE_A, priority: 0 },
  ],
  kindRules: [{ id: 'k1', matchType: 'contains', pattern: 'game', kind: 'game', priority: 0 }],
  ...over,
});

const ICS = [
  'BEGIN:VCALENDAR',
  'VERSION:2.0',
  'BEGIN:VEVENT',
  'UID:a@test',
  'DTSTART:20270305T230000Z',
  'DTEND:20270306T000000Z',
  'SUMMARY:Adult Game',
  'LOCATION:Main Rink',
  'END:VEVENT',
  'BEGIN:VEVENT',
  'UID:b@test',
  'DTSTART:20270306T230000Z',
  'DTEND:20270307T000000Z',
  'SUMMARY:Open Skate',
  'LOCATION:Pool',
  'END:VEVENT',
  'END:VCALENDAR',
].join('\r\n');

type Calls = {
  start: [string, string][];
  secret: string[];
  apply: [string, ApplyArgs][];
  fail: [string, string][];
  fetch: string[];
  logged: Error[];
};

function ports(
  over: {
    start?: StartResult;
    secret?: RunSecret | Error;
    apply?: ApplyResult | Error;
    feed?: string | Error;
    fail?: Error;
    http?: (r: DaySmartHttpRequest) => DaySmartHttpResponse | Promise<DaySmartHttpResponse>;
  } = {},
) {
  const calls: Calls = { start: [], secret: [], apply: [], fail: [], fetch: [], logged: [] };
  const p: SyncPorts = {
    async start(id, trigger) {
      calls.start.push([id, trigger]);
      return over.start ?? { status: 'started', runId: 'run-1', config: config() };
    },
    async secret(runId) {
      calls.secret.push(runId);
      const s = over.secret ?? { feedUrl: FEED_URL };
      if (s instanceof Error) throw s;
      return s;
    },
    async apply(runId, args) {
      calls.apply.push([runId, args]);
      const a = over.apply ?? {
        eventsSeen: 1,
        inserted: 1,
        updated: 0,
        removed: 0,
        skipped: 1,
        clashes: 0,
      };
      if (a instanceof Error) throw a;
      return a;
    },
    async fail(runId, message) {
      calls.fail.push([runId, message]);
      if (over.fail) throw over.fail;
    },
    async fetchFeed(url) {
      calls.fetch.push(url);
      const f = over.feed ?? ICS;
      if (f instanceof Error) throw f;
      return f;
    },
    daysmartHttp: async (r) => {
      if (!over.http) throw new Error('no http scripted');
      return over.http(r);
    },
    now: () => NOW,
    logError: (e) => void calls.logged.push(e as Error),
  };
  return { p, calls };
}

const expectNoSecret = (value: unknown) => {
  const text = JSON.stringify(value);
  for (const leak of ['calendar.example', '9f8e7d6c', 'abcdef123456', 'SECRET-key']) {
    expect(text).not.toContain(leak);
  }
};

describe('runSync — the happy path', () => {
  it('starts, reads the secret, fetches, maps and applies once, in that order', async () => {
    const { p, calls } = ports();
    const out = await runSync('src-1', 'cron', p);
    expect(calls.start).toEqual([['src-1', 'cron']]);
    expect(calls.secret).toEqual(['run-1']);
    expect(calls.fetch).toEqual([FEED_URL]);
    expect(calls.apply).toHaveLength(1);
    expect(calls.fail).toEqual([]);

    const [runId, args] = calls.apply[0]!;
    expect(runId).toBe('run-1');
    expect(args.events).toEqual([
      {
        uid: 'a@test',
        occurrence_start: '2027-03-05T23:00:00.000Z',
        start_at: '2027-03-05T23:00:00.000Z',
        end_at: '2027-03-06T00:00:00.000Z',
        title: 'Adult Game',
        place: 'Main Rink',
        space_id: SPACE_A,
        kind: 'game',
      },
    ]);
    expect(args.complete).toBe(true);
    expect(args.unreadableUids).toEqual([]);
    expect(args.skipped).toBe(1); // the Pool event: no place rule
    expect(args.unmatchedPlaces).toEqual([{ name: 'Pool', count: 1 }]);
    expect(args.warnings.some((w) => /place with no rule/.test(w))).toBe(true);
    expect(args.windowStart.toISOString()).toBe('2027-02-22T12:00:00.000Z');
    expect(args.windowEnd.toISOString()).toBe('2027-08-28T12:00:00.000Z');
    expect(out).toMatchObject({ status: 'ok', runId: 'run-1', complete: true });
    expect(out.status === 'ok' && out.message).toBe(
      'Synced 1 event: 1 added, 0 updated, 0 removed, 1 skipped.',
    );
  });

  it('the window is now - past days to now + future days', () => {
    const w = windowFor(NOW, { windowPastDays: 0, windowFutureDays: 1 });
    expect(w.windowStart).toEqual(NOW);
    expect(w.windowEnd.toISOString()).toBe('2027-03-02T12:00:00.000Z');
  });

  it('passes an incomplete read through so the database removes nothing', async () => {
    const many = [
      'BEGIN:VCALENDAR',
      ...Array.from({ length: 3 }, (_, i) =>
        [
          'BEGIN:VEVENT',
          `UID:e${i}`,
          `DTSTART:2027030${i + 3}T230000Z`,
          `DTEND:2027030${i + 3}T233000Z`,
          'SUMMARY:x',
          'LOCATION:Main Rink',
          'END:VEVENT',
        ].join('\r\n'),
      ),
      'BEGIN:VEVENT',
      'UID:broken',
      'SUMMARY:no start',
      'END:VEVENT',
      'END:VCALENDAR',
    ].join('\r\n');
    const { p, calls } = ports({ feed: many });
    await runSync('s', 'manual', p);
    const args = calls.apply[0]![1];
    expect(args.unreadableUids).toEqual(['broken']);
    expect(args.warnings.join(' ')).toMatch(/could not be read/);
  });
});

describe('runSync — not started', () => {
  it.each(['locked', 'inactive', 'not_found', 'rate_limited'] as const)(
    '%s: nothing else is called',
    async (status) => {
      const { p, calls } = ports({ start: { status, retryAfterSeconds: 90 } });
      const out = await runSync('s', 'manual', p);
      expect(out.status).toBe(status);
      expect(out.message).toMatch(/\S/);
      expect(calls.secret).toEqual([]);
      expect(calls.fetch).toEqual([]);
      expect(calls.apply).toEqual([]);
      expect(calls.fail).toEqual([]);
      if (status === 'rate_limited') expect(out.message).toMatch(/90 seconds/);
    },
  );
});

describe('runSync — refusals are not failures', () => {
  it('an empty feed refusal is returned as refused, with no fail call', async () => {
    const { p, calls } = ports({ apply: { refused: 'empty_feed' } });
    const out = await runSync('s', 'cron', p);
    expect(out).toMatchObject({ status: 'refused', reason: 'empty_feed', runId: 'run-1' });
    expect(calls.fail).toEqual([]);
  });
  it('a mass-removal refusal carries the counts and the wording', async () => {
    const { p, calls } = ports({
      apply: { refused: 'mass_removal', wouldRemove: 30, upcoming: 40 },
    });
    const out = await runSync('s', 'cron', p);
    expect(out).toMatchObject({
      status: 'refused',
      reason: 'mass_removal',
      wouldRemove: 30,
      upcoming: 40,
      message:
        'This sync would remove 30 of 40 upcoming bookings. Check the feed, or confirm to remove them.',
    });
    expect(calls.fail).toEqual([]);
  });
});

describe('runSync — failures call fail once, with a plain message and no secret', () => {
  it('a blocked address', async () => {
    const { p, calls } = ports({ feed: new FetchError('blocked_address', `no ${FEED_URL}`) });
    const out = await runSync('s', 'cron', p);
    expect(out.status).toBe('error');
    expect(calls.fail).toHaveLength(1);
    expect(calls.fail[0]![0]).toBe('run-1');
    expectNoSecret([out, calls.fail]);
    expect(calls.apply).toEqual([]);
    expect(calls.logged).toEqual([]); // a known, plain failure
  });

  it('an http status', async () => {
    const { p, calls } = ports({ feed: new FetchError('http_status', 'x', 503) });
    const out = await runSync('s', 'cron', p);
    expect(out).toMatchObject({
      status: 'error',
      message: 'The feed server answered with status 503.',
    });
    expect(calls.fail[0]![1]).toBe('The feed server answered with status 503.');
  });

  it('text that is not a calendar', async () => {
    const { p, calls } = ports({ feed: '<html>Sign in</html>' });
    const out = await runSync('s', 'cron', p);
    expect(out).toMatchObject({
      status: 'error',
      message: 'That link did not return an iCalendar (.ics) feed.',
    });
    expect(calls.apply).toEqual([]);
  });

  it('an unknown error is logged scrubbed, and shown as a fixed sentence', async () => {
    const { p, calls } = ports({ feed: new Error(`getaddrinfo ENOTFOUND ${FEED_URL}`) });
    const out = await runSync('s', 'cron', p);
    expect(out.status === 'error' && out.message).toMatch(/unexpectedly/);
    expect(calls.logged).toHaveLength(1);
    expectNoSecret([out, calls.fail, calls.logged.map((e) => e.message)]);
  });

  it('a database failure on apply fails the run and does not leak', async () => {
    const { p, calls } = ports({ apply: new Error(`connection to db failed for ${FEED_URL}`) });
    const out = await runSync('s', 'cron', p);
    expect(out.status).toBe('error');
    expect(calls.fail).toHaveLength(1);
    expectNoSecret([out, calls.fail, calls.logged.map((e) => e.message)]);
  });

  it('a run the database already stopped ends without reading or failing it again', async () => {
    const { p, calls } = ports({ secret: { stopped: true } });
    const out = await runSync('s', 'cron', p);
    expect(out.status).toBe('inactive');
    expect(calls.fetch).toEqual([]);
    expect(calls.apply).toEqual([]);
    expect(calls.fail).toEqual([]);
  });

  it('a saved link that is no longer allowed (http) fails without fetching', async () => {
    const { p, calls } = ports({
      secret: { feedUrl: 'http://calendar.example.com/ical/9f8e7d6c5b4a3210/x.ics' },
    });
    const out = await runSync('s', 'cron', p);
    expect(out.status).toBe('error');
    expect(calls.fetch).toEqual([]);
    expectNoSecret(out);
  });

  it('a source with no secret row fails plainly', async () => {
    const { p } = ports({ secret: { apiKey: 'k', apiSecret: 's' } });
    const out = await runSync('s', 'cron', p);
    expect(out).toMatchObject({
      status: 'error',
      message: expect.stringMatching(/No feed link or key/),
    });
  });

  it('a failing secret read fails the run', async () => {
    const { p, calls } = ports({ secret: new Error('rpc failed') });
    const out = await runSync('s', 'cron', p);
    expect(out.status).toBe('error');
    expect(calls.fail).toHaveLength(1);
    expect(calls.fetch).toEqual([]);
  });

  it('a failing fail() does not throw out of the sync', async () => {
    const { p, calls } = ports({
      feed: new FetchError('timeout', 'x'),
      fail: new Error('db down'),
    });
    const out = await runSync('s', 'cron', p);
    expect(out.status).toBe('error');
    expect(calls.logged).toHaveLength(1);
  });

  it('every event on an unmatched place fails with a clear message instead of an "empty feed"', async () => {
    const { p, calls } = ports({
      start: { status: 'started', runId: 'r', config: config({ placeRules: [] }) },
    });
    const out = await runSync('s', 'cron', p);
    expect(out.status === 'error' && out.message).toMatch(
      /None of the 2 events matched a place rule/,
    );
    expect(calls.apply).toEqual([]);
  });

  it('a feed with no events at all is applied (the database decides if that is a refusal)', async () => {
    const { p, calls } = ports({ feed: 'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n' });
    await runSync('s', 'cron', p);
    expect(calls.apply[0]![1].events).toEqual([]);
    expect(calls.apply[0]![1].complete).toBe(true);
  });
});

describe('runSync — DaySmart', () => {
  const dsConfig = config({
    provider: 'daysmart',
    daysmartCompany: 'stamford',
    defaultSpaceId: SPACE_B,
    placeRules: [],
  });
  const res = (status: number, body: unknown): DaySmartHttpResponse => ({
    status,
    headers: { get: () => null },
    text: async () => JSON.stringify(body),
  });

  it('signs in with the key pair, reads events and applies them', async () => {
    const seen: DaySmartHttpRequest[] = [];
    const { p, calls } = ports({
      start: { status: 'started', runId: 'r', config: dsConfig },
      secret: { apiKey: 'key-1', apiSecret: 'SECRET-key-0001' },
      http: (r) => {
        seen.push(r);
        if (r.url.endsWith('/auth/token')) return res(200, { access_token: 'jwt' });
        return res(200, {
          data: [
            {
              type: 'events',
              id: '5',
              attributes: {
                desc: 'Game night',
                start_gmt: '2027-03-05T23:00:00',
                end_gmt: '2027-03-06T00:00:00',
              },
            },
          ],
          meta: { page: { 'last-page': 1 } },
        });
      },
    });
    const out = await runSync('s', 'cron', p);
    expect(out.status).toBe('ok');
    expect(seen[0]!.url).toBe('https://api.dashplatform.com/v1/auth/token');
    expect(new URL(seen[1]!.url).searchParams.get('company')).toBe('stamford');
    expect(calls.apply[0]![1].events[0]).toMatchObject({
      uid: 'daysmart-event-5',
      space_id: SPACE_B,
      kind: 'game',
    });
    expect(calls.fetch).toEqual([]);
  });

  it('a refused key fails the run with the auth wording and no secret', async () => {
    const { p, calls } = ports({
      start: { status: 'started', runId: 'r', config: dsConfig },
      secret: { apiKey: 'key-1', apiSecret: 'SECRET-key-0001' },
      http: () => res(403, { message: 'Invalid client SECRET-key-0001' }),
    });
    const out = await runSync('s', 'cron', p);
    expect(out.status === 'error' && out.message).toMatch(/refused the API key or secret/);
    expectNoSecret([out, calls.fail]);
  });
});

describe('runSync — files', () => {
  const fileConfig = config({ provider: 'file' });
  const start: StartResult = { status: 'started', runId: 'r', config: fileConfig };

  it('reads an .ics file without asking for a secret', async () => {
    const { p, calls } = ports({ start });
    const out = await runSync('s', 'file', p, { file: { format: 'ics', text: ICS } });
    expect(out.status).toBe('ok');
    expect(calls.secret).toEqual([]);
    expect(calls.fetch).toEqual([]);
    expect(calls.apply[0]![1].events.map((e) => e.uid)).toEqual(['a@test']);
  });

  it('reads a .csv file in the location zone', async () => {
    const csv =
      'id,title,start,end,location\nc1,Camp game,2027-03-05 18:00,2027-03-05 19:00,Main Rink\n';
    const { p, calls } = ports({ start });
    await runSync('s', 'file', p, { file: { format: 'csv', text: csv } });
    expect(calls.apply[0]![1].events[0]).toMatchObject({
      uid: 'c1',
      start_at: '2027-03-05T23:00:00.000Z',
      space_id: SPACE_A,
      kind: 'game',
    });
  });

  it('fails plainly with no file, a bad CSV, or a file over 5 MB', async () => {
    for (const file of [
      undefined,
      { format: 'csv' as const, text: 'a,b\n1,2' },
      { format: 'ics' as const, text: 'x'.repeat(5 * 1024 * 1024 + 1) },
    ]) {
      const { p, calls } = ports({ start });
      const out = await runSync('s', 'file', p, file ? { file } : {});
      expect(out.status).toBe('error');
      expect(calls.fail).toHaveLength(1);
      expect(calls.apply).toEqual([]);
    }
  });
});

describe('sweepSources', () => {
  const okOutcome: SyncOutcome = {
    status: 'ok',
    runId: 'r',
    counts: { eventsSeen: 0, inserted: 0, updated: 0, removed: 0, skipped: 0, clashes: 0 },
    complete: true,
    warnings: [],
    message: '',
  };

  it('syncs each source, counts outcomes, and one throwing source does not stop the rest', async () => {
    const outcomes: Record<string, SyncOutcome | Error> = {
      a: okOutcome,
      b: { status: 'error', runId: 'r', message: 'x' },
      c: { status: 'locked', message: 'x' },
      d: new Error('boom'),
      e: { status: 'refused', runId: 'r', reason: 'empty_feed', message: 'x' },
      f: okOutcome,
    };
    const logged: unknown[] = [];
    const r = await sweepSources(
      Object.keys(outcomes),
      async (id) => {
        const o = outcomes[id]!;
        if (o instanceof Error) throw o;
        return o;
      },
      { budgetMs: 1000, logError: (e) => void logged.push(e) },
    );
    expect(r).toEqual({ due: 6, synced: 2, failed: 3, skippedBusy: 1, deferred: 0 });
    expect(logged).toHaveLength(1);
  });

  it('starts no new source once the time budget is spent, and says how many were deferred', async () => {
    let t = 0;
    const ran: string[] = [];
    const r = await sweepSources(
      ['a', 'b', 'c', 'd'],
      async (id) => {
        ran.push(id);
        t += 400;
        return okOutcome;
      },
      { budgetMs: 1000, now: () => t },
    );
    expect(ran).toEqual(['a', 'b', 'c']);
    expect(r).toMatchObject({ due: 4, synced: 3, deferred: 1 });
  });

  it('an empty list is fine', async () => {
    expect(await sweepSources([], async () => okOutcome, { budgetMs: 1 })).toEqual({
      due: 0,
      synced: 0,
      failed: 0,
      skippedBusy: 0,
      deferred: 0,
    });
  });
});

describe('previewFeed ("Test connection")', () => {
  const pc: PreviewConfig = {
    timeZone: 'America/New_York',
    windowPastDays: 7,
    windowFutureDays: 180,
    defaultSpaceId: null,
    defaultKind: 'other',
    placeRules: config().placeRules,
    kindRules: config().kindRules,
  };

  it('fetches and reads a typed link, shows the events, places and counts, and saves nothing', async () => {
    const { p, calls } = ports();
    const r = await previewFeed(' webcal://calendar.example.com/ical/x/basic.ics ', pc, p);
    expect(calls.fetch).toEqual(['https://calendar.example.com/ical/x/basic.ics']);
    expect(calls.start).toEqual([]);
    expect(calls.apply).toEqual([]);
    expect(calls.fail).toEqual([]);
    expect(calls.secret).toEqual([]);
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    expect(r.total).toBe(2);
    expect(r.unmatched).toBe(1);
    expect(r.events.map((e) => [e.uid, e.spaceId, e.kind])).toEqual([
      ['a@test', SPACE_A, 'game'],
      ['b@test', null, 'other'],
    ]);
    expect(r.places).toEqual([
      { name: 'Main Rink', count: 1 },
      { name: 'Pool', count: 1 },
    ]);
    expect(r.unmatchedPlaces).toEqual([{ name: 'Pool', count: 1 }]);
    expect(r.complete).toBe(true);
  });

  it('shows at most the first 20 events but counts them all', async () => {
    const ics = [
      'BEGIN:VCALENDAR',
      ...Array.from({ length: 25 }, (_, i) =>
        [
          'BEGIN:VEVENT',
          `UID:e${i}`,
          `DTSTART:202703${String(i + 3).padStart(2, '0')}T230000Z`,
          `DTEND:202703${String(i + 3).padStart(2, '0')}T233000Z`,
          'SUMMARY:x',
          'LOCATION:Main Rink',
          'END:VEVENT',
        ].join('\r\n'),
      ),
      'END:VCALENDAR',
    ].join('\r\n');
    const { p } = ports({ feed: ics });
    const r = await previewFeed('https://calendar.example.com/a.ics', pc, p);
    expect(r.ok && r.total).toBe(25);
    expect(r.ok && r.events).toHaveLength(20);
  });

  it('a bad link, a failed fetch and a non-calendar are plain messages with no link in them', async () => {
    const bad = await previewFeed('http://calendar.example.com/a.ics', pc, ports().p);
    expect(bad.ok).toBe(false);
    for (const feed of [
      new FetchError('blocked_address', FEED_URL),
      new Error(FEED_URL),
      '<html>',
    ]) {
      const { p, calls } = ports({ feed });
      const r = await previewFeed(FEED_URL, pc, p);
      expect(r.ok).toBe(false);
      expectNoSecret([r, calls.logged.map((e) => e.message)]);
    }
  });
});
