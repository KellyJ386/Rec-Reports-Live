import { describe, expect, it, vi } from 'vitest';
import { GENERIC_ERROR, TOO_FAST_ERROR } from '@/lib/db-errors';
import {
  BAD_PLACE,
  NOT_IN_ORG,
  NO_HEADCOUNT_ACCESS,
  NO_LOG_ACCESS,
  NO_PROBLEM_ACCESS,
  NO_READING_ACCESS,
  NO_LOST_ITEM_ACCESS,
  savedNoLaterThanNow,
  phoneClockOffsetMs,
  countedAtNoLaterThanNow,
  NOT_YOURS,
  NO_CHECKLIST_ACCESS,
  NO_INCIDENT_ACCESS,
  RUN_GONE,
  formFrom,
  resultFromFailure,
  runOfflineSync,
  syncRequestSchema,
  type SyncDeps,
  type SyncRequest,
} from './core';
import {
  MAX_BODY_BYTES,
  byteLength,
  declaredTooLarge,
  expectedOrigin,
  readBodyLimited,
  sameOriginJson,
} from './request-checks';

const USER = '11111111-1111-4111-8111-111111111111';
const ORG = '22222222-2222-4222-8222-222222222222';
const OTHER_ORG = '33333333-3333-4333-8333-333333333333';
const PERSON = '44444444-4444-4444-8444-444444444444';
const RUN = '55555555-5555-4555-8555-555555555555';
const LOC = '66666666-6666-4666-8666-666666666666';
const VERSION = '77777777-7777-4777-8777-777777777777';
const SUB = '88888888-8888-4888-8888-888888888888';
const SUB2 = '99999999-9999-4999-8999-999999999999';
const NEW_ID = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const TYPE = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const SUB3 = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const SUB4 = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const SUB5 = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
const PLACE_ID = 'ffffffff-ffff-4fff-8fff-ffffffffffff';

function deps(over: Partial<SyncDeps> = {}): SyncDeps & { calls: string[] } {
  const calls: string[] = [];
  const d: SyncDeps = {
    userId: USER,
    memberships: [{ organizationId: ORG, personId: PERSON }],
    checkPermission: vi.fn(async () => 'yes' as const),
    findRunBySubmission: vi.fn(async () => ({ ok: true as const, data: null })),
    getRun: vi.fn(async () => ({
      ok: true as const,
      data: { location_id: LOC, template_version_id: VERSION },
    })),
    checkRunAnswers: vi.fn(async (_o, _v, form: FormData) => ({
      ok: true as const,
      answers: { temp: Number(form.get('a_temp')) },
    })),
    submitRun: vi.fn(async (runId: string, _a, csid: string) => {
      calls.push(`submit_checklist_run ${runId} ${csid}`);
      return { ok: true as const, data: runId };
    }),
    findIncidentBySubmission: vi.fn(async () => ({ ok: true as const, data: null })),
    submitIncident: vi.fn(async (_o, loc: string, form: FormData) => {
      calls.push(`submit_incident ${loc} ${String(form.get('client_submission_id'))}`);
      return { ok: true as const, data: NEW_ID };
    }),
    findPlaceSubmission: vi.fn(async () => ({ ok: true as const, data: null })),
    submitPlace: vi.fn(async (kind, _o, loc: string, form: FormData, countedAt) => {
      calls.push(
        `${kind} ${loc} ${String(form.get('client_submission_id'))}${countedAt ? ` ${countedAt}` : ''}`,
      );
      return { ok: true as const, data: PLACE_ID };
    }),
    ...over,
  };
  return Object.assign(d, { calls });
}

const checklist = (csid = SUB): SyncRequest['items'][number] => ({
  kind: 'checklist',
  client_submission_id: csid,
  org_id: ORG,
  run_id: RUN,
  answers: [['a_temp', '4']],
});

