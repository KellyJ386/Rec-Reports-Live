import { describe, expect, it } from 'vitest';

import {
  DAYSMART_OCCURRENCE_ANCHOR,
  addPage,
  emptyAccumulator,
  eventTimes,
  eventsUrl,
  hasNextPage,
  readDaySmart,
  type DaySmartCredentials,
} from './daysmart-core';
import {
  ImportReadError,
  type DaySmartHttpRequest as HttpRequest,
  type DaySmartHttpResponse as HttpResponse,
} from '../types';

const TZ = 'America/New_York';
const OPTS = {
  timeZone: TZ,
  windowStart: new Date('2026-12-01T00:00:00Z'),
  windowEnd: new Date('2027-03-01T00:00:00Z'),
};
const CREDS: DaySmartCredentials = {
  company: 'stamford',
  apiKey: 'key-abc123',
  apiSecret: 'SECRET-very-private-value-0001',
};

function res(status: number, body: unknown, headers: Record<string, string> = {}): HttpResponse {
  const lower = Object.fromEntries(Object.entries(headers).map(([k, v]) => [k.toLowerCase(), v]));
  return {
    status,
    headers: { get: (n) => lower[n.toLowerCase()] ?? null },
    text: async () => (typeof body === 'string' ? body : JSON.stringify(body)),
  };
}

function ev(id: string | number, attrs: Record<string, unknown>, resourceId = '10', typeId = 'g') {
  return {
    type: 'events',
    id: String(id),
    attributes: attrs,
    relationships: {
      resource: { data: { type: 'resources', id: resourceId } },
      eventType: { data: { type: 'event-types', id: typeId } },
    },
  };
}

const INCLUDED = [
  { type: 'resources', id: '10', attributes: { name: 'Rink A' } },
  { type: 'resources', id: '11', attributes: { name: 'Party Room 1' } },
  { type: 'event-types', id: 'g', attributes: { name: 'Game' } },
];

function page(data: unknown[], current: number, last: number) {
  return {
    data,
    included: INCLUDED,
    meta: { page: { 'current-page': current, 'last-page': last, 'per-page': 100 } },
  };
}

function fakeHttp(routes: (req: HttpRequest) => HttpResponse) {
  const calls: HttpRequest[] = [];
  return {
    calls,
    http: async (req: HttpRequest) => {
      calls.push(req);
      return routes(req);
    },
  };
}

const TOKEN = { access_token: 'jwt.token.value', auth: true };

describe('eventsUrl', () => {
  it('asks for the window, the includes and a stable order', () => {
    const u = new URL(eventsUrl(CREDS, OPTS, 3));
    expect(u.origin + u.pathname).toBe('https://api.dashplatform.com/v1/events');
    expect(u.searchParams.get('company')).toBe('stamford');
    expect(u.searchParams.get('filter[end__gte]')).toBe('2026-12-01T00:00:00Z');
    expect(u.searchParams.get('filter[start__lte]')).toBe('2027-03-01T00:00:00Z');
    expect(u.searchParams.has('filter[resource.facility_id]')).toBe(false);
    expect(u.searchParams.get('include')).toBe('resource,eventType');
    expect(u.searchParams.get('sort')).toBe('id');
    expect(u.searchParams.get('page[size]')).toBe('100');
    expect(u.searchParams.get('page[number]')).toBe('3');
  });
});

