// Pure logic for the scheduling domain: local dates and day bounds, plain time text, the day view
// layout (spaces as columns, bookings as blocks), the week list and the sentences about a series.
// No database access and no server imports, so it is unit tested directly. Every time is shown in
// the time zone of the location.
import { addDays, zonedLocalToUtc } from '@/lib/time';
import { BOOKING_KINDS, type BookingKind } from './schemas';

const KIND_LABELS: Readonly<Record<BookingKind, string>> = {
  practice: 'Practice',
  game: 'Game',
  rental: 'Rental',
  program: 'Program',
  event: 'Event',
  maintenance: 'Maintenance',
  other: 'Other',
};

export const BOOKING_KIND_OPTIONS = BOOKING_KINDS.map((value) => ({
  value,
  label: KIND_LABELS[value],
}));

export function isBookingKind(value: string): value is BookingKind {
  return (BOOKING_KINDS as readonly string[]).includes(value);
}

export function kindLabel(value: string): string {
  return isBookingKind(value) ? KIND_LABELS[value] : value;
}

export function anchorLabel(anchor: string): string {
  return anchor === 'before_start' ? 'before the start' : 'after the end';
}

// ---- local dates ----

const DATE_ONLY = /^\d{4}-\d{2}-\d{2}$/;

/** A YYYY-MM-DD search param that is a real calendar date, else null. */
export function parseDateParam(value: string | undefined): string | null {
  if (!value || !DATE_ONLY.test(value)) return null;
  const ms = Date.parse(`${value}T00:00:00Z`);
  if (Number.isNaN(ms) || new Date(ms).toISOString().slice(0, 10) !== value) return null;
  return value;
}

/** The local calendar date (YYYY-MM-DD) of an instant in a time zone. */
export function localDateOf(ms: number, timeZone: string): string {
  try {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    }).formatToParts(new Date(ms));
    const get = (type: string) => parts.find((p) => p.type === type)?.value ?? '';
    return `${get('year')}-${get('month')}-${get('day')}`;
  } catch {
    return new Date(ms).toISOString().slice(0, 10);
  }
}

/** The start (inclusive) and end (exclusive) of a local date, as UTC ISO strings. A day may last 23 or 25 hours. */
export function localDayBounds(
  date: string,
  timeZone: string,
): { start: string; end: string } | null {
  const next = addDays(date, 1);
  if (!next) return null;
  const start = zonedLocalToUtc(`${date}T00:00`, timeZone);
  const end = zonedLocalToUtc(`${next}T00:00`, timeZone);
  return start && end ? { start, end } : null;
}

/** `count` consecutive local dates from `date`. */
export function dateRun(date: string, count: number): string[] {
  const out: string[] = [];
  for (let i = 0; i < count; i++) {
    const d = addDays(date, i);
    if (!d) break;
    out.push(d);
  }
  return out;
}

/** "Fri Dec 11" for a YYYY-MM-DD date (calendar text, no zone). */
export function formatDateLabel(date: string): string {
  const ms = Date.parse(`${date}T00:00:00Z`);
  if (Number.isNaN(ms)) return date;
  return new Intl.DateTimeFormat('en-US', {
    timeZone: 'UTC',
    weekday: 'short',
    month: 'short',
    day: 'numeric',
  })
    .format(new Date(ms))
    .replace(',', '');
}

/** "Fri Dec 11, 2026" */
export function formatDateLong(date: string): string {
  const ms = Date.parse(`${date}T00:00:00Z`);
  if (Number.isNaN(ms)) return date;
  return new Intl.DateTimeFormat('en-US', {
    timeZone: 'UTC',
    weekday: 'short',
    month: 'short',
    day: 'numeric',
    year: 'numeric',
  }).format(new Date(ms));
}

function clock(ms: number, timeZone: string): string {
  return new Intl.DateTimeFormat('en-US', {
    timeZone,
    hour: 'numeric',
    minute: '2-digit',
  }).format(new Date(ms));
}

/** "6:00 PM to 7:00 PM" (both on one local day) or with the day names when it crosses midnight. */
export function formatTimeSpan(startIso: string, endIso: string, timeZone: string): string {
  const s = Date.parse(startIso);
  const e = Date.parse(endIso);
  if (Number.isNaN(s) || Number.isNaN(e)) return '';
  try {
    if (localDateOf(s, timeZone) === localDateOf(e, timeZone)) {
      return `${clock(s, timeZone)} to ${clock(e, timeZone)}`;
    }
    return `${formatDateLabel(localDateOf(s, timeZone))}, ${clock(s, timeZone)} to ${formatDateLabel(localDateOf(e, timeZone))}, ${clock(e, timeZone)}`;
  } catch {
    return '';
  }
}

