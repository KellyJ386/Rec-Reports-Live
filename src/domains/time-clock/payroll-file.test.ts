import { describe, expect, it } from 'vitest';
import { PAYROLL_COLUMNS, payrollFilename, payrollLines } from './payroll-file';
import { payrollHours } from './timesheet-logic';
import { payrollFileQuerySchema, payrollFileSchema } from './timesheet-schemas';

const file = payrollFileSchema.parse({
  period_start: '2026-11-08',
  period_end: '2026-11-21',
  location_name: null,
  left_out: 1,
  person_id: 'dropped',
  rows: [
    {
      location_name: 'A1 Arena',
      first_name: 'Sam',
      last_name: 'Staff',
      employee_number: '00100',
      regular_minutes: 510,
      overtime_minutes: 450,
      worked_minutes: 960,
      status: 'approved',
      open_punches: 0,
    },
    {
      location_name: 'A2 Centre',
      first_name: 'Sue',
      last_name: 'Staff',
      employee_number: null,
      regular_minutes: 245,
      overtime_minutes: 0,
      worked_minutes: 245,
      status: 'open',
      open_punches: 1,
    },
  ],
});

describe('payrollLines', () => {
  it('one line per person, decimal hours', () => {
    const lines = payrollLines(file, 'people');
    expect(lines).toHaveLength(2);
    expect(lines[0]).toEqual({
      employee_number: '00100',
      last_name: 'Staff',
      first_name: 'Sam',
      regular_hours: 8.5,
      overtime_hours: 7.5,
      total_hours: 16,
      location: 'A1 Arena',
      period_start: '2026-11-08',
      period_end: '2026-11-21',
      approved: 'Yes',
    });
    expect(lines[1]).toMatchObject({
      regular_hours: 4.08,
      employee_number: null,
      approved: 'No (still clocked in)',
    });
  });
  it('one line per pay code, none for zero hours', () => {
    expect(payrollLines(file, 'pay_codes').map((l) => [l.first_name, l.pay_code, l.hours])).toEqual(
      [
        ['Sam', 'REG', 8.5],
        ['Sam', 'OT', 7.5],
        ['Sue', 'REG', 4.08],
      ],
    );
  });
  it('every column is a key of every line', () => {
    for (const layout of ['people', 'pay_codes'] as const) {
      for (const line of payrollLines(file, layout)) {
        expect(Object.keys(line).sort()).toEqual(PAYROLL_COLUMNS[layout].map((c) => c.key).sort());
      }
    }
  });
  it('names the file by place and dates only', () => {
    expect(payrollFilename(file, 'all-locations', 'csv')).toBe(
      'payroll-all-locations-2026-11-08-to-2026-11-21.csv',
    );
  });
});

describe('payrollHours', () => {
  it('always adds up after rounding', () => {
    expect(payrollHours({ worked_minutes: 20, overtime_minutes: 10 })).toEqual({
      regular: '0.16',
      overtime: '0.17',
      total: '0.33',
    });
    for (let m = 0; m < 200; m += 7) {
      const h = payrollHours({ worked_minutes: 2400 + m, overtime_minutes: m });
      expect((Number(h.regular) + Number(h.overtime)).toFixed(2)).toBe(h.total);
    }
  });
});

describe('payrollFileQuerySchema', () => {
  const good = {
    location_id: null,
    period_start: '2026-11-08',
    layout: 'people',
    format: 'csv',
    include_unapproved: false,
  };
  it('takes a good query and refuses another layout, type or key', () => {
    expect(payrollFileQuerySchema.safeParse(good).success).toBe(true);
    expect(payrollFileQuerySchema.safeParse({ ...good, layout: 'x' }).success).toBe(false);
    expect(payrollFileQuerySchema.safeParse({ ...good, format: 'pdf' }).success).toBe(false);
    expect(payrollFileQuerySchema.safeParse({ ...good, extra: 1 }).success).toBe(false);
  });
});
