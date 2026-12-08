import { describe, expect, it } from 'vitest';
import {
  clockInSchema,
  clockOutSchema,
  dayQuerySchema,
  parseBreakMinutes,
  punchAddSchema,
  punchFixSchema,
  rangeQuerySchema,
} from './schemas';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';
const msg = (r: { success: boolean; error?: { issues: { message: string }[] } }) =>
  r.success ? null : (r.error?.issues[0]?.message ?? null);

describe('clock in and out', () => {
  it('needs a location and a submission id; the shift is optional', () => {
    expect(clockInSchema.safeParse({ location_id: ID, client_submission_id: ID2 }).success).toBe(
      true,
    );
    expect(
      clockInSchema.safeParse({ location_id: ID, shift_id: ID, client_submission_id: ID2 }).success,
    ).toBe(true);
    expect(clockInSchema.safeParse({ location_id: ID }).success).toBe(false);
    expect(
      clockInSchema.safeParse({ location_id: ID, client_submission_id: ID2, person_id: ID })
        .success,
    ).toBe(false);
  });

  it('takes a break of 0 to 480 whole minutes at clock-out', () => {
    for (const b of [0, 30, 480]) {
      expect(
        clockOutSchema.safeParse({ punch_id: ID2, break_minutes: b, client_submission_id: ID })
          .success,
      ).toBe(true);
    }
    for (const b of [-1, 481, 2.5, Number.NaN]) {
      expect(
        msg(
          clockOutSchema.safeParse({ punch_id: ID2, break_minutes: b, client_submission_id: ID }),
        ),
      ).toBe('A break is 0 to 480 minutes');
    }
  });

  it('names the open punch to close', () => {
    expect(clockOutSchema.safeParse({ break_minutes: 0, client_submission_id: ID }).success).toBe(
      false,
    );
  });

  it('reads the break as typed: blank is 0, digits only', () => {
    expect(parseBreakMinutes('')).toBe(0);
    expect(parseBreakMinutes(' 30 ')).toBe(30);
    expect(parseBreakMinutes('3.5')).toBeNaN();
    expect(parseBreakMinutes('-5')).toBeNaN();
    expect(parseBreakMinutes('half an hour')).toBeNaN();
  });
});

describe('fix and add a punch', () => {
  const fix = {
    punch_id: ID,
    clock_in_at: '2026-06-10T13:00:00.000Z',
    clock_out_at: '2026-06-10T21:00:00.000Z',
    break_minutes: 30,
    reason: 'Forgot to clock out',
  };

  it('accepts a closed or open punch with a reason', () => {
    expect(punchFixSchema.safeParse(fix).success).toBe(true);
    expect(punchFixSchema.safeParse({ ...fix, clock_out_at: null, break_minutes: 0 }).success).toBe(
      true,
    );
    expect(
      punchAddSchema.safeParse({ ...fix, punch_id: undefined, person_id: ID, location_id: ID2 })
        .success,
    ).toBe(false);
    const { punch_id: _drop, ...rest } = fix;
    void _drop;
    expect(punchAddSchema.safeParse({ ...rest, person_id: ID, location_id: ID2 }).success).toBe(
      true,
    );
  });

  it('a missed punch needs a clock-out', () => {
    const { punch_id: _drop, ...rest } = fix;
    void _drop;
    expect(
      msg(
        punchAddSchema.safeParse({
          ...rest,
          person_id: ID,
          location_id: ID2,
          clock_out_at: null,
          break_minutes: 0,
        }),
      ),
    ).toBe('Enter the clock-out time.');
  });

  it('needs a reason of 1 to 500 characters', () => {
    expect(msg(punchFixSchema.safeParse({ ...fix, reason: '   ' }))).toBe(
      'Say why (1 to 500 characters)',
    );
    expect(msg(punchFixSchema.safeParse({ ...fix, reason: 'x'.repeat(501) }))).toBe(
      'Say why (1 to 500 characters)',
    );
    expect(punchFixSchema.safeParse({ ...fix, reason: 'x'.repeat(500) }).success).toBe(true);
  });

  it('checks the order of the times, the 24 hours and the break', () => {
    expect(msg(punchFixSchema.safeParse({ ...fix, clock_out_at: fix.clock_in_at }))).toBe(
      'Clock-out must be after clock-in.',
    );
    expect(
      msg(punchFixSchema.safeParse({ ...fix, clock_out_at: '2026-06-11T13:01:00.000Z' })),
    ).toBe('A punch is at most 24 hours long.');
    expect(msg(punchFixSchema.safeParse({ ...fix, break_minutes: 480 }))).toBe(
      'The break must be shorter than the time worked.',
    );
    expect(msg(punchFixSchema.safeParse({ ...fix, clock_out_at: null }))).toBe(
      'A break is entered at clock-out. Leave it at 0.',
    );
  });

  it('wants instants with a zone (the server converts the local time typed)', () => {
    expect(msg(punchFixSchema.safeParse({ ...fix, clock_in_at: '2026-06-10T09:00' }))).toBe(
      'That time is not valid',
    );
    expect(msg(punchFixSchema.safeParse({ ...fix, clock_in_at: 'soon' }))).toBe(
      'That time is not valid',
    );
  });
});

describe('reads', () => {
  it('a day is a location and a real date', () => {
    expect(dayQuerySchema.safeParse({ location_id: ID, date: '2026-06-10' }).success).toBe(true);
    expect(dayQuerySchema.safeParse({ location_id: ID, date: '2026-02-30' }).success).toBe(false);
  });

  it('a range is at most 31 days, forwards', () => {
    expect(rangeQuerySchema.safeParse({ from: '2026-06-01', to: '2026-07-01' }).success).toBe(true);
    expect(msg(rangeQuerySchema.safeParse({ from: '2026-06-01', to: '2026-07-02' }))).toBe(
      'Choose at most 31 days',
    );
    expect(msg(rangeQuerySchema.safeParse({ from: '2026-06-10', to: '2026-06-09' }))).toBe(
      'Choose at most 31 days',
    );
  });
});
