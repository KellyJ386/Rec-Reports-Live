import { beforeEach, describe, expect, it, vi } from 'vitest';

let rpcResult: { data: unknown; error: unknown } = { data: null, error: null };
const calls: { name: string; args: unknown }[] = [];

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: unknown) => {
      calls.push({ name, args });
      return rpcResult;
    },
  }),
}));

import { emptyAttention, getAdminAttention } from './service';

const ID = '11111111-1111-4111-8111-111111111111';

beforeEach(() => {
  calls.length = 0;
  rpcResult = { data: null, error: null };
});

describe('getAdminAttention', () => {
  it('asks admin_attention for one location and keeps null as "not visible"', async () => {
    rpcResult = {
      data: [
        {
          ...emptyAttention(),
          overdue_tasks: 3,
          incidents_waiting: 0,
          accidents_waiting: null,
          over_capacity_today: 2,
          coverage_gaps_48h: 4,
          open_urgent_requests: 1,
          overdue_work_orders: null,
          no_shows_today: 2,
          open_punches_over_16h: null,
          audit_destruction_pending: 1,
          qualifications_expiring_30d: 0,
          documents_expiring_30d: null,
          overdue_invoices: 3,
          unpriced_bookings: null,
          import_sources_failing: 2,
          out_of_range_readings_today: 3,
          missed_readings_today: null,
        },
      ],
      error: null,
    };
    const res = await getAdminAttention(ID);
    expect(calls).toEqual([{ name: 'admin_attention', args: { p_location_id: ID } }]);
    expect(res.ok && res.data).toMatchObject({
      overdue_tasks: 3,
      incidents_waiting: 0,
      accidents_waiting: null,
      pending_time_off: null,
      over_capacity_today: 2,
      coverage_gaps_48h: 4,
      open_urgent_requests: 1,
      overdue_work_orders: null,
      no_shows_today: 2,
      open_punches_over_16h: null,
      audit_destruction_pending: 1,
      qualifications_expiring_30d: 0,
      documents_expiring_30d: null,
      overdue_invoices: 3,
      unpriced_bookings: null,
      import_sources_failing: 2,
      out_of_range_readings_today: 3,
      missed_readings_today: null,
    });
  });

  it('an empty answer shows nothing, a refusal is a plain failure', async () => {
    rpcResult = { data: [], error: null };
    const res = await getAdminAttention(ID);
    expect(res).toEqual({ ok: true, data: emptyAttention() });
    rpcResult = { data: null, error: { code: '42501', message: 'not allowed' } };
    expect(await getAdminAttention(ID)).toEqual({
      ok: false,
      message: 'You are not allowed to do that.',
    });
  });
});
