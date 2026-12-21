// Pure helpers for reports, exports and report emails (slices 7d, 7e): labels, date ranges, the
// export columns of each report, file names, and the text of a report email. No I/O, so every
// function is unit tested. Nothing here ever sees injury details, message content, booking
// contacts, fix reasons or work order descriptions and notes: the RPCs never return them.
import { clip } from '@/lib/cron/run-all';
import type { ExportFormat, ExportRow, Period, PeriodSummary, ReportKey } from './schemas';
import { REPORT_KEYS, daysInRange } from './schemas';

/** The module a report reads (its source module): the report needs view on it too. */
export const REPORT_MODULE: Record<ReportKey, string> = {
  checklists: 'checklists',
  incidents: 'incidents',
  accidents: 'accidents',
  daily_log: 'daily_log',
  headcounts: 'headcounts',
  tasks: 'tasks',
  bookings: 'facility_schedule',
  work_orders: 'maintenance',
  time_clock: 'time_clock',
};

/** The level on the source module an export needs (private.report_export_level). */
export const EXPORT_LEVEL: Record<ReportKey, 'view' | 'admin'> = {
  checklists: 'view',
  incidents: 'admin',
  accidents: 'admin',
  daily_log: 'view',
  headcounts: 'view',
  tasks: 'admin',
  bookings: 'view',
  work_orders: 'admin',
  time_clock: 'admin',
};

export const REPORT_LABELS: Record<ReportKey, string> = {
  checklists: 'Checklists',
  incidents: 'Incidents',
  accidents: 'Accidents',
  daily_log: 'Daily log',
  headcounts: 'Headcounts',
  tasks: 'Tasks',
  bookings: 'Bookings',
  work_orders: 'Work orders',
  time_clock: 'Time clock',
};

export const FORMAT_LABELS: Record<ExportFormat, string> = {
  csv: 'CSV',
  xlsx: 'Excel',
  pdf: 'PDF',
};

export const FORMAT_TYPES: Record<ExportFormat, string> = {
  csv: 'text/csv; charset=utf-8',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  pdf: 'application/pdf',
};

export const PERIOD_LABELS: Record<Period, string> = {
  week: 'Weekly',
  month: 'Monthly',
  quarter: 'Quarterly',
  year: 'Year-end',
};

export function isReportKey(value: unknown): value is ReportKey {
  return typeof value === 'string' && (REPORT_KEYS as readonly string[]).includes(value);
}

// ---------------------------------------------------------------------------
// Dates
// ---------------------------------------------------------------------------

/** YYYY-MM-DD plus `days` (negative goes back). */
export function shiftDate(date: string, days: number): string {
  return new Date(Date.parse(`${date}T00:00:00Z`) + days * 86_400_000).toISOString().slice(0, 10);
}

/** The local date of an instant in a time zone (YYYY-MM-DD), or the UTC date if the zone is bad. */
export function localDate(ms: number, timeZone: string): string {
  try {
    const parts = new Intl.DateTimeFormat('en-CA', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    }).formatToParts(new Date(ms));
    const get = (t: string) => parts.find((p) => p.type === t)?.value ?? '';
    return `${get('year')}-${get('month')}-${get('day')}`;
  } catch {
    return new Date(ms).toISOString().slice(0, 10);
  }
}

/** The default range of the reports screen: the last 30 days, today included. */
export function defaultRange(today: string): { from: string; to: string } {
  return { from: shiftDate(today, -29), to: today };
}

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

function parts(date: string): { y: number; m: number; d: number } {
  const [y, m, d] = date.split('-').map(Number);
  return { y: y ?? 0, m: m ?? 1, d: d ?? 1 };
}

/** "Dec 14, 2026". */
export function dateText(date: string): string {
  const { y, m, d } = parts(date);
  return `${MONTHS[m - 1] ?? ''} ${d}, ${y}`;
}

/** "Dec 14" (for chart labels). */
export function shortDateText(date: string): string {
  const { m, d } = parts(date);
  return `${MONTHS[m - 1] ?? ''} ${d}`;
}

