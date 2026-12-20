import { beforeEach, describe, expect, it, vi } from 'vitest';

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
const filters: [string, unknown][] = [];
let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };
let rows: unknown[] = [];

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResult;
    },
    from: (table: string) => ({
      select: (columns: string) => {
        filters.push(['from', [table, columns]]);
        const chain: Record<string, unknown> = {};
        for (const m of ['eq', 'is', 'order']) {
          chain[m] = (...a: unknown[]) => {
            filters.push([m, a]);
            return chain;
          };
        }
        chain.limit = async (n: number) => {
          filters.push(['limit', [n]]);
          return { data: rows, error: null };
        };
        chain.maybeSingle = async () => ({ data: rows[0] ?? null, error: null });
        return chain;
      },
    }),
  }),
}));

import {
  OPEN_PUNCH_LIMIT,
  addPunch,
  clockIn,
  clockOut,
  fixPunch,
  getMyOpenPunch,
  getTimeClockDay,
  listMyPunches,
  listOpenPunches,
} from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

beforeEach(() => {
  calls.length = 0;
  filters.length = 0;
  rpcResult = { data: ID, error: null };
  rows = [];
});

describe('time clock writes', () => {
  it('clock in and out pass the submission id through', async () => {
    expect(await clockIn({ location_id: ID, client_submission_id: ID2 })).toEqual({
      ok: true,
      data: ID,
    });
    await clockOut({ punch_id: ID, break_minutes: 30, client_submission_id: ID2 });
    expect(calls).toEqual([
      {
        name: 'clock_in',
        args: {
          p_location_id: ID,
          p_shift_id: null,
          p_client_submission_id: ID2,
          p_latitude: null,
          p_longitude: null,
          p_accuracy_m: null,
        },
      },
      {
        name: 'clock_out',
        args: {
          p_punch_id: ID,
          p_break_minutes: 30,
          p_client_submission_id: ID2,
          p_latitude: null,
          p_longitude: null,
          p_accuracy_m: null,
        },
      },
    ]);
  });

  it('fix and add send the trimmed reason', async () => {
    const times = {
      clock_in_at: '2026-06-10T13:00:00.000Z',
      clock_out_at: null,
      break_minutes: 0,
      reason: '  Forgot  ',
    };
    await fixPunch({ punch_id: ID, ...times });
    await addPunch({
      person_id: ID,
      location_id: ID2,
      ...times,
      clock_out_at: '2026-06-10T21:00:00.000Z',
    });
    expect(calls[0]).toEqual({
      name: 'admin_fix_punch',
      args: {
        p_punch_id: ID,
        p_clock_in_at: times.clock_in_at,
        p_clock_out_at: null,
        p_break_minutes: 0,
        p_reason: 'Forgot',
      },
    });
    expect(calls[1]?.name).toBe('admin_add_punch');
    expect(calls[1]?.args).toMatchObject({
      p_person_id: ID,
      p_location_id: ID2,
      p_reason: 'Forgot',
    });
  });

  it('turns a refusal into a plain sentence', async () => {
    rpcResult = { data: null, error: { code: '22023', message: 'you are already clocked in' } };
    expect(await clockIn({ location_id: ID, client_submission_id: ID2 })).toEqual({
      ok: false,
      message: 'You are already clocked in. Reload the page.',
    });
    rpcResult = {
      data: null,
      error: { code: '42501', message: 'you cannot fix your own punches' },
    };
    const res = await fixPunch({
      punch_id: ID,
      clock_in_at: '2026-06-10T13:00:00.000Z',
      clock_out_at: null,
      break_minutes: 0,
      reason: 'x',
    });
    expect(res.ok ? null : res.message).toMatch(/your own punches/);
  });
});

describe('time clock reads', () => {
  it('the day view and "My time" are RPCs', async () => {
    rpcResult = { data: [{ punch_id: ID }], error: null };
    expect(await getTimeClockDay({ location_id: ID, date: '2026-06-10' })).toEqual({
      ok: true,
      data: [{ punch_id: ID }],
    });
    await listMyPunches({ from: '2026-05-28', to: '2026-06-10' });
    expect(calls).toEqual([
      { name: 'time_clock_day', args: { p_location_id: ID, p_date: '2026-06-10' } },
      { name: 'my_punches', args: { p_from: '2026-05-28', p_to: '2026-06-10' } },
    ]);
  });

  it('your open punch comes from my_open_punch, for the organization asked', async () => {
    const row = (org: string, punch: string) => ({
      punch_id: punch,
      organization_id: org,
      location_id: ID,
      location_name: 'A1 Arena',
      location_timezone: 'America/New_York',
      clock_in_at: '2026-06-10T13:00:00.000Z',
    });
    rpcResult = { data: [row(ID, ID), row(ID2, ID2)], error: null };
    expect(await getMyOpenPunch(ID2)).toEqual({
      ok: true,
      data: {
        id: ID2,
        location_id: ID,
        location_name: 'A1 Arena',
        location_timezone: 'America/New_York',
        clock_in_at: '2026-06-10T13:00:00.000Z',
      },
    });
    expect(calls).toEqual([{ name: 'my_open_punch', args: undefined }]);
    rpcResult = { data: [row(ID, ID)], error: null };
    expect(await getMyOpenPunch(ID2)).toEqual({ ok: true, data: null });
    rpcResult = { data: null, error: { code: '42501', message: 'not signed in' } };
    expect((await getMyOpenPunch(ID2)).ok).toBe(false);
  });

  it('the open punches of a location are bounded', async () => {
    await listOpenPunches(ID2, ID);
    expect(filters).toContainEqual(['eq', ['location_id', ID]]);
    expect(filters).toContainEqual(['limit', [OPEN_PUNCH_LIMIT]]);
  });
});

describe('getPunch', () => {
  it('reads one punch by id with named columns', async () => {
    const { getPunch } = await import('./service');
    rows = [{ id: ID }];
    expect(await getPunch(ID2, ID)).toEqual({ ok: true, data: { id: ID } });
    expect(filters[0]).toEqual([
      'from',
      [
        'time_punches',
        'id, location_id, person_id, shift_id, clock_in_at, clock_out_at, break_minutes',
      ],
    ]);
    expect(filters).toContainEqual(['eq', ['id', ID]]);
  });
});
