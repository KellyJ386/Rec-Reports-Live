// The payroll file (Phase 7, migration 20261227000200): the rows of payroll_export as lines for a
// payroll company. Pure: unit tested. Hours are decimal with two places, as on the printout, so
// the file and the printed report always agree.
import { decimalHours } from './timesheet-logic';
import type { PayrollFile, PayrollFormat, PayrollLayout } from './timesheet-schemas';

export type PayrollColumn = { key: string; label: string; type: 'text' | 'number' | 'date' };
export type PayrollLine = Record<string, string | number | null>;

/** The pay codes of the "one line per pay code" file. */
export const REGULAR_CODE = 'REG';
export const OVERTIME_CODE = 'OT';

const col = (key: string, label: string, type: PayrollColumn['type'] = 'text'): PayrollColumn => ({
  key,
  label,
  type,
});

export const PAYROLL_COLUMNS: Record<PayrollLayout, PayrollColumn[]> = {
  people: [
    col('employee_number', 'Employee number'),
    col('last_name', 'Last name'),
    col('first_name', 'First name'),
    col('regular_hours', 'Regular hours', 'number'),
    col('overtime_hours', 'Overtime hours', 'number'),
    col('total_hours', 'Total hours', 'number'),
    col('location', 'Location'),
    col('period_start', 'Period start', 'date'),
    col('period_end', 'Period end', 'date'),
    col('approved', 'Approved'),
  ],
  pay_codes: [
    col('employee_number', 'Employee number'),
    col('last_name', 'Last name'),
    col('first_name', 'First name'),
    col('pay_code', 'Pay code'),
    col('hours', 'Hours', 'number'),
    col('location', 'Location'),
    col('period_start', 'Period start', 'date'),
    col('period_end', 'Period end', 'date'),
    col('approved', 'Approved'),
  ],
};

const hours = (minutes: number) => Number(decimalHours(minutes));

export function payrollLines(file: PayrollFile, layout: PayrollLayout): PayrollLine[] {
  return file.rows.flatMap((r): PayrollLine[] => {
    const person = {
      employee_number: r.employee_number,
      last_name: r.last_name,
      first_name: r.first_name,
    };
    const rest = {
      location: r.location_name,
      period_start: file.period_start,
      period_end: file.period_end,
      approved: r.status === 'approved' ? 'Yes' : 'No',
    };
    if (layout === 'people') {
      return [
        {
          ...person,
          regular_hours: hours(r.regular_minutes),
          overtime_hours: hours(r.overtime_minutes),
          total_hours: hours(r.worked_minutes),
          ...rest,
        },
      ];
    }
    // A pay code with no hours has no line: a payroll import reads each line as hours to pay.
    return [
      { pay_code: REGULAR_CODE, minutes: r.regular_minutes },
      { pay_code: OVERTIME_CODE, minutes: r.overtime_minutes },
    ]
      .filter((p) => p.minutes > 0)
      .map((p) => ({ ...person, pay_code: p.pay_code, hours: hours(p.minutes), ...rest }));
  });
}

/** "payroll-a1-arena-2026-11-08-to-2026-11-21.csv": the place and the dates only. */
export function payrollFilename(file: PayrollFile, placeSlug: string, format: PayrollFormat) {
  return `payroll-${placeSlug}-${file.period_start}-to-${file.period_end}.${format}`;
}