/** "Dec 14 to 20, 2026", "Nov 30 to Dec 6, 2026", "Dec 28, 2026 to Jan 3, 2027", or one date. */
export function rangeText(from: string, to: string): string {
  if (from === to) return dateText(from);
  const a = parts(from);
  const b = parts(to);
  if (a.y !== b.y) return `${dateText(from)} to ${dateText(to)}`;
  if (a.m !== b.m) return `${MONTHS[a.m - 1]} ${a.d} to ${MONTHS[b.m - 1]} ${b.d}, ${b.y}`;
  return `${MONTHS[a.m - 1]} ${a.d} to ${b.d}, ${b.y}`;
}

// ---------------------------------------------------------------------------
// Numbers
// ---------------------------------------------------------------------------

export function countText(n: number): string {
  return Math.round(n).toLocaleString('en-US');
}

export function hoursText(h: number): string {
  return `${(Math.round(h * 10) / 10).toLocaleString('en-US')} h`;
}

/** Share as a whole percent, or null when the total is 0. */
export function percent(part: number, total: number): number | null {
  return total > 0 ? Math.round((part / total) * 100) : null;
}

// ---------------------------------------------------------------------------
// Report emails (7e)
// ---------------------------------------------------------------------------

/** "Weekly report for A1 Arena: Dec 14 to 20, 2026" (at most 120 characters). */
export function reportEmailSubject(
  period: Period,
  locationName: string,
  start: string,
  end: string,
): string {
  const place = locationName.trim() === '' ? 'your location' : locationName.trim();
  return clip(`${PERIOD_LABELS[period]} report for ${place}: ${rangeText(start, end)}`, 120);
}

function plural(n: number, one: string, many: string): string {
  return `${countText(n)} ${n === 1 ? one : many}`;
}

/**
 * The "At a glance" lines of a report email, in report order, for the reports this person may see
 * (their modules) and whose module is on (the summary has a key for it). Counts only.
 */
export function atAGlanceLines(summary: PeriodSummary, modules: readonly string[]): string[] {
  const allowed = new Set(modules);
  const lines: string[] = [];
  for (const key of REPORT_KEYS) {
    if (!allowed.has(key)) continue;
    const label = REPORT_LABELS[key];
    switch (key) {
      case 'checklists': {
        const s = summary.checklists;
        if (s)
          lines.push(
            `${label}: ${countText(s.on_time)} on time, ${countText(s.late)} late, ${countText(s.missed)} missed`,
          );
        break;
      }
      case 'incidents':
      case 'accidents': {
        const s = summary[key];
        if (s) lines.push(`${label}: ${countText(s.total)}`);
        break;
      }
      case 'daily_log': {
        const s = summary.daily_log;
        if (s)
          lines.push(
            `${label}: ${plural(s.total, 'entry', 'entries')}, ${plural(s.handoffs, 'handoff', 'handoffs')}`,
          );
        break;
      }
      case 'headcounts': {
        const s = summary.headcounts;
        if (s)
          lines.push(
            `${label}: ${plural(s.total, 'count', 'counts')}, peak ${countText(s.peak)}, ${countText(s.over_capacity)} over capacity`,
          );
        break;
      }
      case 'tasks': {
        const s = summary.tasks;
        if (s)
          lines.push(
            `${label}: ${countText(s.done_on_time + s.done_late)} done (${countText(s.done_late)} late), ${countText(s.overdue)} overdue`,
          );
        break;
      }
      case 'bookings': {
        const s = summary.bookings;
        if (s) lines.push(`${label}: ${countText(s.total)}, ${hoursText(s.hours)}`);
        break;
      }
      case 'work_orders': {
        const s = summary.work_orders;
        if (s)
          lines.push(
            `${label}: ${countText(s.opened)} opened, ${countText(s.done)} done, ${countText(s.overdue_now)} overdue now`,
          );
        break;
      }
      case 'time_clock': {
        const s = summary.time_clock;
        if (s)
          lines.push(`${label}: ${plural(s.punches, 'punch', 'punches')}, ${hoursText(s.hours)}`);
        break;
      }
    }
  }
  return lines;
}

/** notifications.body holds at most 500 characters. */
export const EMAIL_BODY_MAX = 500;

