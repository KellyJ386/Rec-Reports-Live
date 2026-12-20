// Input validation and result parsing for reports, exports and report emails (slices 7d, 7e).
// Mirrors supabase/migrations/20261222000400_reports.sql and 20261222000500_report_emails.sql:
// same report keys, same limits (a report covers at most 400 days, an export 366 days and 2,000
// rows). The database stays the authority; these schemas reject bad input before it reaches an
// RPC, and check what comes back before a screen or a file uses it. Strict objects for input:
// unknown keys are rejected.
import { z } from 'zod';

export const REPORT_KEYS = [
  'checklists',
  'incidents',
  'accidents',
  'daily_log',
  'headcounts',
  'tasks',
  'bookings',
  'work_orders',
  'time_clock',
] as const;
export type ReportKey = (typeof REPORT_KEYS)[number];

export const EXPORT_FORMATS = ['csv', 'xlsx', 'pdf'] as const;
export type ExportFormat = (typeof EXPORT_FORMATS)[number];

export const PERIODS = ['week', 'month', 'quarter', 'year'] as const;
export type Period = (typeof PERIODS)[number];

/** private.report_max_days(). */
export const REPORT_MAX_DAYS = 400;
/** private.export_max_days(). */
export const EXPORT_MAX_DAYS = 366;
/** private.export_max_rows(). */
export const EXPORT_MAX_ROWS = 2000;

const ID = z.guid('Reload the page and try again');

export const dateOnly = z
  .string('Pick a start and an end date.')
  .regex(/^\d{4}-\d{2}-\d{2}$/, 'That date is not valid')
  .refine((v) => {
    const ms = Date.parse(`${v}T00:00:00Z`);
    return !Number.isNaN(ms) && new Date(ms).toISOString().slice(0, 10) === v;
  }, 'That date is not valid');

/** Days from `from` to `to`, both counted (Jan 1 to Jan 1 is 1). */
export function daysInRange(from: string, to: string): number {
  return (
    Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86_400_000) + 1
  );
}

function rangeCheck(max: number, what: 'report' | 'export') {
  return (v: { from: string; to: string }, ctx: z.RefinementCtx) => {
    if (v.to < v.from) {
      ctx.addIssue({ code: 'custom', message: 'The end date is before the start date.' });
    } else if (daysInRange(v.from, v.to) > max) {
      ctx.addIssue({
        code: 'custom',
        message:
          what === 'report'
            ? `A report covers at most ${max} days. Pick a shorter range.`
            : `An export covers at most ${max} days. Pick a shorter range.`,
      });
    }
  };
}

export const reportQuerySchema = z
  .strictObject({
    location_id: ID,
    report: z.enum(REPORT_KEYS, 'Pick a report'),
    from: dateOnly,
    to: dateOnly,
  })
  .superRefine(rangeCheck(REPORT_MAX_DAYS, 'report'));
export type ReportQuery = z.infer<typeof reportQuerySchema>;

export const exportQuerySchema = z
  .strictObject({
    location_id: ID,
    report: z.enum(REPORT_KEYS, 'Pick a report'),
    from: dateOnly,
    to: dateOnly,
    format: z.enum(EXPORT_FORMATS, 'Pick CSV, Excel or PDF'),
  })
  .superRefine(rangeCheck(EXPORT_MAX_DAYS, 'export'));
export type ExportQuery = z.infer<typeof exportQuerySchema>;

export const recipientSettingSchema = z.strictObject({
  location_id: ID,
  person_id: ID,
  period: z.enum(PERIODS, 'Pick week, month, quarter or year'),
  enabled: z.boolean('Pick on or off'),
});
export type RecipientSetting = z.infer<typeof recipientSettingSchema>;

// ---------------------------------------------------------------------------
// What the report RPCs return (jsonb). Counts and dates only.
// ---------------------------------------------------------------------------

const n = z.number();
const day = z.string();
const labelCount = z.object({ label: z.string(), count: n });

export const checklistsReportSchema = z.object({
  days: z.array(z.object({ day, on_time: n, late: n, missed: n, on_the_spot: n })),
  totals: z.object({ on_time: n, late: n, missed: n, on_the_spot: n }),
});

