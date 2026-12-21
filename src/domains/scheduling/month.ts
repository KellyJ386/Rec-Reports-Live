// Pure logic for the month view of the facility schedule: the grid of whole weeks around a month
// (the first week may start in the month before, the last may end in the month after), the range
// of time to load for it in the location's time zone, and each day's count and first few titles.
// No database access and no server imports, so it is unit tested directly. A booking counts on
// the local date it starts on, like the week list.
import { addDays } from '@/lib/time';
import { localDateOf, localDayBounds, parseDateParam } from './logic';

export type MonthCell = {
  date: string;
  /** False for the days of the month before or after that fill the first and last week. */
  inMonth: boolean;
};

export type MonthGrid = {
  /** The first day of the month (YYYY-MM-01). */
  month: string;
  /** Whole weeks, seven cells each, starting on `weekStartsOn`. */
  weeks: MonthCell[][];
};

/** The first day of the month of a YYYY-MM-DD date, or null. */
export function monthStartOf(date: string): string | null {
  const valid = parseDateParam(date);
  return valid ? `${valid.slice(0, 7)}-01` : null;
}

/** The first day of the month `count` months away (calendar arithmetic, no zone). */
export function addMonths(date: string, count: number): string | null {
  const start = monthStartOf(date);
  if (!start || !Number.isInteger(count)) return null;
  const y = Number(start.slice(0, 4));
  const m = Number(start.slice(5, 7)) - 1 + count;
  const d = new Date(Date.UTC(y, m, 1));
  if (Number.isNaN(d.getTime())) return null;
  return d.toISOString().slice(0, 10);
}

/** 0 = Sunday ... 6 = Saturday for a calendar date (no zone). */
function weekdayOf(date: string): number {
  return new Date(`${date}T00:00:00Z`).getUTCDay();
}

/**
 * The weeks to draw for the month of `date`: from the week day `weekStartsOn` (0 = Sunday, as in
 * organization_settings.week_starts_on) on or before the 1st, to the end of the week holding the
 * last day. Four to six weeks. Null for a bad date.
 */
export function monthGrid(date: string, weekStartsOn: number): MonthGrid | null {
  const month = monthStartOf(date);
  const nextMonth = month ? addMonths(month, 1) : null;
  if (!month || !nextMonth) return null;
  const start =
    Number.isInteger(weekStartsOn) && weekStartsOn >= 0 && weekStartsOn <= 6 ? weekStartsOn : 0;
  const back = (weekdayOf(month) - start + 7) % 7;
  const first = addDays(month, -back);
  if (!first) return null;
  const prefix = month.slice(0, 7);
  const weeks: MonthCell[][] = [];
  let day = first;
  while (weeks.length < 6) {
    const week: MonthCell[] = [];
    for (let i = 0; i < 7; i++) {
      week.push({ date: day, inMonth: day.startsWith(prefix) });
      day = addDays(day, 1) ?? day;
    }
    weeks.push(week);
    if (day >= nextMonth) break;
  }
  return { month, weeks };
}

/** Every date of the grid, in order. */
export function gridDates(grid: MonthGrid): string[] {
  return grid.weeks.flat().map((c) => c.date);
}

/**
 * The time to load for the grid: local midnight of the first cell to local midnight after the
 * last, in the location's time zone (so a clock-change day is 23 or 25 hours long). Null when the
 * zone or the dates are bad.
 */
export function monthBounds(
  grid: MonthGrid,
  timeZone: string,
): { start: string; end: string } | null {
  const dates = gridDates(grid);
  const first = dates[0];
  const last = dates[dates.length - 1];
  if (!first || !last) return null;
  const a = localDayBounds(first, timeZone);
  const b = localDayBounds(last, timeZone);
  return a && b ? { start: a.start, end: b.end } : null;
}

export type MonthDay<B> = MonthCell & {
  /** Every booking that starts on this local date. */
  count: number;
  /** The first few, in time order. */
  first: B[];
  /** How many are not in `first`. */
  more: number;
};

/**
 * The grid with each day's confirmed bookings (by the local date they start on), in time order:
 * a count and the first `perDay`. Bookings outside the grid are left out.
 */
export function layoutMonth<B extends { id: string; start_at: string; status?: string }>(
  grid: MonthGrid,
  bookings: readonly B[],
  timeZone: string,
  perDay = 3,
): MonthDay<B>[][] {
  const byDate = new Map<string, B[]>(gridDates(grid).map((d) => [d, []]));
  const sorted = bookings
    .filter(
      (b) => (b.status ?? 'confirmed') === 'confirmed' && !Number.isNaN(Date.parse(b.start_at)),
    )
    .sort((x, y) => Date.parse(x.start_at) - Date.parse(y.start_at) || x.id.localeCompare(y.id));
  for (const b of sorted) {
    byDate.get(localDateOf(Date.parse(b.start_at), timeZone))?.push(b);
  }
  const keep = Math.max(0, Math.floor(perDay));
  return grid.weeks.map((week) =>
    week.map((cell) => {
      const list = byDate.get(cell.date) ?? [];
      return {
        ...cell,
        count: list.length,
        first: list.slice(0, keep),
        more: Math.max(0, list.length - keep),
      };
    }),
  );
}

/** "December 2026" for the first day of a month (calendar text, no zone). */
export function formatMonthLabel(month: string): string {
  const ms = Date.parse(`${month}T00:00:00Z`);
  if (Number.isNaN(ms)) return month;
  return new Intl.DateTimeFormat('en-US', {
    timeZone: 'UTC',
    month: 'long',
    year: 'numeric',
  }).format(new Date(ms));
}

/** Short weekday names in grid order ("Sun", "Mon", ...), for the header row. */
export function weekdayHeaders(weekStartsOn: number): string[] {
  const names = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
  const start =
    Number.isInteger(weekStartsOn) && weekStartsOn >= 0 && weekStartsOn <= 6 ? weekStartsOn : 0;
  return names.map((_, i) => names[(start + i) % 7] as string);
}
