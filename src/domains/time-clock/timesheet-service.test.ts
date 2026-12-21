import { beforeEach, describe, expect, it, vi } from 'vitest';

type Call = { name: string; args: Record<string, unknown> };
const calls: Call[] = [];
let reply: { data: unknown; error: unknown } = { data: null, error: null };

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return reply;
    },
  }),
}));

import {
  approveTimesheets,
  createKiosk,
  getPayrollReport,
  reopenTimesheet,
  setMyPin,
  setTimeClockSettings,
} from './timesheet-service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

beforeEach(() => {
  calls.length = 0;
  reply = { data: null, error: null };
});

describe('slice 5e services', () => {
  it('approves many with one call and returns each answer', async () => {
    reply = { data: [{ person_id: ID2, result: 'approved' }], error: null };
    const r = await approveTimesheets({
      location_id: ID,
      period_start: '2026-12-06',
      person_ids: [ID2],
    });
    expect(r).toEqual({ ok: true, data: [{ person_id: ID2, result: 'approved' }] });
    expect(calls).toEqual([
      {
        name: 'approve_timesheets',
        args: { p_location_id: ID, p_period_start: '2026-12-06', p_person_ids: [ID2] },
      },
    ]);
  });

  it('sends the trimmed reopen reason and maps a refusal to plain words', async () => {
    await reopenTimesheet({
      location_id: ID,
      person_id: ID2,
      period_start: '2026-12-06',
      reason: '  Wrong break ',
    });
    expect(calls[0]?.args).toMatchObject({ p_reason: 'Wrong break' });
    reply = { data: null, error: { code: '42501', message: 'you cannot approve your own hours' } };
    const r = await reopenTimesheet({
      location_id: ID,
      person_id: ID2,
      period_start: '2026-12-06',
      reason: 'x',
    });
    expect(r).toEqual({ ok: false, message: expect.stringMatching(/own hours/) });
  });

  it('asks for the payroll of all locations with a null location', async () => {
    reply = { data: [], error: null };
    await getPayrollReport(ID, { location_id: null, period_start: '2026-12-06' });
    expect(calls[0]).toEqual({
      name: 'payroll_report',
      args: { p_organization_id: ID, p_location_id: null, p_period_start: '2026-12-06' },
    });
  });

  it('sets settings and a PIN through their RPCs', async () => {
    await setTimeClockSettings(ID, {
      pay_period_kind: 'biweekly',
      pay_period_anchor: '2026-01-04',
      week_starts_on: 0,
      weekly_overtime_minutes: 2400,
    });
    await setMyPin(ID, '4821');
    expect(calls.map((c) => c.name)).toEqual(['set_time_clock_settings', 'set_my_time_clock_pin']);
    expect(calls[1]?.args).toEqual({ p_organization_id: ID, p_pin: '4821' });
  });

  it('returns the kiosk token once from the first row', async () => {
    reply = { data: [{ kiosk_id: ID, token: 'ab'.repeat(32) }], error: null };
    const r = await createKiosk({ location_id: ID, name: 'Front desk' });
    expect(r).toEqual({ ok: true, data: { kiosk_id: ID, token: 'ab'.repeat(32) } });
  });

  it('never logs a PIN when a PIN call fails', async () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    reply = { data: null, error: { code: 'XX000', message: 'boom' } };
    await setMyPin(ID, '4821');
    expect(JSON.stringify(spy.mock.calls)).not.toContain('4821');
    spy.mockRestore();
  });
});