describe('eventTimes', () => {
  it('prefers the GMT fields, read as UTC', () => {
    const t = eventTimes(
      {
        start_gmt: '2026-12-14T23:00:00',
        end_gmt: '2026-12-15T00:00:00',
        start: '2026-12-14T18:00:00',
      },
      TZ,
    );
    expect(t?.start.toISOString()).toBe('2026-12-14T23:00:00.000Z');
    expect(t?.end.toISOString()).toBe('2026-12-15T00:00:00.000Z');
  });

  it('falls back to local times in the location zone', () => {
    const t = eventTimes({ start: '2026-12-14 18:00:00', end: '2026-12-14 19:00:00' }, TZ);
    expect(t?.start.toISOString()).toBe('2026-12-14T23:00:00.000Z');
    expect(t?.end.toISOString()).toBe('2026-12-15T00:00:00.000Z');
  });

  it('keeps a stated offset', () => {
    const t = eventTimes(
      { start: '2026-07-01T10:00:00-04:00', end: '2026-07-01T11:00:00-04:00' },
      TZ,
    );
    expect(t?.start.toISOString()).toBe('2026-07-01T14:00:00.000Z');
  });

  it('is null when a time is missing or unreadable', () => {
    expect(eventTimes({ start: '2026-12-14T18:00:00' }, TZ)).toBeNull();
    expect(eventTimes({ start: 'soon', end: 'later' }, TZ)).toBeNull();
  });
});

describe('addPage', () => {
  it('turns events into normalised events with a stable id and the resource as place', () => {
    const acc = emptyAccumulator();
    addPage(
      acc,
      page(
        [
          ev(501, {
            desc: 'Stamford Youth vs Rye',
            start_gmt: '2026-12-14T23:00:00',
            end_gmt: '2026-12-15T00:15:00',
          }),
          ev(
            502,
            { desc: '', start_gmt: '2026-12-15T23:00:00', end_gmt: '2026-12-16T01:00:00' },
            '11',
          ),
        ],
        1,
        1,
      ),
      OPTS,
    );
    expect(acc.events).toHaveLength(2);
    expect(acc.events[0]).toEqual({
      uid: 'daysmart-event-501',
      occurrenceStart: DAYSMART_OCCURRENCE_ANCHOR,
      start: '2026-12-14T23:00:00.000Z',
      end: '2026-12-15T00:15:00.000Z',
      title: 'Stamford Youth vs Rye',
      place: 'Rink A',
      allDay: false,
    });
    // No description: the event type names it; a room resource is the location.
    expect(acc.events[1]!.title).toBe('Game');
    expect(acc.events[1]!.place).toBe('Party Room 1');
  });

  it('a moved event keeps its identity (same uid and anchor)', () => {
    const a = emptyAccumulator();
    const b = emptyAccumulator();
    addPage(
      a,
      page(
        [
          ev(7, {
            desc: 'Skate',
            start_gmt: '2026-12-20T15:00:00',
            end_gmt: '2026-12-20T16:00:00',
          }),
        ],
        1,
        1,
      ),
      OPTS,
    );
    addPage(
      b,
      page(
        [
          ev(7, {
            desc: 'Skate',
            start_gmt: '2026-12-21T15:00:00',
            end_gmt: '2026-12-21T16:00:00',
          }),
        ],
        1,
        1,
      ),
      OPTS,
    );
    expect(a.events[0]!.uid).toBe(b.events[0]!.uid);
    expect(a.events[0]!.occurrenceStart).toBe(b.events[0]!.occurrenceStart);
    expect(a.events[0]!.start).not.toBe(b.events[0]!.start);
  });

  it('an unreadable event is reported, so the sync never removes its booking', () => {
    const acc = emptyAccumulator();
    addPage(acc, page([ev(9, { desc: 'Broken', start: 'nope', end: 'nope' })], 1, 1), OPTS);
    expect(acc.events).toHaveLength(0);
    expect(acc.unreadableUids).toEqual(['daysmart-event-9']);
    expect(acc.skippedCounts.invalid_time).toBe(1);
  });

  it('skips an event longer than 24 hours (too_long) and an event with no resource gets an empty place', () => {
    const acc = emptyAccumulator();
    addPage(
      acc,
      page(
        [
          ev(20, {
            desc: 'Weekend',
            start_gmt: '2026-12-14T15:00:00',
            end_gmt: '2026-12-16T15:00:00',
          }),
          {
            type: 'events',
            id: '21',
            attributes: {
              desc: 'No resource',
              start_gmt: '2026-12-14T15:00:00',
              end_gmt: '2026-12-14T16:00:00',
            },
          },
        ],
        1,
        1,
      ),
      OPTS,
    );
    expect(acc.skippedCounts).toEqual({ too_long: 1 });
    expect(acc.events.map((e) => [e.uid, e.place])).toEqual([['daysmart-event-21', '']]);
  });

  it('skips a missing id, a duplicate and a zero-length event; drops events outside the window', () => {
    const acc = emptyAccumulator();
    addPage(
      acc,
      page(
        [
          { type: 'events', attributes: { desc: 'x' } },
          ev(1, { desc: 'A', start_gmt: '2026-12-14T15:00:00', end_gmt: '2026-12-14T16:00:00' }),
          ev(1, {
            desc: 'A again',
            start_gmt: '2026-12-14T15:00:00',
            end_gmt: '2026-12-14T16:00:00',
          }),
          ev(2, { desc: 'Zero', start_gmt: '2026-12-14T15:00:00', end_gmt: '2026-12-14T15:00:00' }),
          ev(3, { desc: 'Old', start_gmt: '2026-01-01T15:00:00', end_gmt: '2026-01-01T16:00:00' }),
        ],
        1,
        1,
      ),
      OPTS,
    );
    expect(acc.events.map((e) => e.uid)).toEqual(['daysmart-event-1']);
    expect(acc.skippedCounts).toEqual({ missing_uid: 1, duplicate: 1, non_positive_duration: 1 });
  });

  it('refuses a response that is not a JSON:API document', () => {
    expect(() => addPage(emptyAccumulator(), { errors: [] }, OPTS)).toThrow(ImportReadError);
  });

  it('strips control characters from titles', () => {
    const acc = emptyAccumulator();
    addPage(
      acc,
      page(
        [
          ev(4, {
            desc: 'Line\u0000one\n  two',
            start_gmt: '2026-12-14T15:00:00',
            end_gmt: '2026-12-14T16:00:00',
          }),
        ],
        1,
        1,
      ),
      OPTS,
    );
    expect(acc.events[0]!.title).toBe('Line one two');
  });
});