/** The body of a report email: "At a glance" and one line per report, at most 500 characters. */
export function reportEmailBody(lines: readonly string[]): string {
  const out = ['At a glance:'];
  if (lines.length === 0) out.push('- Nothing to show for this period.');
  let length = out.join('\n').length;
  for (const line of lines) {
    const next = `- ${clip(line, 150)}`;
    if (length + 1 + next.length > EMAIL_BODY_MAX) break;
    out.push(next);
    length += 1 + next.length;
  }
  return out.join('\n');
}

/** Where a report email leads: the reports screen for the location and the period's dates. */
export function reportsLink(locationId: string, from: string, to: string): string {
  const params = new URLSearchParams({ location: locationId, from, to });
  return `/app/reports?${params.toString()}`;
}

// ---------------------------------------------------------------------------
// Export files (7d)
// ---------------------------------------------------------------------------

/** Lower-case letters, digits and dashes only (at most 40), or "location". */
export function slugText(text: string): string {
  const slug = text
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 40)
    .replace(/-+$/g, '');
  return slug === '' ? 'location' : slug;
}

/** "work-orders-a1-arena-2026-11-01-to-2026-11-30.csv": the module, the place and the dates only. */
export function exportFilename(
  report: ReportKey,
  locationName: string,
  from: string,
  to: string,
  format: ExportFormat,
): string {
  return `${report.replace(/_/g, '-')}-${slugText(locationName)}-${from}-to-${to}.${format}`;
}

export type ColumnType = 'text' | 'number' | 'datetime' | 'date' | 'boolean';
export type ExportColumn = { key: string; label: string; type: ColumnType };

const c = (key: string, label: string, type: ColumnType = 'text'): ExportColumn => ({
  key,
  label,
  type,
});

/** The columns of each export, in order (the keys report_export returns). */
export const EXPORT_COLUMNS: Record<ReportKey, ExportColumn[]> = {
  checklists: [
    c('due_at', 'Due', 'datetime'),
    c('checklist', 'Checklist'),
    c('space', 'Space'),
    c('result', 'Result'),
    c('completed_at', 'Done at', 'datetime'),
    c('failed_items', 'Failed items', 'number'),
  ],
  incidents: [
    c('occurred_at', 'Happened', 'datetime'),
    c('reported_at', 'Reported', 'datetime'),
    c('type', 'Type'),
    c('severity', 'Severity'),
    c('activity', 'Activity'),
    c('space', 'Space'),
    c('status', 'Status'),
  ],
  accidents: [
    c('occurred_at', 'Happened', 'datetime'),
    c('reported_at', 'Reported', 'datetime'),
    c('severity', 'Severity'),
    c('activity', 'Activity'),
    c('space', 'Space'),
    c('status', 'Status'),
  ],
  daily_log: [
    c('business_date', 'Day', 'date'),
    c('created_at', 'Written', 'datetime'),
    c('category', 'Category'),
    c('space', 'Space'),
    c('handoff', 'Handoff', 'boolean'),
    c('correction', 'Correction', 'boolean'),
  ],
  headcounts: [
    c('counted_at', 'Counted', 'datetime'),
    c('space', 'Space'),
    c('point', 'Counting point'),
    c('count', 'Count', 'number'),
    c('capacity', 'Capacity', 'number'),
    c('over_capacity', 'Over capacity', 'boolean'),
  ],
  tasks: [
    c('due_at', 'Due', 'datetime'),
    c('title', 'Task'),
    c('status', 'Status'),
    c('priority', 'Priority'),
    c('space', 'Space'),
    c('completed_at', 'Done at', 'datetime'),
    c('done_on_time', 'On time', 'boolean'),
  ],
  bookings: [
    c('start_at', 'Starts', 'datetime'),
    c('end_at', 'Ends', 'datetime'),
    c('hours', 'Hours', 'number'),
    c('space', 'Space'),
    c('title', 'Booking'),
    c('kind', 'Kind'),
    c('status', 'Status'),
  ],
  work_orders: [
    c('created_at', 'Opened', 'datetime'),
    c('title', 'Work order'),
    c('source', 'Source'),
    c('priority', 'Priority'),
    c('status', 'Status'),
    c('due_on', 'Due', 'date'),
    c('completed_at', 'Done at', 'datetime'),
    c('asset', 'Asset'),
    c('space', 'Space'),
  ],
  time_clock: [
    c('person', 'Person'),
    c('clock_in_at', 'Clock in', 'datetime'),
    c('clock_out_at', 'Clock out', 'datetime'),
    c('break_minutes', 'Break (min)', 'number'),
    c('hours', 'Hours', 'number'),
    c('added_by_admin', 'Added by an admin', 'boolean'),
  ],
};