/** "Fri Dec 11, 6:00 PM to 7:00 PM": the day and the time, for lists and notification titles. */
export function formatBookingSpan(startIso: string, endIso: string, timeZone: string): string {
  const s = Date.parse(startIso);
  const e = Date.parse(endIso);
  if (Number.isNaN(s) || Number.isNaN(e)) return '';
  const span = formatTimeSpan(startIso, endIso, timeZone);
  if (span === '') return '';
  const day = localDateOf(s, timeZone);
  return day === localDateOf(e, timeZone) ? `${formatDateLabel(day)}, ${span}` : span;
}

// ---- day view ----

export type SpaceInfo = {
  id: string;
  name: string;
  parent_space_id: string | null;
  sort_order: number;
  archived_at: string | null;
};

export type BookingInfo = {
  id: string;
  space_id: string;
  title: string;
  kind: string;
  start_at: string;
  end_at: string;
  setup_minutes: number;
  cleanup_minutes: number;
  status: string;
  /** 'imported' for a booking read from an outside schedule (read only). */
  source?: string;
  /** An imported booking that overlaps another: kept, flagged, holding no space. */
  import_clash?: boolean;
};

export type DayBlock = {
  /** From an outside schedule. */
  imported: boolean;
  /** Imported and overlapping another booking. */
  clash: boolean;
  bookingId: string;
  title: string;
  kind: string;
  /** True in a sub-space's column: the whole space is booked, so this sub-space is held too. */
  held: boolean;
  startAt: string;
  endAt: string;
  /** Percent of the day from the top, for the booking itself. */
  topPct: number;
  heightPct: number;
  /** The same for the whole hold (setup and cleanup included). */
  holdTopPct: number;
  holdHeightPct: number;
};

export type DayColumn = {
  spaceId: string;
  name: string;
  /** 0 for a top-level space, 1 for a sub-space (shown right after its parent). */
  depth: 0 | 1;
  parentName: string | null;
  blocks: DayBlock[];
};

export type HourMark = { label: string; topPct: number };

export type DayLayout = { columns: DayColumn[]; hours: HourMark[] };

const MIN_HEIGHT_PCT = 2.5;

const bySortThenName = (a: SpaceInfo, b: SpaceInfo) =>
  a.sort_order - b.sort_order || a.name.localeCompare(b.name) || a.id.localeCompare(b.id);

/** Active spaces in display order: each top-level space, then its sub-spaces. */
export function orderSpaces(spaces: readonly SpaceInfo[]): { space: SpaceInfo; depth: 0 | 1 }[] {
  const active = spaces.filter((s) => s.archived_at === null);
  const ids = new Set(active.map((s) => s.id));
  const tops = active
    .filter((s) => s.parent_space_id === null || !ids.has(s.parent_space_id))
    .sort(bySortThenName);
  const out: { space: SpaceInfo; depth: 0 | 1 }[] = [];
  for (const top of tops) {
    out.push({ space: top, depth: 0 });
    for (const child of active.filter((c) => c.parent_space_id === top.id).sort(bySortThenName)) {
      out.push({ space: child, depth: 1 });
    }
  }
  return out;
}

/**
 * The day view: one column per active space (a sub-space right after its parent), one block per
 * confirmed booking that touches the day. A booking of a parent space also shows, lightly, in each
 * of its sub-spaces' columns (ADR-0006: the whole space holds its parts). Positions are percents
 * of the real length of the local day, so a 23 or 25 hour day lines up.
 */
export function layoutDay(
  spaces: readonly SpaceInfo[],
  bookings: readonly BookingInfo[],
  bounds: { start: string; end: string },
  timeZone: string,
): DayLayout {
  const dayStart = Date.parse(bounds.start);
  const dayEnd = Date.parse(bounds.end);
  const length = dayEnd - dayStart;
  if (!(length > 0)) return { columns: [], hours: [] };
  const pct = (ms: number) =>
    ((Math.min(Math.max(ms, dayStart), dayEnd) - dayStart) / length) * 100;

  const ordered = orderSpaces(spaces);
  const nameById = new Map(spaces.map((s) => [s.id, s.name]));
  const parentOf = new Map(spaces.map((s) => [s.id, s.parent_space_id]));

  const blockFor = (b: BookingInfo, held: boolean): DayBlock | null => {
    const s = Date.parse(b.start_at);
    const e = Date.parse(b.end_at);
    if (Number.isNaN(s) || Number.isNaN(e)) return null;
    const holdStart = s - b.setup_minutes * 60_000;
    const holdEnd = e + b.cleanup_minutes * 60_000;
    if (holdEnd <= dayStart || holdStart >= dayEnd) return null;
    const top = pct(s);
    const hold = pct(holdStart);
    return {
      bookingId: b.id,
      title: b.title,
      kind: b.kind,
      imported: b.source === 'imported',
      clash: b.import_clash === true,
      held,
      startAt: b.start_at,
      endAt: b.end_at,
      topPct: top,
      heightPct: Math.max(MIN_HEIGHT_PCT, pct(e) - top),
      holdTopPct: hold,
      holdHeightPct: Math.max(MIN_HEIGHT_PCT, pct(holdEnd) - hold),
    };
  };

  const confirmed = bookings.filter((b) => b.status === 'confirmed');
  const columns: DayColumn[] = ordered.map(({ space, depth }) => {
    const blocks: DayBlock[] = [];
    for (const b of confirmed) {
      const own = b.space_id === space.id;
      const viaParent = !own && parentOf.get(space.id) === b.space_id;
      if (!own && !viaParent) continue;
      const block = blockFor(b, viaParent);
      if (block) blocks.push(block);
    }
    blocks.sort((a, b) => a.holdTopPct - b.holdTopPct || a.bookingId.localeCompare(b.bookingId));
    const parentId = space.parent_space_id;
    return {
      spaceId: space.id,
      name: space.name,
      depth,
      parentName: depth === 1 && parentId ? (nameById.get(parentId) ?? null) : null,
      blocks,
    };
  });

  return { columns, hours: hourMarks(dayStart, dayEnd, timeZone) };
}