const incident = (csid = SUB2): SyncRequest['items'][number] => ({
  kind: 'incident',
  client_submission_id: csid,
  org_id: ORG,
  answers: [
    ['location_id', LOC],
    ['incident_type_id', TYPE],
    ['summary', 'Wet floor'],
  ],
});

const logEntry = (csid = SUB3): SyncRequest['items'][number] => ({
  kind: 'log_entry',
  client_submission_id: csid,
  org_id: ORG,
  answers: [
    ['location_id', LOC],
    ['category_id', TYPE],
    ['body', 'Zamboni door sticks'],
    ['is_handoff', 'yes'],
  ],
});

// An hour ago, whole seconds: inside the 12-hour window whatever the clock says when the suite runs.
const COUNTED_AT = new Date(Math.floor((Date.now() - 60 * 60 * 1000) / 1000) * 1000).toISOString();

const headcount = (csid = SUB4, countedAt = COUNTED_AT): SyncRequest['items'][number] => ({
  kind: 'headcount',
  client_submission_id: csid,
  org_id: ORG,
  counted_at: countedAt,
  answers: [
    ['location_id', LOC],
    ['where', `space:${TYPE}`],
    ['count', '42'],
  ],
});

const problem = (csid = SUB5): SyncRequest['items'][number] => ({
  kind: 'problem_report',
  client_submission_id: csid,
  org_id: ORG,
  answers: [
    ['location_id', LOC],
    ['summary', 'Light out in the lobby'],
    ['urgency', 'normal'],
  ],
});

const SUB6 = '12121212-1212-4212-8212-121212121212';
const SUB7 = '34343434-3434-4434-8434-343434343434';
const reading = (csid = SUB6, savedAt = COUNTED_AT): SyncRequest['items'][number] => ({
  kind: 'reading',
  client_submission_id: csid,
  org_id: ORG,
  saved_at: savedAt,
  answers: [
    ['location_id', LOC],
    ['reading_type_id', TYPE],
    ['value', '7.4'],
  ],
});
const lostItem = (csid = SUB7, savedAt = COUNTED_AT): SyncRequest['items'][number] => ({
  kind: 'lost_item',
  client_submission_id: csid,
  org_id: ORG,
  saved_at: savedAt,
  answers: [
    ['location_id', LOC],
    ['category', 'keys'],
    ['description', 'Two keys on a red ring'],
  ],
});

describe('readings and found items', () => {
  it('sends each with the time it was saved on the phone, under its own module', async () => {
    const d = deps();
    expect(await runOfflineSync({ owner: USER, items: [reading(), lostItem()] }, d)).toEqual([
      { client_submission_id: SUB6, status: 'ok', id: PLACE_ID },
      { client_submission_id: SUB7, status: 'ok', id: PLACE_ID },
    ]);
    expect(d.calls).toEqual([
      `reading ${LOC} ${SUB6} ${COUNTED_AT}`,
      `lost_item ${LOC} ${SUB7} ${COUNTED_AT}`,
    ]);
    expect(d.checkPermission).toHaveBeenCalledWith(ORG, LOC, 'readings', 'edit');
    expect(d.checkPermission).toHaveBeenCalledWith(ORG, LOC, 'lost_found', 'edit');
  });

  it('refuses a lost permission in plain words, and an item without its time', async () => {
    const d = deps({ checkPermission: async () => 'no' as const });
    expect(
      (await runOfflineSync({ owner: USER, items: [reading(), lostItem()] }, d)).map((r) => [
        r.status,
        r.message,
      ]),
    ).toEqual([
      ['refused', NO_READING_ACCESS],
      ['refused', NO_LOST_ITEM_ACCESS],
    ]);
    const { saved_at: _omit, ...noTime } = reading() as unknown as Record<string, unknown>;
    expect(syncRequestSchema.safeParse({ owner: USER, items: [noTime] }).success).toBe(false);
    expect(
      syncRequestSchema.safeParse({ owner: USER, items: [reading(SUB6, 'noon')] }).success,
    ).toBe(false);
  });

  it('cancels a wrong phone clock: what counts is how long ago it was saved', async () => {
    const now = Date.now();
    const iso = (ms: number) => new Date(ms).toISOString();
    const MIN = 60_000;
    // Saved 90 minutes ago on phones whose clocks are right, 2 hours ahead and 3 hours behind.
    for (const error of [0, 120 * MIN, -180 * MIN]) {
      const d = deps();
      const saved = iso(now - 90 * MIN + error);
      await runOfflineSync(
        {
          owner: USER,
          sent_at: iso(now + error),
          items: [reading(SUB6, saved), headcount(SUB3, saved)],
        },
        d,
      );
      const times = d.calls.map((c) => Date.parse(c.split(' ').at(-1) ?? ''));
      expect(times).toHaveLength(2);
      for (const t of times) expect(Math.abs(t - (now - 90 * MIN))).toBeLessThan(5000);
    }
    expect(phoneClockOffsetMs(undefined)).toBe(0);
    expect(phoneClockOffsetMs(iso(now - 59_000), now)).toBe(0);
  });

  it('never gives a time later than now, and never makes an old one newer', () => {
    const now = Date.parse('2026-12-20T12:00:00Z');
    expect(savedNoLaterThanNow('2026-12-20T12:05:00Z', now)).toBe('2026-12-20T12:00:00.000Z');
    expect(savedNoLaterThanNow('2026-12-18T12:00:00Z', now)).toBe('2026-12-18T12:00:00.000Z');
  });
});