const RESULT_LABELS: Record<string, string> = {
  on_time: 'On time',
  late: 'Late',
  missed: 'Missed',
  open: 'Open',
  in_progress: 'In progress',
  on_the_spot: 'On the spot',
  on_hold: 'On hold',
  done: 'Done',
  cancelled: 'Cancelled',
};

/** "2026-11-03 14:05" in the location's zone, or "" for a bad instant. */
export function localDateTime(iso: string, timeZone: string): string {
  const ms = Date.parse(iso);
  if (Number.isNaN(ms)) return '';
  try {
    const p = new Intl.DateTimeFormat('en-CA', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      hourCycle: 'h23',
    }).formatToParts(new Date(ms));
    const get = (t: string) => p.find((x) => x.type === t)?.value ?? '';
    return `${get('year')}-${get('month')}-${get('day')} ${get('hour')}:${get('minute')}`;
  } catch {
    return new Date(ms).toISOString().slice(0, 16).replace('T', ' ');
  }
}

/** One cell as plain text (CSV and PDF): local times, Yes / No, labels for codes. */
export function cellText(
  col: ExportColumn,
  value: ExportRow[string] | undefined,
  timeZone: string,
): string {
  if (value === null || value === undefined) return '';
  switch (col.type) {
    case 'datetime':
      return typeof value === 'string' ? localDateTime(value, timeZone) : '';
    case 'boolean':
      return value === true ? 'Yes' : value === false ? 'No' : '';
    case 'number':
      return typeof value === 'number' ? String(value) : String(value);
    case 'date':
      return String(value);
    default: {
      const text = String(value);
      return col.key === 'result' || col.key === 'status' ? (RESULT_LABELS[text] ?? text) : text;
    }
  }
}

/** The note written into a cut file. */
export function truncatedNote(rows: number): string {
  return `Only the newest ${countText(rows)} rows are in this file. Pick a shorter range for the rest.`;
}

/** Days in a range, for screens ("30 days"). */
export function rangeDaysText(from: string, to: string): string {
  const n = daysInRange(from, to);
  return `${n} ${n === 1 ? 'day' : 'days'}`;
}

/** Ranges longer than this are charted and tabled by week (Monday to Sunday) rather than by day. */
export const DAILY_MAX_DAYS = 62;

export type Bucket<T extends string> = {
  label: string;
  from: string;
  to: string;
  values: Record<T, number>;
};

/**
 * The per-day rows of a report grouped for a chart: one bucket per day up to 62 days, else one per
 * week (weeks start on Monday; the first and last may be short). Values are summed, except the keys
 * in `max`, which keep the highest day (a peak).
 */
export function bucketDays<T extends string>(
  days: readonly ({ day: string } & Record<T, number>)[],
  keys: readonly T[],
  max: readonly T[] = [],
): Bucket<T>[] {
  const weekly = days.length > DAILY_MAX_DAYS;
  const out: Bucket<T>[] = [];
  for (const d of days) {
    const weekday = (new Date(`${d.day}T00:00:00Z`).getUTCDay() + 6) % 7; // Monday 0
    const last = out[out.length - 1];
    if (weekly && last && weekday !== 0) {
      last.to = d.day;
      for (const k of keys) {
        last.values[k] = max.includes(k) ? Math.max(last.values[k], d[k]) : last.values[k] + d[k];
      }
      continue;
    }
    const values = {} as Record<T, number>;
    for (const k of keys) values[k] = d[k];
    out.push({ label: shortDateText(d.day), from: d.day, to: d.day, values });
  }
  if (weekly)
    for (const b of out)
      b.label =
        b.from === b.to
          ? shortDateText(b.from)
          : `${shortDateText(b.from)} to ${shortDateText(b.to)}`;
  return out;
}