/** One mark per local hour of the day ("6 AM"), positioned in percent. */
export function hourMarks(dayStart: number, dayEnd: number, timeZone: string): HourMark[] {
  const marks: HourMark[] = [];
  const length = dayEnd - dayStart;
  if (!(length > 0)) return marks;
  let formatter: Intl.DateTimeFormat;
  try {
    formatter = new Intl.DateTimeFormat('en-US', { timeZone, hour: 'numeric' });
  } catch {
    return marks;
  }
  for (let ms = dayStart; ms < dayEnd; ms += 3_600_000) {
    marks.push({ label: formatter.format(new Date(ms)), topPct: ((ms - dayStart) / length) * 100 });
  }
  return marks;
}

// ---- week list ----

export type DayGroup<B> = { date: string; bookings: B[] };

/** Bookings grouped by the local date they start on, for the dates given (empty days kept), in time order. */
export function groupByLocalDay<B extends { start_at: string }>(
  dates: readonly string[],
  bookings: readonly B[],
  timeZone: string,
): DayGroup<B>[] {
  const groups = new Map<string, B[]>(dates.map((d) => [d, []]));
  for (const b of [...bookings].sort((x, y) => Date.parse(x.start_at) - Date.parse(y.start_at))) {
    const date = localDateOf(Date.parse(b.start_at), timeZone);
    groups.get(date)?.push(b);
  }
  return dates.map((date) => ({ date, bookings: groups.get(date) ?? [] }));
}

// ---- series ----

/** "Dec 14, Dec 21 and 3 more" */
export function formatDateList(dates: readonly string[], max = 10): string {
  const shown = dates.slice(0, max).map(formatDateLabel);
  const more = dates.length - shown.length;
  return more > 0 ? `${shown.join(', ')} and ${more} more` : shown.join(', ');
}

export type SeriesOutcome = {
  series_id: string | null;
  booking_count: number;
  clash_dates: readonly string[];
  closed_dates: readonly string[];
  /** Dates whose local start time a clock change skips or repeats: never booked, book them by hand. */
  dst_dates: readonly string[];
};

/**
 * What to tell the person after create_booking_series. `written` is false when nothing was booked
 * (all or nothing, with a clash or a closed date; or skip mode with no date left).
 */
export function describeSeriesOutcome(
  outcome: SeriesOutcome,
  skipConflicts: boolean,
): { written: boolean; message: string } {
  const clashes = outcome.clash_dates.length;
  const closed = outcome.closed_dates.length;
  const dst = outcome.dst_dates.length;
  const dstText = `Clock change, book these by hand: ${formatDateList(outcome.dst_dates)}.`;
  if (outcome.series_id === null) {
    const parts: string[] = [];
    if (clashes > 0) parts.push(`Already booked on: ${formatDateList(outcome.clash_dates)}.`);
    if (closed > 0) {
      parts.push(`Closed or outside opening hours on: ${formatDateList(outcome.closed_dates)}.`);
    }
    const hint =
      skipConflicts || clashes + closed === 0
        ? ''
        : ' Tick "Skip dates that clash" to book the other dates.';
    if (dst > 0) parts.push(dstText);
    return {
      written: false,
      message:
        parts.length > 0
          ? `Nothing was booked. ${parts.join(' ')}${hint}`
          : 'Nothing was booked. No dates were left.',
    };
  }
  const parts = [
    `Booked ${outcome.booking_count} ${outcome.booking_count === 1 ? 'time' : 'times'}.`,
  ];
  if (clashes > 0) parts.push(`Skipped, already booked: ${formatDateList(outcome.clash_dates)}.`);
  if (closed > 0) {
    parts.push(
      `Skipped, closed or outside opening hours: ${formatDateList(outcome.closed_dates)}.`,
    );
  }
  if (dst > 0) parts.push(dstText);
  return { written: true, message: parts.join(' ') };
}
