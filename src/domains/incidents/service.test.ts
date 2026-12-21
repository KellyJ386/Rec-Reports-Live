import { beforeEach, describe, expect, it, vi } from 'vitest';

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
const selects: { table: string; columns: string }[] = [];
let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };
let single: unknown = null;
const eqs: [string, unknown][] = [];
let aal = 'aal2';

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    auth: {
      mfa: {
        getAuthenticatorAssuranceLevel: async () => ({ data: { currentLevel: aal }, error: null }),
      },
    },
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResult;
    },
    from: (table: string) => ({
      select: (columns: string) => {
        selects.push({ table, columns });
        const chain: Record<string, unknown> = {};
        const self = () => chain;
        chain.eq = (column: string, value: unknown) => {
          eqs.push([column, value]);
          return chain;
        };
        for (const m of ['is', 'in', 'gte', 'order', 'limit']) chain[m] = self;
        chain.range = async () => ({ data: [], error: null, count: 0 });
        chain.maybeSingle = async () => ({ data: single, error: null });
        chain.then = (r: (v: unknown) => unknown) => r({ data: [], error: null });
        return chain;
      },
    }),
  }),
}));

import {
  addReportNote,
  findIncidentBySubmission,
  getSensitiveDetails,
  TWO_STEP_FOR_ACCIDENTS_MESSAGE,
  listAccidentSummaries,
  listReports,
  submitAccident,
  submitIncident,
  transitionReport,
} from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

beforeEach(() => {
  calls.length = 0;
  selects.length = 0;
  single = null;
  eqs.length = 0;
  rpcResult = { data: null, error: null };
});

describe('submit', () => {
  it('submit_incident passes every argument and trims the summary', async () => {
    rpcResult = { data: ID2, error: null };
    const res = await submitIncident({
      location_id: ID,
      occurred_at: '2026-12-01T10:00:00.000Z',
      incident_type_id: ID,
      severity_id: ID2,
      summary: '  Fell  ',
      client_submission_id: ID2,
      parties: [{ role: 'witness', name: 'Pat' }],
    });
    expect(res).toEqual({ ok: true, data: ID2 });
    expect(calls[0]?.name).toBe('submit_incident');
    expect(calls[0]?.args).toMatchObject({
      p_summary: 'Fell',
      p_space_id: null,
      p_form_version_id: null,
    });
  });

  it('submit_accident sends the details object', async () => {
    rpcResult = { data: ID2, error: null };
    await submitAccident({
      location_id: ID,
      occurred_at: '2026-12-01T10:00:00.000Z',
      summary: 'Fell',
      client_submission_id: ID2,
      details: {
        injured_name: 'Sam',
        is_minor: false,
        body_parts: ['head'],
        injury_types: ['cut'],
        treatment_level: 'none',
        description: 'Cut',
      },
    });
    expect(calls[0]?.name).toBe('submit_accident');
    expect(calls[0]?.args.p_details).toMatchObject({ injured_name: 'Sam' });
  });

  it('turns a refusal into plain words that hold none of the report', async () => {
    rpcResult = {
      data: null,
      error: { code: '22023', message: 'some injury details are not valid', details: 'body_parts' },
    };
    const res = await submitAccident({
      location_id: ID,
      occurred_at: '2026-12-01T10:00:00.000Z',
      summary: 'SECRET-SUMMARY',
      client_submission_id: ID2,
      details: {
        injured_name: 'SECRET-NAME',
        is_minor: false,
        body_parts: ['head'],
        injury_types: ['cut'],
        treatment_level: 'none',
        description: 'SECRET-DESC',
      },
    });
    expect(res).toEqual({ ok: false, message: 'Check the injury details and try again.' });
  });

  it('never logs when a submission fails with an unknown error', async () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
    rpcResult = { data: null, error: { code: 'XX000', message: 'injured_name SECRET-NAME' } };
    await submitAccident({
      location_id: ID,
      occurred_at: '2026-12-01T10:00:00.000Z',
      summary: 'x',
      client_submission_id: ID2,
      details: {
        injured_name: 'SECRET-NAME',
        is_minor: false,
        body_parts: ['head'],
        injury_types: ['cut'],
        treatment_level: 'none',
        description: 'd',
      },
    });
    expect(JSON.stringify(spy.mock.calls)).not.toContain('SECRET');
    spy.mockRestore();
  });
});

describe('status and notes', () => {
  it('transition sends the status and a blank note as null', async () => {
    await transitionReport(ID, 'in_review', '  ');
    expect(calls[0]).toEqual({
      name: 'transition_incident',
      args: { p_incident_id: ID, p_status: 'in_review', p_note: null },
    });
  });
  it('says "already has that status" when the report already has it', async () => {
    rpcResult = {
      data: null,
      error: { code: '22023', message: 'the report already has that status' },
    };
    const res = await transitionReport(ID, 'in_review', null);
    expect(res.ok ? '' : res.message).toMatch(/already has that status/);
  });
  it('adds a note', async () => {
    rpcResult = { data: ID2, error: null };
    expect((await addReportNote(ID, 'Called the family')).ok).toBe(true);
    expect(calls[0]?.name).toBe('add_incident_note');
  });
});

describe('reads', () => {
  it('lists reports without the summary or answers', async () => {
    await listReports(ID, { kind: 'incident' }, 1);
    const cols = selects[0]?.columns ?? '';
    expect(cols).not.toMatch(/summary|answers/);
  });
  it('summaries come from accident_summaries only', async () => {
    rpcResult = { data: [], error: null };
    await listAccidentSummaries(ID, 50);
    expect(calls[0]).toEqual({
      name: 'accident_summaries',
      args: { p_location_id: ID, p_limit: 50 },
    });
  });
  it('reads injury details only through the audited RPC, one report at a time', async () => {
    rpcResult = { data: [{ id: ID }], error: null };
    const res = await getSensitiveDetails(ID2);
    expect(res).toEqual({ ok: true, data: { id: ID } });
    expect(calls[0]).toEqual({ name: 'get_accident_details', args: { p_incident_id: ID2 } });
    expect(selects).toHaveLength(0);
  });
  it('a refused read of injury details is a plain refusal', async () => {
    aal = 'aal2';
    rpcResult = { data: null, error: { code: '42501', message: 'not allowed' } };
    const res = await getSensitiveDetails(ID2);
    expect(res.ok).toBe(false);
    if (!res.ok) expect(res.message).not.toBe(TWO_STEP_FOR_ACCIDENTS_MESSAGE);
  });
  it('a refused read without two-step sign-in says to turn it on', async () => {
    aal = 'aal1';
    rpcResult = { data: null, error: { code: '42501', message: 'not allowed' } };
    const res = await getSensitiveDetails(ID2);
    expect(res).toEqual({ ok: false, message: TWO_STEP_FOR_ACCIDENTS_MESSAGE });
    aal = 'aal2';
  });
});

describe('findIncidentBySubmission (offline replays)', () => {
  const SUB = '44444444-4444-4444-8444-444444444444';
  it("looks up this person's row by submission id", async () => {
    single = { id: ID };
    expect(await findIncidentBySubmission(ID, ID2, SUB)).toEqual({ ok: true, data: ID });
    expect(eqs).toEqual([
      ['organization_id', ID],
      ['kind', 'incident'],
      ['reported_by_person_id', ID2],
      ['client_submission_id', SUB],
    ]);
  });
  it('answers null when nothing was sent yet', async () => {
    expect(await findIncidentBySubmission(ID, ID2, SUB)).toEqual({ ok: true, data: null });
  });
});
