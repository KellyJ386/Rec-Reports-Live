// Pure logic for slice 5e: hours as text, pay period labels, geo badges, the kiosk's result texts
// and the device cookie's options. No server imports, so vitest can load it.
import { formatMinutes } from './logic';

export type TimesheetStatus = 'open' | 'confirmed' | 'approved';

export const TIMESHEET_STATUS_LABEL: Record<TimesheetStatus, string> = {
  open: 'Open',
  confirmed: 'Hours confirmed',
  approved: 'Approved',
};

export function timesheetStatusLabel(status: string): string {
  return TIMESHEET_STATUS_LABEL[status as TimesheetStatus] ?? 'Open';
}

export const PAY_PERIOD_LABEL = {
  weekly: 'Every week',
  biweekly: 'Every two weeks',
  semimonthly: 'Twice a month (1st to 15th, 16th to the end)',
  monthly: 'Once a month',
} as const;

/** "7.50": decimal hours, two places, for the payroll printout. */
export function decimalHours(minutes: number): string {
  const m = Math.max(0, Math.round(minutes));
  return (Math.round((m / 60) * 100) / 100).toFixed(2);
}

/**
 * Regular, overtime and total hours of one payroll line, two places, that always add up: the total
 * and the overtime are rounded, the regular hours are the difference. Used by the printout and the
 * payroll file, so the two agree.
 */
export function payrollHours(r: { worked_minutes: number; overtime_minutes: number }): {
  regular: string;
  overtime: string;
  total: string;
} {
  const total = decimalHours(r.worked_minutes);
  const overtime = decimalHours(r.overtime_minutes);
  return { regular: (Number(total) - Number(overtime)).toFixed(2), overtime, total };
}

/** Hours typed in a settings form ("40", "37.5") to whole minutes; blank is null (no overtime); NaN if not a number. */
export function parseHoursToMinutes(text: string): number | null {
  const t = text.trim();
  if (t === '') return null;
  if (!/^\d{1,3}(\.\d{1,2})?$/.test(t)) return Number.NaN;
  return Math.round(Number(t) * 60);
}

/** Minutes as the hours a settings field shows: 2400 -> "40", 2250 -> "37.5". */
export function minutesToHoursText(minutes: number | null): string {
  if (minutes === null) return '';
  return String(Math.round((minutes / 60) * 100) / 100);
}

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/** 'YYYY-MM-DD' as "Dec 6" (with the year when `withYear`). Bad input comes back as given. */
export function shortDate(date: string, withYear = false): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(date);
  if (!m) return date;
  const month = MONTHS[Number(m[2]) - 1];
  if (!month) return date;
  return `${month} ${Number(m[3])}${withYear ? `, ${m[1]}` : ''}`;
}

/** "Dec 6 to Dec 19, 2026" (the year once, or both when the period crosses New Year). */
export function periodLabel(start: string, end: string): string {
  const sy = start.slice(0, 4);
  const ey = end.slice(0, 4);
  return sy === ey
    ? `${shortDate(start)} to ${shortDate(end, true)}`
    : `${shortDate(start, true)} to ${shortDate(end, true)}`;
}

/** The label of a geo result on a punch. Only the two worth a badge. */
export function geoBadges(row: {
  clock_in_geo?: string | null;
  clock_out_geo?: string | null;
  off_site?: boolean | null;
  source?: string | null;
  kiosk_name?: string | null;
}): string[] {
  const out: string[] = [];
  if (row.off_site || row.clock_in_geo === 'outside' || row.clock_out_geo === 'outside') {
    out.push('Outside');
  }
  if (row.source === 'kiosk' || row.clock_in_geo === 'kiosk' || row.clock_out_geo === 'kiosk') {
    out.push(row.kiosk_name ? `Kiosk: ${row.kiosk_name}` : 'Kiosk');
  }
  return out;
}

/** Plain words for the geo setting. */
export const GEO_MODE_LABEL = {
  off: 'Do not check',
  record: 'Check and mark who is outside',
  require: 'Require it: a phone outside the circle cannot clock in',
} as const;

