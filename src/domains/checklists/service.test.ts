import { beforeEach, describe, expect, it, vi } from 'vitest';

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
const selects: string[] = [];
let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };
let single: unknown = null;
const eqs: [string, unknown][] = [];

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResult;
    },
    from: () => ({
      select: (columns: string) => {
        selects.push(columns);
        const chain: Record<string, unknown> = {};
        const self = () => chain;
        chain.eq = (column: string, value: unknown) => {
          eqs.push([column, value]);
          return chain;
        };
        for (const m of ['is', 'in', 'gte', 'order']) chain[m] = self;
        chain.range = async () => ({ data: [], error: null, count: 0 });
        chain.maybeSingle = async () => ({ data: single, error: null });
        return chain;
      },
    }),
  }),
}));

import {
  archiveAssignment,
  getRun,
  findRunBySubmission,
  listAssignments,
  listFinishedRuns,
  listOpenRuns,
  saveAssignment,
  submitAdHocRun,
  submitRun,
} from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';
const SUB = '33333333-3333-4333-8333-333333333333';

beforeEach(() => {
  calls.length = 0;
  selects.length = 0;
  single = null;
  eqs.length = 0;
  rpcResult = { data: null, error: null };
});

describe('assignments', () => {
  it('save and archive call their RPCs', async () => {
    rpcResult = { data: ID2, error: null };
    const res = await saveAssignment({
      organization_id: ID,
      location_id: ID,
      template_id: ID2,
      days_of_week: [1, 2],
      due_time: '09:00',
      window_minutes: 60,
      space_id: null,
      job_title_id: null,
    });
    expect(res).toEqual({ ok: true, data: ID2 });
    await archiveAssignment(ID2, false);
    expect(calls[0]).toEqual({
      name: 'save_checklist_assignment',
      args: {
        p_organization_id: ID,
        p_location_id: ID,
        p_template_id: ID2,
        p_days_of_week: [1, 2],
        p_due_time: '09:00',
        p_window_minutes: 60,
        p_space_id: null,
        p_job_title_id: null,
        p_assignment_id: null,
      },
    });
    expect(calls[1]).toEqual({
      name: 'archive_checklist_assignment',
      args: { p_assignment_id: ID2, p_archived: false },
    });
  });
});

describe('submitting', () => {
  it('a scheduled run goes by id and never carries a form or location', async () => {
    rpcResult = { data: ID, error: null };
    await submitRun(ID, { a: 'pass' }, SUB);
    expect(calls[0]).toEqual({
      name: 'submit_checklist_run',
      args: { p_answers: { a: 'pass' }, p_run_id: ID, p_client_submission_id: SUB },
    });
  });

  it('a checklist on the spot goes by form and location and never carries a run', async () => {
    rpcResult = { data: ID, error: null };
    await submitAdHocRun({ template_id: ID2, location_id: ID, space_id: null }, { a: 'fail' }, SUB);
    const args = calls[0]?.args ?? {};
    expect(args).toMatchObject({ p_template_id: ID2, p_location_id: ID, p_space_id: null });
    expect(args).not.toHaveProperty('p_run_id');
  });

  it('maps the database refusals to plain words', async () => {
    const cases: [unknown, string][] = [
      [{ code: '22023', message: 'this checklist is closed' }, 'closed'],
      [{ code: '22023', message: 'this checklist is already done' }, 'already done'],
      [
        { code: '22023', message: 'some answers are not valid', details: 'num: out of range' },
        'Some answers',
      ],
      [{ code: 'PT429', message: 'slow down' }, 'too fast'],
    ];
    for (const [error, text] of cases) {
      rpcResult = { data: null, error };
      const res = await submitRun(ID, {}, SUB);
      expect(res.ok).toBe(false);
      if (!res.ok) {
        expect(res.message).toContain(text);
        // The refusal detail names a field key, never an answer; the app does not show it.
        expect(res.message).not.toContain('out of range');
      }
    }
  });
});

describe('reads', () => {
  it('never select * and keep answers out of lists', async () => {
    await listAssignments(ID, ID2);
    await listOpenRuns(ID);
    await listFinishedRuns(ID, 24, 1);
    await getRun(ID, ID2);
    expect(selects).toHaveLength(4);
    for (const columns of selects) expect(columns).not.toContain('*');
    for (const columns of selects.slice(0, 3)) expect(columns).not.toContain('answers');
    expect(selects[3]).toContain('answers');
  });

  it('returns answers as an object or null', async () => {
    single = { id: ID, status: 'completed', answers: { a: 'pass' } };
    expect((await getRun(ID, ID)).ok && (await getRun(ID, ID))).toMatchObject({
      data: { answers: { a: 'pass' } },
    });
    single = { id: ID, status: 'open', answers: null };
    expect(await getRun(ID, ID)).toMatchObject({ data: { answers: null } });
    single = { id: ID, status: 'completed', answers: [1] };
    expect(await getRun(ID, ID)).toMatchObject({ data: { answers: null } });
    single = null;
    expect(await getRun(ID, ID)).toEqual({ ok: true, data: null });
  });
});

describe('findRunBySubmission (offline replays)', () => {
  const SUB = '44444444-4444-4444-8444-444444444444';
  it("looks up this person's row by submission id", async () => {
    single = { id: ID };
    expect(await findRunBySubmission(ID, ID2, SUB)).toEqual({ ok: true, data: ID });
    expect(eqs).toEqual([
      ['organization_id', ID],
      ['completed_by_person_id', ID2],
      ['client_submission_id', SUB],
    ]);
  });
  it('answers null when nothing was sent yet', async () => {
    expect(await findRunBySubmission(ID, ID2, SUB)).toEqual({ ok: true, data: null });
  });
});