describe('hasNextPage', () => {
  it('follows meta.page last-page, then links.next, then a full page', () => {
    expect(hasNextPage({ meta: { page: { 'last-page': 3 } } }, 2, 100)).toBe(true);
    expect(hasNextPage({ meta: { page: { 'last-page': 3 } } }, 3, 100)).toBe(false);
    expect(hasNextPage({ links: { next: 'x' } }, 1, 5)).toBe(true);
    expect(hasNextPage({ links: { next: null } }, 1, 100)).toBe(false);
    expect(hasNextPage({}, 1, 100)).toBe(true);
    expect(hasNextPage({}, 1, 99)).toBe(false);
  });
});

describe('readDaySmart', () => {
  it('signs in, sends the token, and reads every page', async () => {
    const f = fakeHttp((req) => {
      if (req.url.endsWith('/auth/token')) return res(200, TOKEN);
      const n = Number(new URL(req.url).searchParams.get('page[number]'));
      return res(
        200,
        page(
          [
            ev(n, {
              desc: `E${n}`,
              start_gmt: '2026-12-14T15:00:00',
              end_gmt: '2026-12-14T16:00:00',
            }),
          ],
          n,
          3,
        ),
      );
    });
    const out = await readDaySmart(CREDS, OPTS, { http: f.http });
    expect(out.complete).toBe(true);
    expect(out.events.map((e) => e.title)).toEqual(['E1', 'E2', 'E3']);
    expect(out.itemCount).toBe(3);

    const [signIn, ...reads] = f.calls as [HttpRequest, ...HttpRequest[]];
    expect(signIn.method).toBe('POST');
    expect(JSON.parse(signIn.body!)).toEqual({
      client_id: 'key-abc123',
      client_secret: 'SECRET-very-private-value-0001',
      grant_type: 'client_credentials',
    });
    expect(reads).toHaveLength(3);
    for (const r of reads) {
      expect(r.headers.Authorization).toBe('Bearer jwt.token.value');
      // The secret never travels on a read.
      expect(r.url).not.toContain('SECRET');
    }
  });

  it('a refused key is a clear, secret-free error', async () => {
    const f = fakeHttp(() =>
      res(403, { auth: false, message: 'Invalid client SECRET-very-private-value-0001' }),
    );
    const err = await readDaySmart(CREDS, OPTS, { http: f.http }).catch((e) => e);
    expect(err).toBeInstanceOf(ImportReadError);
    expect((err as ImportReadError).code).toBe('auth_failed');
    expect((err as Error).message).toMatch(/refused the API key or secret/);
    expect((err as Error).message).not.toContain('SECRET');
  });

  it('a sign-in without a token is refused', async () => {
    const f = fakeHttp(() => res(200, { auth: false }));
    await expect(readDaySmart(CREDS, OPTS, { http: f.http })).rejects.toMatchObject({
      code: 'auth_failed',
    });
  });

  it('an events refusal says to check the company code', async () => {
    const f = fakeHttp((req) => (req.url.endsWith('/auth/token') ? res(200, TOKEN) : res(401, {})));
    await expect(readDaySmart(CREDS, OPTS, { http: f.http })).rejects.toThrow(/company code/);
  });

  it('waits once on a short Retry-After, then gives up on a second 429', async () => {
    let reads = 0;
    const waits: number[] = [];
    const f = fakeHttp((req) => {
      if (req.url.endsWith('/auth/token')) return res(200, TOKEN);
      reads++;
      return reads === 1 ? res(429, {}, { 'Retry-After': '2' }) : res(200, page([], 1, 1));
    });
    const out = await readDaySmart(CREDS, OPTS, {
      http: f.http,
      sleep: async (ms) => void waits.push(ms),
    });
    expect(waits).toEqual([2000]);
    expect(out.events).toEqual([]);

    const g = fakeHttp((req) =>
      req.url.endsWith('/auth/token') ? res(200, TOKEN) : res(429, {}, { 'Retry-After': '60' }),
    );
    await expect(
      readDaySmart(CREDS, OPTS, { http: g.http, sleep: async () => {} }),
    ).rejects.toThrow(/limiting requests/);
  });

  it('a network failure and unreadable JSON are ImportReadErrors', async () => {
    const net = { http: async () => Promise.reject(new Error('ECONNRESET 10.0.0.1')) };
    await expect(readDaySmart(CREDS, OPTS, net)).rejects.toMatchObject({ code: 'network' });
    const bad = fakeHttp(() => res(200, '<html>'));
    await expect(readDaySmart(CREDS, OPTS, { http: bad.http })).rejects.toMatchObject({
      code: 'malformed',
    });
  });

  it('refuses a company code that could change the request', async () => {
    const f = fakeHttp(() => res(200, TOKEN));
    await expect(
      readDaySmart({ ...CREDS, company: 'a&page[size]=1' }, OPTS, { http: f.http }),
    ).rejects.toThrow(/company code/);
    expect(f.calls).toHaveLength(0);
  });

  it('stops past 50 pages and marks the read incomplete (nothing removed)', async () => {
    const f = fakeHttp((req) => {
      if (req.url.endsWith('/auth/token')) return res(200, TOKEN);
      const n = Number(new URL(req.url).searchParams.get('page[number]'));
      return res(
        200,
        page(
          [ev(n, { desc: 'E', start_gmt: '2026-12-14T15:00:00', end_gmt: '2026-12-14T16:00:00' })],
          n,
          999,
        ),
      );
    });
    const out = await readDaySmart(CREDS, OPTS, { http: f.http });
    expect(out.complete).toBe(false);
    expect(f.calls).toHaveLength(1 + 50);
    expect(out.warnings[0]).toMatch(/only the first 5,000/);
  });

  it('an overall time budget turns into a timeout', async () => {
    let t = 0;
    const f = fakeHttp((req) => {
      t += 50_000;
      return req.url.endsWith('/auth/token') ? res(200, TOKEN) : res(200, page([], 1, 1));
    });
    await expect(readDaySmart(CREDS, OPTS, { http: f.http, now: () => t })).rejects.toMatchObject({
      code: 'timeout',
    });
  });
});
