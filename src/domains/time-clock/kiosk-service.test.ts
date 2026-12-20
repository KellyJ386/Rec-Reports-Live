import { beforeEach, describe, expect, it, vi } from 'vitest';

type Call = { name: string; args: Record<string, unknown> };
const calls: Call[] = [];
let reply: { data: unknown; error: unknown } = { data: null, error: null };

vi.mock('server-only', () => ({}));
vi.mock('@/lib/supabase/anon', () => ({
  createAnonClient: () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return reply;
    },
  }),
}));

import { getKioskRoster, kioskCheck, kioskClockIn, kioskClockOut } from './kiosk-service';

const TOKEN = 'ab'.repeat(32);
const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

beforeEach(() => {
  calls.length = 0;
  reply = { data: null, error: null };
});

describe('kiosk calls', () => {
  it('sends the token and the PIN to the kiosk functions only', async () => {
    reply = {
      data: [{ result: 'ok', punch_id: ID, clock_in_at: '2026-06-10T13:00:00Z' }],
      error: null,
    };
    const r = await kioskClockIn(TOKEN, { person_id: ID, pin: '4821', client_submission_id: ID2 });
    expect(r).toEqual({
      ok: true,
      data: { result: 'ok', locked_until: null, punch_id: ID, clock_in_at: '2026-06-10T13:00:00Z' },
    });
    expect(calls).toEqual([
      {
        name: 'kiosk_clock_in',
        args: { p_token: TOKEN, p_person_id: ID, p_pin: '4821', p_client_submission_id: ID2 },
      },
    ]);
  });

  it('returns a wrong PIN as a result, not an error', async () => {
    reply = { data: [{ result: 'wrong_pin' }], error: null };
    const r = await kioskCheck(TOKEN, { person_id: ID, pin: '4821' });
    expect(r.ok && r.data.result).toBe('wrong_pin');
  });

  it('passes the punch and the break to a clock-out', async () => {
    reply = {
      data: { result: 'ok', clock_out_at: '2026-06-10T21:00:00Z', worked_minutes: 450 },
      error: null,
    };
    const r = await kioskClockOut(TOKEN, {
      person_id: ID,
      pin: '4821',
      punch_id: ID2,
      break_minutes: 30,
      client_submission_id: ID,
    });
    expect(r.ok && r.data.worked_minutes).toBe(450);
    expect(calls[0]?.args).toMatchObject({ p_punch_id: ID2, p_break_minutes: 30 });
  });

  it('never calls the database with a malformed token', async () => {
    const r = await kioskCheck('not-a-token', { person_id: ID, pin: '4821' });
    expect(r).toMatchObject({ ok: false, notSetUp: true });
    expect(calls).toEqual([]);
  });

  it('says "not set up" for an unknown or revoked token', async () => {
    reply = { data: null, error: { code: '42501', message: 'this kiosk is not set up' } };
    expect(await getKioskRoster(TOKEN)).toMatchObject({ ok: false, notSetUp: true });
  });

  it('builds the roster from rows with the kiosk columns repeated', async () => {
    reply = {
      data: [
        {
          kiosk_name: 'Front desk',
          location_name: 'Main Rink',
          location_timezone: 'America/Chicago',
          locked_until: null,
          person_id: ID,
          display_name: 'Annie D.',
        },
        {
          kiosk_name: 'Front desk',
          location_name: 'Main Rink',
          location_timezone: 'America/Chicago',
          locked_until: null,
          person_id: ID2,
          display_name: 'Bo K.',
        },
      ],
      error: null,
    };
    const r = await getKioskRoster(TOKEN);
    expect(r.ok && r.data.people.map((p) => p.display_name)).toEqual(['Annie D.', 'Bo K.']);
    expect(r.ok && r.data.location_timezone).toBe('America/Chicago');
  });

  it('does not log the PIN or the token when a call fails', async () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    reply = { data: null, error: { code: 'XX000', message: 'boom' } };
    await kioskCheck(TOKEN, { person_id: ID, pin: '4821' });
    const logged = JSON.stringify(spy.mock.calls);
    expect(logged).not.toContain('4821');
    expect(logged).not.toContain(TOKEN);
    spy.mockRestore();
  });
});