describe('syncRequestSchema', () => {
  it('accepts checklist and incident items', () => {
    expect(
      syncRequestSchema.safeParse({ owner: USER, items: [checklist(), incident()] }).success,
    ).toBe(true);
  });

  it('refuses an accident, unknown keys, bad ids, empty or oversized batches', () => {
    const bad = [
      { owner: USER, items: [{ ...incident(), kind: 'accident' }] },
      { owner: USER, items: [{ ...checklist(), extra: 1 }] },
      { owner: USER, items: [{ ...checklist(), client_submission_id: 'nope' }] },
      { owner: USER, items: [{ ...checklist(), run_id: undefined }] },
      { owner: 'me', items: [checklist()] },
      { owner: USER, items: [] },
      { owner: USER, items: Array.from({ length: 21 }, () => checklist()) },
      { owner: USER, items: [{ ...checklist(), answers: [['a', 1]] }] },
      { owner: USER, items: [{ ...checklist(), answers: [['a', 'x'.repeat(4001)]] }] },
      { owner: USER, items: [{ ...checklist(), answers: [['', 'x']] }] },
    ];
    for (const body of bad) expect(syncRequestSchema.safeParse(body).success).toBe(false);
  });
});

describe('formFrom', () => {
  it('rebuilds the form with the item submission id, never one from the answers', () => {
    const form = formFrom(
      [
        ['a_temp', '4'],
        ['client_submission_id', SUB2],
      ],
      SUB,
    );
    expect(form.get('a_temp')).toBe('4');
    expect(form.getAll('client_submission_id')).toEqual([SUB]);
  });
});

describe('resultFromFailure', () => {
  it('retries limits and unknown failures, refuses the rest', () => {
    expect(resultFromFailure(SUB, TOO_FAST_ERROR).status).toBe('retry');
    expect(resultFromFailure(SUB, GENERIC_ERROR).status).toBe('retry');
    expect(resultFromFailure(SUB, 'This checklist is closed.')).toEqual({
      client_submission_id: SUB,
      status: 'refused',
      message: 'This checklist is closed.',
    });
  });
});

