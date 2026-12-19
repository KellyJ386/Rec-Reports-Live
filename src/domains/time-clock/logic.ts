// Pure time clock logic: worked time, flag labels, local dates, and the notification titles.
// No server imports, so vitest can load it. Times are always shown in the location's time zone.
import { addDays } from '@/lib/time';

/** "My time" shows this many days, today included. */
export const MY_TIME_DAYS = 14;

/** The flags time_clock_day and my_punches return for a row. */
export type PunchFlags = {
  late: boolean;
  early_out: boolean;
  no_show?: boolean;
  missed_clock_out: boolean;
  unscheduled: boolean;
  /** time_clock_day only: the person had a punch at another location during this shift. */
  punched_elsewhere?: boolean;
};

/** Plain words for each flag, in a fixed order. */
export function flagLabels(flags: PunchFlags): string[] {
  const out: string[] = [];
  if (flags.no_show) out.push('No-show');
  if (flags.punched_elsewhere) out.push('Clocked in at another location then');
  if (flags.late) out.push('Late');
  if (flags.early_out) out.push('Left early');
  if (flags.missed_clock_out) out.push('Did not clock out');
  if (flags.unscheduled) out.push('Not on the schedule');
  return out;
}

/**
 * Minutes worked in a closed punch: real elapsed time (a clock change counts as it happened)
 * minus the break, never below 0. Null for an open punch or a bad time.
 */
export function workedMinutes(
  clockInAt: string,
  clockOutAt: string | null,
  breakMinutes: number,
): number | null {
  if (!clockOutAt) return null;
  const start = Date.parse(clockInAt);
  const end = Date.parse(clockOutAt);
  if (Number.isNaN(start) || Number.isNaN(end) || end <= start) return null;
  return Math.max(0, Math.floor((end - start) / 60000) - Math.max(0, breakMinutes));
}

/** "7 h 25 min", "45 min", "8 h". */
export function formatMinutes(minutes: number): string {
  const m = Math.max(0, Math.round(minutes));
  const h = Math.floor(m / 60);
  const rest = m % 60;
  if (h === 0) return `${rest} min`;
  return rest === 0 ? `${h} h` : `${h} h ${rest} min`;
}

/** The local date ('YYYY-MM-DD') of an instant in a time zone, or null when either is bad. */
export function localDateOf(ms: number, timeZone: string): string | null {
  if (!Number.isFinite(ms)) return null;
  try {
    const parts = new Intl.DateTimeFormat('en-CA', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    }).formatToParts(new Date(ms));
    const get = (t: string) => parts.find((p) => p.type === t)?.value ?? '';
    const text = `${get('year')}-${get('month')}-${get('day')}`;
    return /^\d{4}-\d{2}-\d{2}$/.test(text) ? text : null;
  } catch {
    return null;
  }
}

/** The dates "My time" reads: the last MY_TIME_DAYS local days, today included. */
export function myTimeRange(nowMs: number, timeZone: string): { from: string; to: string } | null {
  const to = localDateOf(nowMs, timeZone);
  if (!to) return null;
  const from = addDays(to, -(MY_TIME_DAYS - 1));
  return from ? { from, to } : null;
}

/** A clock time in a zone: "9:05 AM". */
export function clockText(iso: string | null, timeZone: string): string {
  if (!iso) return '';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  try {
    return new Intl.DateTimeFormat('en-US', {
      timeZone,
      hour: 'numeric',
      minute: '2-digit',
    }).format(d);
  } catch {
    return '';
  }
}

/** A day and a clock time in a zone: "Wed, Jun 10, 9:05 AM". */
export function dayClockText(iso: string | null, timeZone: string): string {
  if (!iso) return '';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  try {
    return new Intl.DateTimeFormat('en-US', {
      timeZone,
      weekday: 'short',
      month: 'short',
      day: 'numeric',
      hour: 'numeric',
      minute: '2-digit',
    }).format(d);
  } catch {
    return iso;
  }
}

/** A date as a heading: "Wed, Jun 10". */
export function dayHeading(date: string): string {
  const ms = Date.parse(`${date}T12:00:00Z`);
  if (Number.isNaN(ms)) return date;
  return new Intl.DateTimeFormat('en-US', {
    timeZone: 'UTC',
    weekday: 'short',
    month: 'short',
    day: 'numeric',
  }).format(new Date(ms));
}

/** True when an open punch began more than `hours` ago. */
export function openLongerThan(clockInAt: string, nowMs: number, hours: number): boolean {
  const start = Date.parse(clockInAt);
  return !Number.isNaN(start) && nowMs - start > hours * 3600000;
}