// ---- Kiosk ------------------------------------------------------------------------------------

export const KIOSK_RESULTS = [
  'ok',
  'wrong_pin',
  'person_locked',
  'pin_turned_off',
  'kiosk_locked',
] as const;
export type KioskResult = (typeof KIOSK_RESULTS)[number];

export function isKioskResult(value: unknown): value is KioskResult {
  return typeof value === 'string' && (KIOSK_RESULTS as readonly string[]).includes(value);
}

/** "15 minutes", "1 minute", "about 1 hour": how long until `until` (never below 1 minute). */
export function waitText(until: string | null | undefined, nowMs: number): string {
  const end = until ? Date.parse(until) : Number.NaN;
  if (Number.isNaN(end)) return 'a little while';
  const minutes = Math.max(1, Math.ceil((end - nowMs) / 60000));
  if (minutes < 60) return minutes === 1 ? '1 minute' : `${minutes} minutes`;
  const hours = Math.round(minutes / 60);
  return hours === 1 ? 'about 1 hour' : `about ${hours} hours`;
}

/** What the kiosk says for a result that is not `ok`. Never says which part (person or PIN) was wrong beyond the PIN. */
export function kioskResultText(
  result: KioskResult,
  lockedUntil: string | null | undefined,
  nowMs: number,
): string {
  switch (result) {
    case 'ok':
      return '';
    case 'wrong_pin':
      return 'That PIN is not right. Try again.';
    case 'person_locked':
      return `Too many wrong PINs. Try again in ${waitText(lockedUntil, nowMs)}, or ask a manager.`;
    case 'pin_turned_off':
      return 'Your PIN was turned off after too many wrong tries. Set a new one on your phone under My time.';
    case 'kiosk_locked':
      return `This kiosk is locked after too many wrong PINs. Try again in ${waitText(lockedUntil, nowMs)}, or ask a manager.`;
  }
}

export const KIOSK_NOT_SET_UP = 'This device is not set up as a kiosk. Ask a manager.';
export const KIOSK_RESET_MS = 5000;

/** "Clocked in at 9:02 AM" / "Clocked out at 5:30 PM. Worked 7 h 30 min." */
export function kioskDoneText(
  kind: 'in' | 'out',
  timeText: string,
  workedMinutes?: number | null,
): string {
  const at = timeText ? ` at ${timeText}` : '';
  if (kind === 'in') return `Clocked in${at}`;
  return workedMinutes != null
    ? `Clocked out${at}. Worked ${formatMinutes(workedMinutes)}.`
    : `Clocked out${at}`;
}

/** Search on the name tiles: every typed word must start a word of the name. */
export function matchesSearch(name: string, query: string): boolean {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  if (words.length === 0) return true;
  const parts = name.toLowerCase().split(/\s+/);
  return words.every((w) => parts.some((p) => p.startsWith(w)));
}

// ---- Kiosk device cookie ----------------------------------------------------------------------

export const KIOSK_COOKIE = 'rr_kiosk';
export const KIOSK_COOKIE_MAX_AGE_SECONDS = 400 * 24 * 60 * 60;

/** httpOnly, Secure (in production), SameSite=Strict, only sent under /kiosk, 400 days. */
export function kioskCookieOptions(isProduction: boolean = process.env.NODE_ENV === 'production') {
  return {
    httpOnly: true,
    secure: isProduction,
    sameSite: 'strict' as const,
    path: '/kiosk',
    maxAge: KIOSK_COOKIE_MAX_AGE_SECONDS,
  };
}

/** A person's name from the summary rows (preferred name instead of the first name when set). */
export function personLabel(p: {
  first_name: string | null;
  last_name: string | null;
  preferred_name: string | null;
}): string {
  const first = p.preferred_name?.trim() ? p.preferred_name.trim() : (p.first_name ?? '');
  return `${first} ${p.last_name ?? ''}`.trim() || 'A team member';
}
