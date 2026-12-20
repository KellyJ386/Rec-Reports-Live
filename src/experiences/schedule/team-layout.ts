// Pure layout of the team schedule (/app/schedule/team): who works at one location on a day (a
// bar per shift across the local day) or across a week (a row per person, a cell per day). It
// takes shifts that the page already filtered to published schedules and scheduled shifts. No
// database access and no server imports, so it is unit tested directly.
import { addDays, zonedLocalToUtc } from '@/lib/time';

export type TeamShift = {
  id: string;
  starts_at: string;
  ends_at: string;
  assigned_person_id: string | null;
  position_id: string;
};

/** Local midnight to local midnight, as UTC ISO strings (23 or 25 hours on a clock-change day). */
export function teamDayBounds(
  date: string,
  timeZone: string,
): { start: string; end: string } | null {
  const next = addDays(date, 1);
  if (!next || !/^\d{4}-\d{2}-\d{2}$/.test(date)) return null;
  const start = zonedLocalToUtc(`${date}T00:00`, timeZone);
  const end = zonedLocalToUtc(`${next}T00:00`, timeZone);
  return start && end && Date.parse(end) > Date.parse(start) ? { start, end } : null;
}

export type TeamDayRow<S> = {
  shift: S;
  /** Where the bar starts and how wide it is, in percent of the local day. */
  leftPct: number;
  widthPct: number;
  /** The shift began the day before or runs into the next day. */
  fromBefore: boolean;
  intoAfter: boolean;
};

/** Shifts that overlap the day, by start time, each clipped to the day. */
export function teamDay<S extends TeamShift>(
  shifts: readonly S[],
  bounds: { start: string; end: string },
): TeamDayRow<S>[] {
  const s0 = Date.parse(bounds.start);
  const e0 = Date.parse(bounds.end);
  const len = e0 - s0;
  if (!(len > 0)) return [];
  const rows: TeamDayRow<S>[] = [];
  for (const shift of shifts) {
    const s = Date.parse(shift.starts_at);
    const e = Date.parse(shift.ends_at);
    if (Number.isNaN(s) || Number.isNaN(e) || e <= s0 || s >= e0 || e <= s) continue;
    const a = Math.max(s, s0);
    const b = Math.min(e, e0);
    rows.push({
      shift,
      leftPct: ((a - s0) / len) * 100,
      widthPct: Math.max(1, ((b - a) / len) * 100),
      fromBefore: s < s0,
      intoAfter: e > e0,
    });
  }
  const seen = new Set<string>();
  return rows
    .filter((r) => (seen.has(r.shift.id) ? false : (seen.add(r.shift.id), true)))
    .sort(
      (x, y) =>
        Date.parse(x.shift.starts_at) - Date.parse(y.shift.starts_at) ||
        x.shift.id.localeCompare(y.shift.id),
    );
}

export type TeamWeekRow<S> = {
  /** Null for the open shifts (nobody on them yet). */
  personId: string | null;
  name: string;
  /** The person's shifts by the local date they start on, one list per date given. */
  days: S[][];
  count: number;
};

/** The local date of an instant in a zone, or '' (no domain import: plain Intl). */
function localDate(iso: string, timeZone: string): string {
  try {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    }).formatToParts(new Date(iso));
    const get = (t: string) => parts.find((p) => p.type === t)?.value ?? '';
    return `${get('year')}-${get('month')}-${get('day')}`;
  } catch {
    return '';
  }
}

/**
 * A row per person working in the week (by name, then id), and one "Open" row last for shifts
 * nobody holds yet. A shift counts on the local day it starts. Shifts outside the dates are left
 * out.
 */
export function teamWeek<S extends TeamShift>(
  shifts: readonly S[],
  dates: readonly string[],
  timeZone: string,
  nameOf: (personId: string) => string,
): TeamWeekRow<S>[] {
  const index = new Map(dates.map((d, i) => [d, i]));
  const rows = new Map<string, TeamWeekRow<S>>();
  const sorted = [...shifts].sort(
    (a, b) => Date.parse(a.starts_at) - Date.parse(b.starts_at) || a.id.localeCompare(b.id),
  );
  for (const s of sorted) {
    const at = index.get(localDate(s.starts_at, timeZone));
    if (at === undefined) continue;
    const key = s.assigned_person_id ?? '';
    let row = rows.get(key);
    if (!row) {
      row = {
        personId: s.assigned_person_id,
        name: s.assigned_person_id ? nameOf(s.assigned_person_id) : 'Open',
        days: dates.map(() => []),
        count: 0,
      };
      rows.set(key, row);
    }
    row.days[at]?.push(s);
    row.count += 1;
  }
  return [...rows.values()].sort((a, b) => {
    if ((a.personId === null) !== (b.personId === null)) return a.personId === null ? 1 : -1;
    return a.name.localeCompare(b.name) || (a.personId ?? '').localeCompare(b.personId ?? '');
  });
}

/** Hour marks for the day bar: one per local hour, labelled every `every` hours. */
export function teamHourMarks(
  bounds: { start: string; end: string },
  timeZone: string,
  every = 6,
): { label: string; leftPct: number }[] {
  const s = Date.parse(bounds.start);
  const e = Date.parse(bounds.end);
  if (!(e > s)) return [];
  let fmt: Intl.DateTimeFormat;
  try {
    fmt = new Intl.DateTimeFormat('en-US', { timeZone, hour: 'numeric' });
  } catch {
    return [];
  }
  const marks: { label: string; leftPct: number }[] = [];
  let i = 0;
  for (let ms = s; ms < e; ms += 3_600_000, i++) {
    if (i % every === 0)
      marks.push({ label: fmt.format(new Date(ms)), leftPct: ((ms - s) / (e - s)) * 100 });
  }
  return marks;
}