export const incidentsReportSchema = z.object({
  days: z.array(z.object({ day, count: n })),
  total: n,
  by_type: z.array(labelCount).nullable(),
  by_severity: z.array(labelCount),
  by_activity: z.array(labelCount),
  by_status: z.array(z.object({ status: z.string(), count: n })),
});

export const dailyLogReportSchema = z.object({
  days: z.array(z.object({ day, entries: n, handoffs: n })),
  total: n,
  handoffs: n,
  corrections: n,
  by_category: z.array(labelCount),
});

export const headcountsReportSchema = z.object({
  days: z.array(z.object({ day, counts: n, peak: n, over_capacity: n })),
  total: n,
  peak: n,
  over_capacity: n,
  spaces: z.array(
    z.object({
      space_id: z.string().nullable(),
      space: z.string(),
      counts: n,
      average: n,
      peak: n,
      over_capacity: n,
    }),
  ),
  space_days: z.array(
    z.object({
      day,
      space_id: z.string().nullable(),
      space: z.string(),
      counts: n,
      average: n,
      peak: n,
    }),
  ),
});

export const tasksReportSchema = z.object({
  days: z.array(z.object({ day, done_on_time: n, done_late: n, overdue: n, open: n })),
  totals: z.object({ done_on_time: n, done_late: n, overdue: n, open: n }),
  done_without_due: n,
});

export const bookingsReportSchema = z.object({
  days: z.array(z.object({ day, bookings: n, hours: n })),
  total: n,
  hours: n,
  spaces: z.array(
    z.object({ space_id: z.string().nullable(), space: z.string(), bookings: n, hours: n }),
  ),
});

export const workOrdersReportSchema = z.object({
  days: z.array(z.object({ day, opened: n, done: n })),
  opened: n,
  done: n,
  done_late: n,
  open_now: n,
  overdue_now: n,
  by_source: z.array(z.object({ source: z.string(), count: n })),
  by_priority: z.array(z.object({ priority: z.string(), count: n })),
});

export const timeClockReportSchema = z.object({
  days: z.array(z.object({ day, punches: n, hours: n })),
  punches: n,
  open: n,
  hours: n,
  people: z
    .array(z.object({ person_id: z.string(), name: z.string(), punches: n, hours: n }))
    .nullable(),
});

export const REPORT_SCHEMAS = {
  checklists: checklistsReportSchema,
  incidents: incidentsReportSchema,
  accidents: incidentsReportSchema,
  daily_log: dailyLogReportSchema,
  headcounts: headcountsReportSchema,
  tasks: tasksReportSchema,
  bookings: bookingsReportSchema,
  work_orders: workOrdersReportSchema,
  time_clock: timeClockReportSchema,
} as const;

export type ReportData = {
  [K in ReportKey]: z.infer<(typeof REPORT_SCHEMAS)[K]>;
};

/** report_export's answer: the rows are plain objects of scalars (see EXPORT_COLUMNS). */
export const exportResultSchema = z.object({
  location_name: z.string(),
  timezone: z.string(),
  rows: z.array(z.record(z.string(), z.union([z.string(), z.number(), z.boolean(), z.null()]))),
  row_count: n,
  truncated: z.boolean(),
});
export type ExportResult = z.infer<typeof exportResultSchema>;
export type ExportRow = ExportResult['rows'][number];

/** worker_period_report_summary: totals per report whose module is on. */
export const periodSummarySchema = z.object({
  checklists: z.object({ on_time: n, late: n, missed: n, on_the_spot: n }).optional(),
  incidents: z.object({ total: n }).optional(),
  accidents: z.object({ total: n }).optional(),
  daily_log: z.object({ total: n, handoffs: n }).optional(),
  headcounts: z.object({ total: n, peak: n, over_capacity: n }).optional(),
  tasks: z.object({ done_on_time: n, done_late: n, overdue: n, open: n }).optional(),
  bookings: z.object({ total: n, hours: n }).optional(),
  work_orders: z.object({ opened: n, done: n, overdue_now: n }).optional(),
  time_clock: z.object({ punches: n, hours: n }).optional(),
});
export type PeriodSummary = z.infer<typeof periodSummarySchema>;
