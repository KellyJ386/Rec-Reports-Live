import { beforeEach, describe, expect, it, vi } from 'vitest';

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
const filters: [string, unknown][] = [];
let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };
let single: unknown = null;

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResult;
    },
    from: () => ({
      select: () => {
        const chain: Record<string, unknown> = {};
        for (const m of ['eq', 'is', 'gte', 'lt', 'order']) {
          chain[m] = (...a: unknown[]) => {
            filters.push([m, a]);
            return chain;
          };
        }
        chain.range = async () => ({ data: [], error: null, count: 0 });
        chain.maybeSingle = async () => ({ data: single, error: null });
        chain.then = (r: (v: unknown) => unknown) => r({ data: [], error: null });
        return chain;
      },
    }),
  }),
}));

import {
  archivePoint,
  findCountBySubmission,
  listCounts,
  listPoints,
  recordCount,
  savePoint,
} from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

beforeEach(() => {
  calls.length = 0;
  filters.length = 0;
  rpcResult = { data: null, error: null };
  single = null;
});

describe('headcounts service', () => {
  it('record_headcount passes every argument and blanks an empty note', async () => {
    rpcResult = { data: ID2, error: null };
    const res = await recordCount({
      location_id: ID,
      space_id: ID,
      count: 12,
      client_submission_id: ID2,
      note: '   ',
    });
    expect(res).toEqual({ ok: true, data: ID2 });
    expect(calls[0]).toEqual({
      name: 'record_headcount',
      args: {
        p_location_id: ID,
        p_space_id: ID,
        p_count: 12,
        p_client_submission_id: ID2,
        p_counted_at: null,
        p_point_id: null,
        p_note: null,
      },
    });
  });

  it('save and archive a counting point', async () => {
    rpcResult = { data: ID2, error: null };
    await savePoint({ location_id: ID, space_id: ID, label: ' Door ', times: ['09:00'] });
    await archivePoint(ID2, true);
    expect(calls[0]?.args).toEqual({
      p_location_id: ID,
      p_space_id: ID,
      p_label: 'Door',
      p_times: ['09:00'],
      p_point_id: null,
    });
    expect(calls[1]).toEqual({
      name: 'archive_headcount_point',
      args: { p_point_id: ID2, p_archived: true },
    });
  });

  it('maps a refusal to plain words', async () => {
    rpcResult = {
      data: null,
      error: { code: '22023', message: 'the count time is in the future' },
    };
    const res = await recordCount({
      location_id: ID,
      space_id: ID,
      count: 1,
      client_submission_id: ID2,
    });
    expect(res).toEqual({ ok: false, message: 'The count time cannot be in the future.' });
  });

  it('lists counts of one location inside the day bounds, and points by label', async () => {
    await listCounts(ID, ID2, { start: 'S', end: 'E' }, 1);
    await listPoints(ID, ID2);
    expect(filters).toContainEqual(['gte', ['counted_at', 'S']]);
    expect(filters).toContainEqual(['lt', ['counted_at', 'E']]);
    expect(filters).toContainEqual(['is', ['archived_at', null]]);
  });
});

describe('findCountBySubmission (offline replays)', () => {
  it("looks up this person's count by submission id", async () => {
    single = { id: ID2 };
    expect(await findCountBySubmission(ID, ID2, ID)).toEqual({ ok: true, data: ID2 });
    expect(filters).toEqual([
      ['eq', ['organization_id', ID]],
      ['eq', ['entered_by_person_id', ID2]],
      ['eq', ['client_submission_id', ID]],
    ]);
  });
  it('answers null when nothing arrived yet', async () => {
    expect(await findCountBySubmission(ID, ID2, ID)).toEqual({ ok: true, data: null });
  });
});