describe('runOfflineSync: checklists', () => {
  it('replays with the same submission id and answers read on the server', async () => {
    const d = deps();
    const results = await runOfflineSync({ owner: USER, items: [checklist()] }, d);
    expect(results).toEqual([{ client_submission_id: SUB, status: 'ok', id: RUN }]);
    expect(d.calls).toEqual([`submit_checklist_run ${RUN} ${SUB}`]);
    expect(d.submitRun).toHaveBeenCalledWith(RUN, { temp: 4 }, SUB);
    expect(d.checkPermission).toHaveBeenCalledWith(ORG, LOC, 'checklists', 'edit');
  });

  it('answers replayed, without calling the RPC, when the run was already sent', async () => {
    const d = deps({ findRunBySubmission: async () => ({ ok: true, data: RUN }) });
    const results = await runOfflineSync({ owner: USER, items: [checklist()] }, d);
    expect(results).toEqual([{ client_submission_id: SUB, status: 'replayed', id: RUN }]);
    expect(d.calls).toEqual([]);
  });

  it('refuses a run that is gone, a lost permission and bad answers', async () => {
    expect(
      await runOfflineSync(
        { owner: USER, items: [checklist()] },
        deps({ getRun: async () => ({ ok: true, data: null }) }),
      ),
    ).toEqual([{ client_submission_id: SUB, status: 'refused', message: RUN_GONE }]);
    expect(
      await runOfflineSync(
        { owner: USER, items: [checklist()] },
        deps({ checkPermission: async () => 'no' as const }),
      ),
    ).toEqual([{ client_submission_id: SUB, status: 'refused', message: NO_CHECKLIST_ACCESS }]);
    const d = deps({
      checkRunAnswers: async () => ({ ok: false, message: 'Answer every required question' }),
    });
    expect(await runOfflineSync({ owner: USER, items: [checklist()] }, d)).toEqual([
      { client_submission_id: SUB, status: 'refused', message: 'Answer every required question' },
    ]);
    expect(d.calls).toEqual([]);
  });

  it('passes on the database refusal of a closed run (the server decides late or missed)', async () => {
    const d = deps({
      submitRun: async () => ({ ok: false, message: 'This checklist is closed.' }),
    });
    expect(await runOfflineSync({ owner: USER, items: [checklist()] }, d)).toEqual([
      { client_submission_id: SUB, status: 'refused', message: 'This checklist is closed.' },
    ]);
  });

  it('keeps an item to retry on a write limit or an unexpected error', async () => {
    const limited = deps({ submitRun: async () => ({ ok: false, message: TOO_FAST_ERROR }) });
    expect((await runOfflineSync({ owner: USER, items: [checklist()] }, limited))[0]?.status).toBe(
      'retry',
    );
    const broken = deps({
      getRun: async () => {
        throw new Error('boom');
      },
    });
    expect(await runOfflineSync({ owner: USER, items: [checklist()] }, broken)).toEqual([
      { client_submission_id: SUB, status: 'retry', message: GENERIC_ERROR },
    ]);
  });
});

describe('runOfflineSync: incidents', () => {
  it('sends the incident with its submission id at the location in the form', async () => {
    const d = deps();
    expect(await runOfflineSync({ owner: USER, items: [incident()] }, d)).toEqual([
      { client_submission_id: SUB2, status: 'ok', id: NEW_ID },
    ]);
    expect(d.calls).toEqual([`submit_incident ${LOC} ${SUB2}`]);
    expect(d.checkPermission).toHaveBeenCalledWith(ORG, LOC, 'incidents', 'edit');
  });

  it('answers replayed for a report already sent', async () => {
    const d = deps({ findIncidentBySubmission: async () => ({ ok: true, data: NEW_ID }) });
    expect(await runOfflineSync({ owner: USER, items: [incident()] }, d)).toEqual([
      { client_submission_id: SUB2, status: 'replayed', id: NEW_ID },
    ]);
    expect(d.calls).toEqual([]);
  });

  it('refuses a missing location and a lost permission', async () => {
    const noPlace = {
      ...incident(),
      answers: [
        ['incident_type_id', TYPE],
        ['summary', 'x'],
      ] as [string, string][],
    };
    expect(await runOfflineSync({ owner: USER, items: [noPlace] }, deps())).toEqual([
      { client_submission_id: SUB2, status: 'refused', message: BAD_PLACE },
    ]);
    expect(
      await runOfflineSync(
        { owner: USER, items: [incident()] },
        deps({ checkPermission: async () => 'no' as const }),
      ),
    ).toEqual([{ client_submission_id: SUB2, status: 'refused', message: NO_INCIDENT_ACCESS }]);
  });
});

