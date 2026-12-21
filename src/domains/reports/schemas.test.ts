import { describe, expect, it } from 'vitest';
import { exportQuerySchema, recipientSettingSchema, reportQuerySchema } from './schemas';

const LOC = '7b0e3c43-6f3f-4b8c-9a55-0c2f2d0a5f10';

describe('report and export queries', () => {
  it('accepts a range within the limits', () => {
    expect(
      reportQuerySchema.safeParse({
        location_id: LOC,
        report: 'tasks',
        from: '2026-01-01',
        to: '2027-02-04',
      }).success,
    ).toBe(true);
    expect(
      exportQuerySchema.safeParse({
        location_id: LOC,
        report: 'tasks',
        from: '2026-01-01',
        to: '2027-01-01',
        format: 'xlsx',
      }).success,
    ).toBe(true);
  });
  it('refuses a range over the limits, backwards, or a bad date', () => {
    const over = reportQuerySchema.safeParse({
      location_id: LOC,
      report: 'tasks',
      from: '2026-01-01',
      to: '2027-02-05',
    });
    expect(over.success).toBe(false);
    expect(over.error?.issues[0]?.message).toMatch(/at most 400 days/);
    const exp = exportQuerySchema.safeParse({
      location_id: LOC,
      report: 'tasks',
      from: '2026-01-01',
      to: '2027-01-02',
      format: 'csv',
    });
    expect(exp.error?.issues[0]?.message).toMatch(/at most 366 days/);
    expect(
      reportQuerySchema.safeParse({
        location_id: LOC,
        report: 'tasks',
        from: '2026-02-02',
        to: '2026-02-01',
      }).error?.issues[0]?.message,
    ).toMatch(/before the start/);
    expect(
      reportQuerySchema.safeParse({
        location_id: LOC,
        report: 'tasks',
        from: '2026-02-30',
        to: '2026-03-01',
      }).success,
    ).toBe(false);
  });
  it('refuses unknown reports, formats and keys', () => {
    expect(
      reportQuerySchema.safeParse({
        location_id: LOC,
        report: 'messages',
        from: '2026-01-01',
        to: '2026-01-02',
      }).success,
    ).toBe(false);
    expect(
      exportQuerySchema.safeParse({
        location_id: LOC,
        report: 'tasks',
        from: '2026-01-01',
        to: '2026-01-02',
        format: 'html',
      }).success,
    ).toBe(false);
    expect(
      reportQuerySchema.safeParse({
        location_id: LOC,
        report: 'tasks',
        from: '2026-01-01',
        to: '2026-01-02',
        x: 1,
      }).success,
    ).toBe(false);
  });
});

describe('recipient settings', () => {
  it('needs a period and a boolean', () => {
    expect(
      recipientSettingSchema.safeParse({
        location_id: LOC,
        person_id: LOC,
        period: 'month',
        enabled: false,
      }).success,
    ).toBe(true);
    expect(
      recipientSettingSchema.safeParse({
        location_id: LOC,
        person_id: LOC,
        period: 'day',
        enabled: true,
      }).success,
    ).toBe(false);
    expect(
      recipientSettingSchema.safeParse({
        location_id: LOC,
        person_id: LOC,
        period: 'week',
        enabled: 'on',
      }).success,
    ).toBe(false);
  });
});
