// Pure helpers for readings: the safe-range test, rounding, the expected times of a reading type
// (the same rule as private.reading_type_slots in 20261225000300_readings_logs.sql, clock-change
// days included), and the plain words the screens and notifications use.
import { addDays } from '@/lib/time';
import { normalizeTime, type ScheduleKind, type StarterKey } from './schemas';

export type Range = { min: number | null; max: number | null };

/** Rounds like Postgres round(numeric, d): half away from zero. */
export function roundTo(value: number, decimals: number): number {
  if (!Number.isFinite(value)) return value;
  const f = 10 ** decimals;
  const scaled = Math.abs(value) * f;
  // A tiny nudge so 2.675 (stored as 2.67499...) rounds the way the database's exact decimal does.
  const rounded = Math.round(scaled + 1e-9) / f;
  return value < 0 ? -rounded : rounded;
}

/** Below the lowest or above the highest safe value. A type with no range is never out. */
export function isOutOfRange(value: number, range: Range): boolean {
  return (range.min !== null && value < range.min) || (range.max !== null && value > range.max);
}

/** The value as the database keeps it (rounded to the type's decimals), checked against the range. */
export function checkValue(
  value: number,
  type: Range & { decimals: number },
): { value: number; outOfRange: boolean } {
  const rounded = roundTo(value, type.decimals);
  return { value: rounded, outOfRange: isOutOfRange(rounded, type) };
}

/** "What was done" is required when the rounded value is out of range. */
export function noteRequired(value: number, type: Range & { decimals: number }): boolean {
  return checkValue(value, type).outOfRange;
}

/** A number as the type shows it: "7.40" for 2 decimals. */
export function valueText(value: number, decimals: number): string {
  return Number.isFinite(value) ? value.toFixed(decimals) : '';
}

/** The safe range in words: "1.0 to 10.0 ppm", "41 °F or less", "135 °F or more", "No range". */
export function rangeText(range: Range, unit: string | null, decimals = 0): string {
  const u = unit && unit.trim() !== '' ? ` ${unit.trim()}` : '';
  const f = (n: number) => valueText(n, decimals);
  if (range.min !== null && range.max !== null) return `${f(range.min)} to ${f(range.max)}${u}`;
  if (range.max !== null) return `${f(range.max)}${u} or less`;
  if (range.min !== null) return `${f(range.min)}${u} or more`;
  return 'No range';
}

const DAY_NAMES = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/** ISO weekdays in words: "Every day", "Mon to Fri", "Mon, Wed, Fri". */
export function daysText(days: readonly number[] | null | undefined): string {
  if (!days || days.length === 0) return '';
  const sorted = [...new Set(days)].filter((d) => d >= 1 && d <= 7).sort((a, b) => a - b);
  if (sorted.length === 7) return 'Every day';
  if (sorted.join(',') === '1,2,3,4,5') return 'Mon to Fri';
  if (sorted.join(',') === '6,7') return 'Sat and Sun';
  return sorted.map((d) => DAY_NAMES[d - 1]).join(', ');
}

export type ScheduleFields = {
  schedule_kind: ScheduleKind | string;
  times: readonly string[] | null;
  every_minutes: number | null;
  window_start: string | null;
  window_end: string | null;
  days_of_week: readonly number[] | null;
};

const hhmm = (t: string) => normalizeTime(t).slice(0, 5);

/** The schedule in words: "08:00, 14:00, Mon to Fri", "Every 2 h, 06:00 to 22:00, Every day". */
export function scheduleText(t: ScheduleFields): string {
  if (t.schedule_kind === 'times' && t.times) {
    return `${[...t.times].map(hhmm).sort().join(', ')}, ${daysText(t.days_of_week)}`;
  }
  if (t.schedule_kind === 'every' && t.every_minutes && t.window_start && t.window_end) {
    const m = t.every_minutes;
    const every =
      m % 60 === 0 ? `${m / 60} h` : m > 60 ? `${Math.floor(m / 60)} h ${m % 60} min` : `${m} min`;
    return `Every ${every}, ${hhmm(t.window_start)} to ${hhmm(t.window_end)}, ${daysText(t.days_of_week)}`;
  }
  return 'No schedule';
}

// ---------------------------------------------------------------------------------------------
// Expected times
// ---------------------------------------------------------------------------------------------

function zoneOffsetMs(utcMs: number, timeZone: string): number {
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone,
    hourCycle: 'h23',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
  }).formatToParts(new Date(utcMs));
  const get = (type: string) => Number(parts.find((p) => p.type === type)?.value);
  return (
    Date.UTC(get('year'), get('month') - 1, get('day'), get('hour'), get('minute'), get('second')) -
    utcMs
  );
}

const DAY_MS = 86400000;

/**
 * A local wall time to an instant the way Postgres reads `timestamp AT TIME ZONE zone`: a time
 * that happens twice (autumn) is the later one (standard time); a time that does not exist
 * (spring) is read with the offset before the change, so it moves forward by the jump.
 */
export function localToInstantMs(date: string, time: string, timeZone: string): number | null {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(date);
  const t = /^(\d{2}):(\d{2})(?::(\d{2}))?$/.exec(time);
  if (!m || !t) return null;
  const naive = Date.UTC(
    Number(m[1]),
    Number(m[2]) - 1,
    Number(m[3]),
    Number(t[1]),
    Number(t[2]),
    Number(t[3] ?? '0'),
  );
  // No 2026-13-01 or 25:00: a date or time that does not exist is not read as the next one.
  const back = new Date(naive).toISOString();
  if (back.slice(0, 10) !== date || Number(t[1]) > 23 || Number(t[2]) > 59) return null;
  try {
    const before = zoneOffsetMs(naive - DAY_MS, timeZone);
    const after = zoneOffsetMs(naive + DAY_MS, timeZone);
    const valid = [...new Set([before, after])]
      .map((o) => naive - o)
      .filter((c) => naive - zoneOffsetMs(c, timeZone) === c);
    if (valid.length > 0) return Math.max(...valid);
    return naive - before;
  } catch {
    return null;
  }
}