describe('runOfflineSync: who and where', () => {
  it("refuses everything saved by someone else's account", async () => {
    const d = deps({ userId: PERSON });
    expect(await runOfflineSync({ owner: USER, items: [checklist(), incident()] }, d)).toEqual([
      { client_submission_id: SUB, status: 'refused', message: NOT_YOURS },
      { client_submission_id: SUB2, status: 'refused', message: NOT_YOURS },
    ]);
    expect(d.calls).toEqual([]);
  });

  it('refuses an organization the caller is not in, or has no person in', async () => {
    expect(
      await runOfflineSync({ owner: USER, items: [{ ...checklist(), org_id: OTHER_ORG }] }, deps()),
    ).toEqual([{ client_submission_id: SUB, status: 'refused', message: NOT_IN_ORG }]);
    expect(
      await runOfflineSync(
        { owner: USER, items: [checklist()] },
        deps({ memberships: [{ organizationId: ORG, personId: null }] }),
      ),
    ).toEqual([{ client_submission_id: SUB, status: 'refused', message: NOT_IN_ORG }]);
  });

  it('sends a repeated submission id once and goes on after a refusal', async () => {
    const d = deps({ getRun: async () => ({ ok: true, data: null }) });
    const results = await runOfflineSync(
      { owner: USER, items: [checklist(), checklist(), incident()] },
      d,
    );
    expect(results.map((r) => [r.client_submission_id, r.status])).toEqual([
      [SUB, 'refused'],
      [SUB2, 'ok'],
    ]);
  });
});

describe('runOfflineSync: a failed permission lookup', () => {
  it('answers retry, not refused, for a checklist and an incident', async () => {
    const d = deps({ checkPermission: async () => 'error' as const });
    expect(await runOfflineSync({ owner: USER, items: [checklist(), incident()] }, d)).toEqual([
      { client_submission_id: SUB, status: 'retry', message: GENERIC_ERROR },
      { client_submission_id: SUB2, status: 'retry', message: GENERIC_ERROR },
    ]);
    expect(d.calls).toEqual([]);
  });
});

describe('expectedOrigin', () => {
  it('uses SITE_URL in production and never the request', () => {
    expect(
      expectedOrigin({
        production: true,
        siteUrl: 'https://rec.example/',
        requestOrigin: 'https://evil.example',
      }),
    ).toBe('https://rec.example');
    expect(
      expectedOrigin({
        production: true,
        siteUrl: undefined,
        requestOrigin: 'https://rec.example',
      }),
    ).toBeNull();
    expect(
      expectedOrigin({
        production: true,
        siteUrl: 'not a url',
        requestOrigin: 'https://x.example',
      }),
    ).toBeNull();
  });
  it('falls back to the request origin only in development', () => {
    expect(
      expectedOrigin({
        production: false,
        siteUrl: undefined,
        requestOrigin: 'http://localhost:3000',
      }),
    ).toBe('http://localhost:3000');
    expect(
      expectedOrigin({
        production: false,
        siteUrl: 'http://localhost:4000',
        requestOrigin: 'http://localhost:3000',
      }),
    ).toBe('http://localhost:4000');
  });
});

