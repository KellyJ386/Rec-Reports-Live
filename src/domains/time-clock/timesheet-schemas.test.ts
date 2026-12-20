import { describe, expect, it } from 'vitest';
import {
  approveManySchema,
  createKioskSchema,
  kioskClockOutSchema,
  kioskTokenSchema,
  locationSettingsSchema,
  pinProblem,
  reopenSchema,
  setPinSchema,
  timeClockSettingsSchema,
} from './timesheet-schemas';
import { clockInSchema } from './schemas';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';
const msg = (r: { success: boolean; error?: { issues: { message: string }[] } }) =>
  r.success ? null : (r.error?.issues[0]?.message ?? null);

describe('PIN shape (mirrors the database)', () => {
  it('takes 4 to 8 digits', () => {
    expect(pinProblem('4821')).toBeNull();
    expect(pinProblem('48215937')).toBeNull();
    expect(pinProblem('482')).toBe('A PIN is 4 to 8 digits');
    expect(pinProblem('482159371')).toBe('A PIN is 4 to 8 digits');
    expect(pinProblem('48a1')).toBe('A PIN is 4 to 8 digits');
  });
  it('refuses one digit repeated and straight runs, up or down', () => {
    for (const weak of ['1111', '0000', '1234', '9876', '56789', '4321', '23456789']) {
      expect(pinProblem(weak)).toBe('Choose a harder PIN');
    }
    expect(pinProblem('1235')).toBeNull();
    expect(pinProblem('1357')).toBeNull();
    expect(pinProblem('1212')).toBeNull();
  });
  it('needs the same PIN twice and never repeats it back', () => {
    expect(setPinSchema.safeParse({ pin: '4821', again: '4821' }).success).toBe(true);
    const r = setPinSchema.safeParse({ pin: '4821', again: '4822' });
    expect(msg(r)).toMatch(/different/);
    expect(msg(r)).not.toContain('4821');
  });
});

describe('settings', () => {
  it('needs an anchor for weekly and biweekly periods only', () => {
    const base = { week_starts_on: 0, weekly_overtime_minutes: 2400 };
    expect(
      timeClockSettingsSchema.safeParse({
        ...base,
        pay_period_kind: 'biweekly',
        pay_period_anchor: '2026-01-04',
      }).success,
    ).toBe(true);
    expect(
      msg(
        timeClockSettingsSchema.safeParse({
          ...base,
          pay_period_kind: 'weekly',
          pay_period_anchor: null,
        }),
      ),
    ).toBe('Choose the first day of a pay period');
    expect(
      timeClockSettingsSchema.safeParse({
        ...base,
        pay_period_kind: 'monthly',
        pay_period_anchor: null,
      }).success,
    ).toBe(true);
  });
  it('limits overtime to 1 to 168 hours, or none', () => {
    const ok = { pay_period_kind: 'monthly', pay_period_anchor: null, week_starts_on: 1 };
    expect(
      timeClockSettingsSchema.safeParse({ ...ok, weekly_overtime_minutes: null }).success,
    ).toBe(true);
    expect(
      timeClockSettingsSchema.safeParse({ ...ok, weekly_overtime_minutes: 10080 }).success,
    ).toBe(true);
    expect(timeClockSettingsSchema.safeParse({ ...ok, weekly_overtime_minutes: 59 }).success).toBe(
      false,
    );
    expect(
      timeClockSettingsSchema.safeParse({ ...ok, weekly_overtime_minutes: 10081 }).success,
    ).toBe(false);
    expect(
      timeClockSettingsSchema.safeParse({ ...ok, week_starts_on: 7, weekly_overtime_minutes: null })
        .success,
    ).toBe(false);
  });
  it('needs a map point unless the check is off, and a radius of 25 to 5000', () => {
    const base = { location_id: ID, radius_m: 150, phone_clock_in: true };
    expect(
      locationSettingsSchema.safeParse({
        ...base,
        geo_mode: 'off',
        latitude: null,
        longitude: null,
      }).success,
    ).toBe(true);
    expect(
      msg(
        locationSettingsSchema.safeParse({
          ...base,
          geo_mode: 'require',
          latitude: null,
          longitude: null,
        }),
      ),
    ).toBe("Set the location's map point first");
    expect(
      locationSettingsSchema.safeParse({
        ...base,
        geo_mode: 'record',
        latitude: 44.9,
        longitude: -93.2,
      }).success,
    ).toBe(true);
    expect(
      locationSettingsSchema.safeParse({ ...base, geo_mode: 'record', latitude: 91, longitude: 0 })
        .success,
    ).toBe(false);
    for (const radius_m of [24, 5001, 150.5]) {
      expect(
        locationSettingsSchema.safeParse({
          ...base,
          radius_m,
          geo_mode: 'off',
          latitude: null,
          longitude: null,
        }).success,
      ).toBe(false);
    }
  });
});