/** The ISO weekday (1 Monday .. 7 Sunday) of a 'YYYY-MM-DD' date. */
function isoDow(date: string): number {
  const d = new Date(`${date}T12:00:00Z`).getUTCDay();
  return d === 0 ? 7 : d;
}

function localDate(ms: number, timeZone: string): string | null {
  try {
    const parts = new Intl.DateTimeFormat('en-CA', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    }).formatToParts(new Date(ms));
    const get = (k: string) => parts.find((p) => p.type === k)?.value ?? '';
    const text = `${get('year')}-${get('month')}-${get('day')}`;
    return /^\d{4}-\d{2}-\d{2}$/.test(text) ? text : null;
  } catch {
    return null;
  }
}

function minutesOf(time: string): number {
  const [h, mi] = normalizeTime(time).split(':').map(Number) as [number, number];
  return h * 60 + mi;
}

function timeOfMinutes(m: number): string {
  return `${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;
}

/** The local times of day a schedule expects on one of its days. */
export function timesOfDay(t: ScheduleFields): string[] {
  if (t.schedule_kind === 'times') return (t.times ?? []).map(hhmm);
  if (t.schedule_kind === 'every' && t.every_minutes && t.window_start && t.window_end) {
    const out: string[] = [];
    const end = minutesOf(t.window_end);
    for (let m = minutesOf(t.window_start); m <= end; m += t.every_minutes)
      out.push(timeOfMinutes(m));
    return out;
  }
  return [];
}

/**
 * The expected times (UTC ms) of a reading type in [fromMs, toMs), oldest first, each instant
 * once. Mirrors private.reading_type_slots: on each local date on one of its weekdays, each time
 * of day, read as localToInstantMs reads it. Nothing for 'none'. Closures and opening hours are
 * left to the database.
 */
export function expectedSlots(
  t: ScheduleFields,
  timeZone: string,
  fromMs: number,
  toMs: number,
): number[] {
  if (t.schedule_kind === 'none' || !t.days_of_week || toMs <= fromMs) return [];
  const first = localDate(fromMs, timeZone);
  const last = localDate(toMs, timeZone);
  if (!first || !last) return [];
  const times = timesOfDay(t);
  const out = new Set<number>();
  let d: string | null = addDays(first, -1);
  const stop = addDays(last, 1);
  // Bounded: the caller's range (the screens ask for a day or two).
  for (let guard = 0; d && stop && d <= stop && guard < 400; guard++) {
    if (t.days_of_week.includes(isoDow(d))) {
      for (const tm of times) {
        const at = localToInstantMs(d, tm, timeZone);
        if (at !== null && at >= fromMs && at < toMs) out.add(at);
      }
    }
    d = addDays(d, 1);
  }
  return [...out].sort((a, b) => a - b);
}

/** Is a slot covered: a reading taken within `graceMinutes` of it, either side? */
export function slotCovered(
  slotMs: number,
  graceMinutes: number,
  takenAtMs: readonly number[],
): boolean {
  const g = graceMinutes * 60000;
  return takenAtMs.some((t) => t >= slotMs - g && t <= slotMs + g);
}

/** A day and a clock time in a zone: "Wed, Jun 10, 9:05 AM" (empty when it cannot be shown). */
export function whenText(iso: string | null, timeZone: string): string {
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
    return '';
  }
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

/** The local date ('YYYY-MM-DD') of an instant at a location. */
export function localDateOf(ms: number, timeZone: string): string | null {
  return Number.isFinite(ms) ? localDate(ms, timeZone) : null;
}

/** Times typed as "08:00, 14:00" (commas, spaces or new lines) to a list; blank gives []. */
export function parseTimesText(text: string): string[] {
  return (
    text
      .split(/[\s,;]+/)
      .map((p) => p.trim())
      .filter((p) => p !== '')
      // "8:00" is 08:00; anything else is left as typed for the schema to refuse.
      .map((p) => (/^\d:\d{2}$/.test(p) ? `0${p}` : p))
  );
}

/** A number typed in a form ("7.4", "-2", " 41 "); null for blank, NaN for junk. */
export function parseNumber(text: string | null | undefined): number | null {
  const v = (text ?? '').trim().replace(',', '.');
  if (v === '') return null;
  return /^-?\d+(\.\d+)?$/.test(v) ? Number(v) : Number.NaN;
}

/** The starter readings as the admin screen lists them: the database name and its safe range. */
export const STARTER_LABELS: Record<StarterKey, string> = {
  pool_free_chlorine: 'Pool free chlorine (1.0 to 10.0 ppm)',
  pool_combined_chlorine: 'Pool combined chlorine (0.4 ppm or less)',
  pool_ph: 'Pool pH (7.0 to 7.8)',
  pool_total_alkalinity: 'Pool total alkalinity (60 to 180 ppm)',
  pool_water_temperature: 'Pool water temperature (104 °F or less)',
  food_cooler: 'Walk-in cooler (41 °F or less)',
  food_freezer: 'Freezer (0 °F or less)',
  food_hot_holding: 'Hot holding (135 °F or more)',
};
