import { describe, expect, it } from 'vitest';
import {
  MAX_KEEP_DAYS,
  parseKeepDays,
  placeHoldSchema,
  releaseHoldSchema,
  retentionSettingSchema,
} from './schemas';

const ORG = '11111111-1111-4111-8111-111111111111';
const LOC = '22222222-2222-4222-8222-222222222222';
const REC = '33333333-3333-4333-8333-333333333333';

describe('retentionSettingSchema', () => {
  const base = { organization_id: ORG, location_id: null, record_type: 'tasks', auto_purge: true };
  it('accepts forever, a day count and a reset', () => {
    for (const keep_days of [0, 30, MAX_KEEP_DAYS, null]) {
      expect(retentionSettingSchema.safeParse({ ...base, keep_days }).success).toBe(true);
    }
  });
  it('refuses negative, fractional and too long periods, and odd keys', () => {
    for (const keep_days of [-1, 1.5, MAX_KEEP_DAYS + 1]) {
      expect(retentionSettingSchema.safeParse({ ...base, keep_days }).success).toBe(false);
    }
    expect(retentionSettingSchema.safeParse({ ...base, keep_days: 30, x: 1 }).success).toBe(false);
    expect(
      retentionSettingSchema.safeParse({ ...base, keep_days: 30, record_type: 'Tasks; drop' })
        .success,
    ).toBe(false);
  });
});

describe('placeHoldSchema', () => {
  const range = {
    scope: 'range',
    organization_id: ORG,
    location_id: LOC,
    record_type: null,
    from_date: '2026-01-01',
    until_date: '2026-03-31',
    reason: 'Claim 42',
  };
  it('accepts a date range, on one day too', () => {
    expect(placeHoldSchema.safeParse(range).success).toBe(true);
    expect(placeHoldSchema.safeParse({ ...range, until_date: '2026-01-01' }).success).toBe(true);
  });
  it('refuses a backwards range, a bad date and a short reason', () => {
    expect(placeHoldSchema.safeParse({ ...range, until_date: '2025-12-31' }).success).toBe(false);
    expect(placeHoldSchema.safeParse({ ...range, from_date: '2026-02-30' }).success).toBe(false);
    expect(placeHoldSchema.safeParse({ ...range, reason: '  ab  ' }).success).toBe(false);
    expect(placeHoldSchema.safeParse({ ...range, reason: 'x'.repeat(1001) }).success).toBe(false);
  });
  it('accepts one record and lowercases its id', () => {
    const parsed = placeHoldSchema.safeParse({
      scope: 'record',
      organization_id: ORG,
      record_type: 'incidents',
      record_id: ` ${REC.toUpperCase()} `,
      reason: 'Claim 42',
    });
    expect(parsed.success).toBe(true);
    if (parsed.success && parsed.data.scope === 'record') expect(parsed.data.record_id).toBe(REC);
  });
  it('refuses a record hold on the audit log, without an id, or with dates', () => {
    const rec = { scope: 'record', organization_id: ORG, record_type: 'incidents', reason: 'abc' };
    expect(placeHoldSchema.safeParse({ ...rec, record_id: 'nope' }).success).toBe(false);
    expect(
      placeHoldSchema.safeParse({ ...rec, record_type: 'audit_log', record_id: REC }).success,
    ).toBe(false);
    expect(
      placeHoldSchema.safeParse({ ...rec, record_id: REC, from_date: '2026-01-01' }).success,
    ).toBe(false);
  });
});

describe('releaseHoldSchema and parseKeepDays', () => {
  it('needs an id and a reason', () => {
    expect(releaseHoldSchema.safeParse({ hold_id: REC, reason: 'Settled' }).success).toBe(true);
    expect(releaseHoldSchema.safeParse({ hold_id: REC, reason: '' }).success).toBe(false);
    expect(releaseHoldSchema.safeParse({ hold_id: 'x', reason: 'Settled' }).success).toBe(false);
  });
  it('reads forever and whole numbers only', () => {
    expect(parseKeepDays('forever')).toBe(0);
    expect(parseKeepDays(' 365 ')).toBe(365);
    expect(parseKeepDays('')).toBeUndefined();
    expect(parseKeepDays('1e3')).toBeUndefined();
    expect(parseKeepDays('-5')).toBeUndefined();
  });
});