describe('sameOriginJson', () => {
  const SITE = 'https://rec.example';
  const good = {
    origin: 'https://rec.example',
    contentType: 'application/json; charset=utf-8',
    fetchSite: 'same-origin',
  };
  it('accepts a same-origin JSON request', () => {
    expect(sameOriginJson(good, SITE)).toEqual({ ok: true });
    expect(sameOriginJson({ ...good, fetchSite: null }, SITE)).toEqual({ ok: true });
  });
  it('refuses forms, other sites, a missing origin and a missing SITE_URL', () => {
    expect(sameOriginJson({ ...good, contentType: 'text/plain' }, SITE)).toMatchObject({
      status: 415,
    });
    expect(
      sameOriginJson({ ...good, contentType: 'application/x-www-form-urlencoded' }, SITE),
    ).toMatchObject({ status: 415 });
    expect(sameOriginJson({ ...good, origin: 'https://evil.example' }, SITE)).toMatchObject({
      status: 403,
    });
    expect(sameOriginJson({ ...good, fetchSite: 'cross-site' }, SITE)).toMatchObject({
      status: 403,
    });
    expect(sameOriginJson({ ...good, origin: null }, SITE)).toMatchObject({ status: 403 });
    expect(sameOriginJson({ ...good, origin: 'null' }, SITE)).toMatchObject({ status: 403 });
    expect(sameOriginJson(good, null)).toMatchObject({ status: 403 });
  });
  it('compares the whole origin: scheme and port count, a forwarded host does not', () => {
    expect(sameOriginJson({ ...good, origin: 'http://rec.example' }, SITE)).toMatchObject({
      status: 403,
    });
    expect(sameOriginJson({ ...good, origin: 'https://rec.example:8443' }, SITE)).toMatchObject({
      status: 403,
    });
    expect(
      sameOriginJson({ ...good, origin: 'https://evil.example' }, 'https://rec.example'),
    ).toMatchObject({ status: 403 });
  });
});

describe('body size', () => {
  const stream = (bytes: Uint8Array, chunk = 64 * 1024) =>
    new ReadableStream<Uint8Array>({
      start(c) {
        for (let i = 0; i < bytes.length; i += chunk) c.enqueue(bytes.slice(i, i + chunk));
        c.close();
      },
    });

  it('refuses a declared Content-Length over 512 kB or one that is not a number', () => {
    expect(declaredTooLarge(String(MAX_BODY_BYTES))).toBe(false);
    expect(declaredTooLarge(String(MAX_BODY_BYTES + 1))).toBe(true);
    expect(declaredTooLarge('abc')).toBe(true);
    expect(declaredTooLarge(null)).toBe(false);
  });

  it('counts bytes, not characters', () => {
    const wide = '€'.repeat(200 * 1024); // 200k characters, 600 kB in UTF-8
    expect(wide.length).toBeLessThan(MAX_BODY_BYTES);
    expect(byteLength(wide)).toBeGreaterThan(MAX_BODY_BYTES);
  });

  it('stops reading a body as soon as it passes the limit', async () => {
    const wide = new TextEncoder().encode('€'.repeat(200 * 1024));
    expect(await readBodyLimited(stream(wide))).toEqual({ ok: false });
    const fine = new TextEncoder().encode(JSON.stringify({ owner: USER, items: [] }));
    expect(await readBodyLimited(stream(fine))).toEqual({
      ok: true,
      text: JSON.stringify({ owner: USER, items: [] }),
    });
    expect(await readBodyLimited(null)).toEqual({ ok: true, text: '' });
  });
});

describe('Phase 14: syncRequestSchema', () => {
  it('accepts log entry, headcount and problem report items', () => {
    expect(
      syncRequestSchema.safeParse({ owner: USER, items: [logEntry(), headcount(), problem()] })
        .success,
    ).toBe(true);
  });

  it('refuses a headcount without a valid time, unknown keys, a run id and bad ids', () => {
    const noTime: Record<string, unknown> = { ...headcount() };
    delete noTime.counted_at;
    const bad = [
      { owner: USER, items: [noTime] },
      { owner: USER, items: [headcount(SUB4, 'yesterday')] },
      { owner: USER, items: [{ ...logEntry(), counted_at: '2026-12-20T10:00:00.000Z' }] },
      { owner: USER, items: [{ ...logEntry(), run_id: RUN }] },
      { owner: USER, items: [{ ...problem(), extra: true }] },
      { owner: USER, items: [{ ...problem(), org_id: 'org' }] },
      { owner: USER, items: [{ ...logEntry(), kind: 'log_correction' }] },
      { owner: USER, items: [{ ...problem(), answers: [['summary', 'x'.repeat(4001)]] }] },
    ];
    for (const body of bad) expect(syncRequestSchema.safeParse(body).success).toBe(false);
  });
});

