import { describe, expect, it, vi } from 'vitest';
import { GENERIC_ERROR, TOO_FAST_ERROR } from '@/lib/db-errors';
import {
  BAD_PLACE,
  NOT_IN_ORG,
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
import { sameOriginJson } from './request-checks';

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

function deps(over: Partial<SyncDeps> = {}): SyncDeps & { calls: string[] } {
  const calls: string[] = [];
  const d: SyncDeps = {
    userId: USER,
    memberships: [{ organizationId: ORG, personId: PERSON }],
    hasPermission: vi.fn(async () => true),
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
    ['summary', 'Wet floor'],
  ],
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
    expect(d.hasPermission).toHaveBeenCalledWith(ORG, LOC, 'checklists', 'edit');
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
        deps({ hasPermission: async () => false }),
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
    expect(d.hasPermission).toHaveBeenCalledWith(ORG, LOC, 'incidents', 'edit');
  });

  it('answers replayed for a report already sent', async () => {
    const d = deps({ findIncidentBySubmission: async () => ({ ok: true, data: NEW_ID }) });
    expect(await runOfflineSync({ owner: USER, items: [incident()] }, d)).toEqual([
      { client_submission_id: SUB2, status: 'replayed', id: NEW_ID },
    ]);
    expect(d.calls).toEqual([]);
  });

  it('refuses a missing location and a lost permission', async () => {
    const noPlace = { ...incident(), answers: [['summary', 'x']] as [string, string][] };
    expect(await runOfflineSync({ owner: USER, items: [noPlace] }, deps())).toEqual([
      { client_submission_id: SUB2, status: 'refused', message: BAD_PLACE },
    ]);
    expect(
      await runOfflineSync(
        { owner: USER, items: [incident()] },
        deps({ hasPermission: async () => false }),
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

describe('sameOriginJson', () => {
  const good = {
    origin: 'https://rec.example',
    host: 'rec.example',
    contentType: 'application/json; charset=utf-8',
    fetchSite: 'same-origin',
  };
  it('accepts a same-origin JSON request', () => {
    expect(sameOriginJson(good)).toEqual({ ok: true });
    expect(sameOriginJson({ ...good, fetchSite: null })).toEqual({ ok: true });
  });
  it('refuses forms, other sites and a missing origin', () => {
    expect(sameOriginJson({ ...good, contentType: 'text/plain' })).toMatchObject({ status: 415 });
    expect(
      sameOriginJson({ ...good, contentType: 'application/x-www-form-urlencoded' }),
    ).toMatchObject({ status: 415 });
    expect(sameOriginJson({ ...good, origin: 'https://evil.example' })).toMatchObject({
      status: 403,
    });
    expect(sameOriginJson({ ...good, fetchSite: 'cross-site' })).toMatchObject({ status: 403 });
    expect(sameOriginJson({ ...good, origin: null })).toMatchObject({ status: 403 });
    expect(sameOriginJson({ ...good, origin: 'null' })).toMatchObject({ status: 403 });
  });
});