describe('timesheet actions', () => {
  it('approves 1 to 500 people at once', () => {
    const base = { location_id: ID, period_start: '2026-12-06' };
    expect(approveManySchema.safeParse({ ...base, person_ids: [ID2] }).success).toBe(true);
    expect(approveManySchema.safeParse({ ...base, person_ids: [] }).success).toBe(false);
    expect(approveManySchema.safeParse({ ...base, person_ids: Array(501).fill(ID2) }).success).toBe(
      false,
    );
  });
  it('needs a reason to reopen and does not repeat it', () => {
    const base = { location_id: ID, person_id: ID2, period_start: '2026-12-06' };
    expect(reopenSchema.safeParse({ ...base, reason: 'Wrong break' }).success).toBe(true);
    const bad = reopenSchema.safeParse({ ...base, reason: '   ' });
    expect(msg(bad)).toBe('Say why (1 to 500 characters)');
    expect(reopenSchema.safeParse({ ...base, reason: 'x'.repeat(501) }).success).toBe(false);
  });
});

describe('kiosk input', () => {
  it('names a kiosk 1 to 100 characters, trimmed', () => {
    const r = createKioskSchema.safeParse({ location_id: ID, name: '  Front desk ' });
    expect(r.success && r.data.name).toBe('Front desk');
    expect(createKioskSchema.safeParse({ location_id: ID, name: '  ' }).success).toBe(false);
    expect(createKioskSchema.safeParse({ location_id: ID, name: 'x'.repeat(101) }).success).toBe(
      false,
    );
  });
  it('accepts only a 64-character hex device token', () => {
    expect(kioskTokenSchema.safeParse('a'.repeat(64)).success).toBe(true);
    expect(kioskTokenSchema.safeParse('A'.repeat(64)).success).toBe(false);
    expect(kioskTokenSchema.safeParse('a'.repeat(63)).success).toBe(false);
  });
  it('takes a digits-only PIN and a break of 0 to 480 at the kiosk', () => {
    const base = { person_id: ID, punch_id: ID2, client_submission_id: ID2 };
    expect(kioskClockOutSchema.safeParse({ ...base, pin: '4821', break_minutes: 30 }).success).toBe(
      true,
    );
    expect(kioskClockOutSchema.safeParse({ ...base, pin: '48x1', break_minutes: 30 }).success).toBe(
      false,
    );
    expect(
      kioskClockOutSchema.safeParse({ ...base, pin: '4821', break_minutes: 481 }).success,
    ).toBe(false);
  });
});

describe('the location reading at clock-in', () => {
  it('is optional and bounded', () => {
    const base = { location_id: ID, client_submission_id: ID2 };
    expect(clockInSchema.safeParse(base).success).toBe(true);
    expect(
      clockInSchema.safeParse({ ...base, latitude: 44.9, longitude: -93.2, accuracy_m: 12 })
        .success,
    ).toBe(true);
    expect(
      clockInSchema.safeParse({ ...base, latitude: 120, longitude: 0, accuracy_m: 1 }).success,
    ).toBe(false);
  });
});