describe('Phase 14: runOfflineSync', () => {
  it('sends each kind at the location in its form, with its own submission id', async () => {
    const d = deps();
    const results = await runOfflineSync(
      { owner: USER, items: [logEntry(), headcount(), problem()] },
      d,
    );
    expect(results).toEqual([
      { client_submission_id: SUB3, status: 'ok', id: PLACE_ID },
      { client_submission_id: SUB4, status: 'ok', id: PLACE_ID },
      { client_submission_id: SUB5, status: 'ok', id: PLACE_ID },
    ]);
    expect(d.calls).toEqual([
      `log_entry ${LOC} ${SUB3}`,
      `headcount ${LOC} ${SUB4} ${COUNTED_AT}`,
      `problem_report ${LOC} ${SUB5}`,
    ]);
    expect(d.checkPermission).toHaveBeenCalledWith(ORG, LOC, 'daily_log', 'edit');
    expect(d.checkPermission).toHaveBeenCalledWith(ORG, LOC, 'headcounts', 'edit');
    expect(d.checkPermission).toHaveBeenCalledWith(ORG, LOC, 'maintenance', 'edit');
    expect(d.findPlaceSubmission).toHaveBeenCalledWith('log_entry', ORG, PERSON, SUB3);
  });

  it('answers replayed, without sending again, for what already arrived', async () => {
    const d = deps({ findPlaceSubmission: async () => ({ ok: true, data: PLACE_ID }) });
    expect(
      await runOfflineSync({ owner: USER, items: [logEntry(), headcount(), problem()] }, d),
    ).toEqual([
      { client_submission_id: SUB3, status: 'replayed', id: PLACE_ID },
      { client_submission_id: SUB4, status: 'replayed', id: PLACE_ID },
      { client_submission_id: SUB5, status: 'replayed', id: PLACE_ID },
    ]);
    expect(d.calls).toEqual([]);
    expect(d.checkPermission).not.toHaveBeenCalled();
  });

  it('refuses a lost permission with a plain sentence per kind', async () => {
    const d = deps({ checkPermission: async () => 'no' as const });
    expect(
      await runOfflineSync({ owner: USER, items: [logEntry(), headcount(), problem()] }, d),
    ).toEqual([
      { client_submission_id: SUB3, status: 'refused', message: NO_LOG_ACCESS },
      { client_submission_id: SUB4, status: 'refused', message: NO_HEADCOUNT_ACCESS },
      { client_submission_id: SUB5, status: 'refused', message: NO_PROBLEM_ACCESS },
    ]);
    expect(d.calls).toEqual([]);
  });

  it('refuses an item without a valid location', async () => {
    const noPlace = { ...problem(), answers: [['summary', 'x']] as [string, string][] };
    const badPlace = {
      ...logEntry(),
      answers: [['location_id', 'not-an-id']] as [string, string][],
    };
    expect(await runOfflineSync({ owner: USER, items: [noPlace, badPlace] }, deps())).toEqual([
      { client_submission_id: SUB5, status: 'refused', message: BAD_PLACE },
      { client_submission_id: SUB3, status: 'refused', message: BAD_PLACE },
    ]);
  });

  it("passes on the form reader's or the database's refusal, and its words only", async () => {
    const d = deps({
      submitPlace: async () => ({ ok: false, message: 'An entry needs 1 to 2000 characters' }),
    });
    expect(await runOfflineSync({ owner: USER, items: [logEntry()] }, d)).toEqual([
      {
        client_submission_id: SUB3,
        status: 'refused',
        message: 'An entry needs 1 to 2000 characters',
      },
    ]);
  });

  it('keeps an item to retry on a failed lookup, a write limit or an unexpected error', async () => {
    const lookup = deps({ checkPermission: async () => 'error' as const });
    expect((await runOfflineSync({ owner: USER, items: [headcount()] }, lookup))[0]).toEqual({
      client_submission_id: SUB4,
      status: 'retry',
      message: GENERIC_ERROR,
    });
    const find = deps({
      findPlaceSubmission: async () => ({ ok: false, message: GENERIC_ERROR }),
    });
    expect((await runOfflineSync({ owner: USER, items: [problem()] }, find))[0]?.status).toBe(
      'retry',
    );
    const limited = deps({ submitPlace: async () => ({ ok: false, message: TOO_FAST_ERROR }) });
    expect((await runOfflineSync({ owner: USER, items: [logEntry()] }, limited))[0]?.status).toBe(
      'retry',
    );
    const broken = deps({
      submitPlace: async () => {
        throw new Error('boom');
      },
    });
    expect(await runOfflineSync({ owner: USER, items: [problem()] }, broken)).toEqual([
      { client_submission_id: SUB5, status: 'retry', message: GENERIC_ERROR },
    ]);
  });

  it("refuses the new kinds saved by someone else's account, or in another organization", async () => {
    const d = deps({ userId: PERSON });
    expect(
      (await runOfflineSync({ owner: USER, items: [logEntry(), headcount(), problem()] }, d)).map(
        (r) => r.message,
      ),
    ).toEqual([NOT_YOURS, NOT_YOURS, NOT_YOURS]);
    expect(d.calls).toEqual([]);
    expect(
      await runOfflineSync({ owner: USER, items: [{ ...problem(), org_id: OTHER_ORG }] }, deps()),
    ).toEqual([{ client_submission_id: SUB5, status: 'refused', message: NOT_IN_ORG }]);
  });

  it('never takes a headcount time later than now', async () => {
    const d = deps();
    const ahead = new Date(Date.now() + 10 * 60 * 1000).toISOString();
    await runOfflineSync({ owner: USER, items: [headcount(SUB4, ahead)] }, d);
    const sent = (d.submitPlace as ReturnType<typeof vi.fn>).mock.calls[0]?.[4] as string;
    expect(Date.parse(sent)).toBeLessThanOrEqual(Date.now());
    expect(
      countedAtNoLaterThanNow('2026-12-20T10:00:00Z', Date.parse('2026-12-20T12:00:00Z')),
    ).toBe('2026-12-20T10:00:00.000Z');
    expect(
      countedAtNoLaterThanNow('2026-12-20T13:00:00Z', Date.parse('2026-12-20T12:00:00Z')),
    ).toBe('2026-12-20T12:00:00.000Z');
    expect(
      countedAtNoLaterThanNow('2026-12-20T12:30:00+01:00', Date.parse('2026-12-20T12:00:00Z')),
    ).toBe('2026-12-20T11:30:00.000Z');
    // Exactly 12 hours back is kept; anything older is dated on arrival.
    expect(
      countedAtNoLaterThanNow('2026-12-20T00:00:00Z', Date.parse('2026-12-20T12:00:00Z')),
    ).toBe('2026-12-20T00:00:00.000Z');
    expect(
      countedAtNoLaterThanNow('2026-12-19T23:59:59Z', Date.parse('2026-12-20T12:00:00Z')),
    ).toBe('2026-12-20T12:00:00.000Z');
    expect(
      countedAtNoLaterThanNow('2026-12-14T12:00:00Z', Date.parse('2026-12-20T12:00:00Z')),
    ).toBe('2026-12-20T12:00:00.000Z');
  });

  it('leaves a non-incident item sent as an incident (an older worker) to retry', async () => {
    const d = deps();
    const asIncident = { ...problem(), kind: 'incident' as const };
    expect(await runOfflineSync({ owner: USER, items: [asIncident] }, d)).toEqual([
      { client_submission_id: SUB5, status: 'retry', message: GENERIC_ERROR },
    ]);
    expect(d.calls).toEqual([]);
  });
});
