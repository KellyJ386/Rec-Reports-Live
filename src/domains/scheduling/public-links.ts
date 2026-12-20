// Public views of a location's facility schedule (Phase 8, migration 20261225000100): the schedule
// link (/p/schedule/<token>), the calendar feed (/feeds/<token>.ics) and the lobby display board
// (/board/<token>). Pure: schemas, the shape of the anon answer, grouping and URLs. Unit tested.
//
// What a visitor may see is decided by public.public_facility_schedule in the database: the
// location name and time zone, active space names, and per confirmed booking an opaque uid, the
// space, the start and end and the public name or "Booked" (and, for a space held by its booked
// parent, the parent space's name: ADR-0006). Never a private title, a contact, a kind or an id. The answer schema below strips any other key, so a page can only ever render
// those fields even if the database answer grew.
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';
import { looksLikeCardNumber } from './schemas';
import { localDateOf } from './logic';

export const PUBLIC_LINK_KINDS = ['schedule', 'feed', 'board'] as const;
export type PublicLinkKind = (typeof PUBLIC_LINK_KINDS)[number];

export const MAX_PUBLIC_TITLE = 80;
export const MIN_DAYS_AHEAD = 1;
export const MAX_DAYS_AHEAD = 31;
export const DEFAULT_DAYS_AHEAD = 14;
/** The board's window (fixed in the database): today and the next 6 days. */
export const BOARD_DAYS = 7;
/** How often a display board reloads itself, in seconds. */
export const BOARD_REFRESH_SECONDS = 60;
/** A shown booking that has no public name (or whose link hides public names). */
export const BOOKED = 'Booked';

/** A link token: 43 characters of base64url (32 random bytes). Only its SHA-256 is stored. */
export const TOKEN_PATTERN = /^[A-Za-z0-9_-]{43}$/;
export function isTokenShape(value: string): boolean {
  return TOKEN_PATTERN.test(value);
}

const ID = z.guid('Reload the page and try again');
export const publicLinkKindSchema = z.enum(PUBLIC_LINK_KINDS, 'Choose a kind of public link');

export function publicLinkKindLabel(kind: PublicLinkKind): string {
  switch (kind) {
    case 'schedule':
      return 'Schedule link';
    case 'feed':
      return 'Calendar feed';
    case 'board':
      return 'Display board';
  }
}

/**
 * A public name: blank means none (the booking shows as "Booked"); otherwise 1 to 80 characters
 * and no card or account number. Mirrors private.valid_public_title.
 */
export const publicTitleSchema = z
  .string()
  .nullable()
  .transform((v) => {
    const t = btrim(v ?? '');
    return t === '' ? null : t;
  })
  .refine(
    (v) => v === null || charLength(v) <= MAX_PUBLIC_TITLE,
    'A public name has at most 80 characters',
  )
  .refine((v) => v === null || !looksLikeCardNumber(v), 'Do not enter card or account numbers');

export const bookingPublicTitleSchema = z.strictObject({
  booking_id: ID,
  public_title: publicTitleSchema,
});
export type BookingPublicTitle = z.infer<typeof bookingPublicTitleSchema>;

export const seriesPublicTitleSchema = z.strictObject({
  series_id: ID,
  public_title: publicTitleSchema,
});
export type SeriesPublicTitle = z.infer<typeof seriesPublicTitleSchema>;

export const publicLinkTargetSchema = z.strictObject({
  location_id: ID,
  kind: publicLinkKindSchema,
});
export type PublicLinkTarget = z.infer<typeof publicLinkTargetSchema>;

export const publicLinkOptionsSchema = z.strictObject({
  location_id: ID,
  kind: publicLinkKindSchema,
  show_public_titles: z.boolean('Choose whether public names show'),
  days_ahead: z
    .number('Show 1 to 31 days')
    .int('Show 1 to 31 days')
    .min(MIN_DAYS_AHEAD, 'Show 1 to 31 days')
    .max(MAX_DAYS_AHEAD, 'Show 1 to 31 days'),
});
export type PublicLinkOptions = z.infer<typeof publicLinkOptionsSchema>;

// ---- the anon answer ----

const instant = z.string().refine((v) => !Number.isNaN(Date.parse(v)), 'bad time');

export const publicBookingSchema = z.object({
  uid: z.string().regex(/^[0-9a-f]{64}$/),
  space_key: z.number().int().nullable(),
  space: z.string(),
  start_at: instant,
  end_at: instant,
  title: z.string(),
  /**
   * Set only on the row of a space held by its booked parent (schedule and board links, no space
   * filter; ADR-0006): the parent space's name. The booking itself is the parent's row.
   */
  held_by: z.string().nullable().default(null),
});
export type PublicBooking = z.infer<typeof publicBookingSchema>;

export const publicScheduleSchema = z.object({
  location: z.string(),
  time_zone: z.string(),
  kind: publicLinkKindSchema,
  from: instant,
  to: instant,
  generated_at: instant,
  truncated: z.boolean(),
  spaces: z.array(z.object({ key: z.number().int(), name: z.string() })),
  bookings: z.array(publicBookingSchema),
});
export type PublicSchedule = z.infer<typeof publicScheduleSchema>;

/** The database answer as a PublicSchedule (unknown keys dropped), or null when it is not one. */
export function parsePublicSchedule(value: unknown): PublicSchedule | null {
  const parsed = publicScheduleSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}

// ---- URLs ----

/** The public address of a link. `origin` is SITE_URL, never a request header. */
export function publicLinkUrl(
  origin: string,
  kind: PublicLinkKind,
  token: string,
  spaceId?: string | null,
): string {
  const base = origin.replace(/\/+$/, '');
  switch (kind) {
    case 'schedule':
      return `${base}/p/schedule/${token}`;
    case 'board':
      return `${base}/board/${token}`;
    case 'feed':
      return `${base}/feeds/${token}.ics${spaceId ? `?space=${spaceId}` : ''}`;
  }
}

/** The token of a feed file name "<token>.ics", or null. */
export function feedTokenOf(file: string): string | null {
  const m = /^([A-Za-z0-9_-]{43})\.ics$/.exec(file);
  return m ? (m[1] ?? null) : null;
}

// ---- grouping ----

/** A booking on the schedule link, with the spaces it also holds (a gym booking holds its courts). */
export type PublicDayBooking = PublicBooking & { holds: string[] };
export type PublicDay = { date: string; bookings: PublicDayBooking[] };

/** The text a held space shows on the board: "In use (Full gym)", or the public name and the parent. */
export function heldLabel(b: PublicBooking): string {
  if (!b.held_by) return b.title;
  return b.title === BOOKED ? `In use (${b.held_by})` : `${b.title} (${b.held_by})`;
}

/**
 * Bookings by the local date they start on, in time order (days without bookings left out). The
 * rows of held spaces are not listed on their own: their names go in the `holds` of the parent's
 * booking (same start, end and parent space), so a gym booking reads "Gym (also Court A, Court B)".
 */
export function groupPublicByDay(schedule: PublicSchedule): PublicDay[] {
  const days = new Map<string, PublicDayBooking[]>();
  const own: PublicDayBooking[] = schedule.bookings
    .filter((b) => !b.held_by)
    .map((b) => ({ ...b, holds: [] }));
  for (const h of schedule.bookings) {
    if (!h.held_by) continue;
    const parent = own.find(
      (b) => b.space === h.held_by && b.start_at === h.start_at && b.end_at === h.end_at,
    );
    if (parent) parent.holds.push(h.space);
    else own.push({ ...h, title: heldLabel(h), holds: [] });
  }
  for (const b of own) b.holds.sort((x, y) => x.localeCompare(y));
  const sorted = [...own].sort(
    (a, b) => Date.parse(a.start_at) - Date.parse(b.start_at) || a.space.localeCompare(b.space),
  );
  for (const b of sorted) {
    let date: string;
    try {
      date = localDateOf(Date.parse(b.start_at), schedule.time_zone);
    } catch {
      date = b.start_at.slice(0, 10);
    }
    const list = days.get(date);
    if (list) list.push(b);
    else days.set(date, [b]);
  }
  return [...days.entries()].map(([date, bookings]) => ({ date, bookings }));
}

export type BoardRow = {
  space: string;
  /** The booking on now, if any. */
  now: PublicBooking | null;
  /** The next booking that has not started, if any (within the board's window). */
  next: PublicBooking | null;
  /** The rest of today's bookings after `next`. */
  laterToday: PublicBooking[];
};

/**
 * One row per active space (in the database's order), with what is on now, what is next, and the
 * rest of today. A booking of a space that is not listed (archived since) gets its own row. A space
 * held by its booked parent (ADR-0006) has that booking in its row too (`held_by` set), so it never
 * shows "Free" while the parent is booked; show it with heldLabel.
 */
export function boardRows(schedule: PublicSchedule, nowMs: number): BoardRow[] {
  const zone = schedule.time_zone;
  let today: string;
  try {
    today = localDateOf(nowMs, zone);
  } catch {
    today = new Date(nowMs).toISOString().slice(0, 10);
  }
  const names: string[] = [...schedule.spaces].sort((a, b) => a.key - b.key).map((s) => s.name);
  for (const b of schedule.bookings) if (!names.includes(b.space)) names.push(b.space);
  return names.map((space) => {
    const mine = schedule.bookings
      .filter((b) => b.space === space && Date.parse(b.end_at) > nowMs)
      .sort((a, b) => Date.parse(a.start_at) - Date.parse(b.start_at));
    const now = mine.find((b) => Date.parse(b.start_at) <= nowMs) ?? null;
    const upcoming = mine.filter((b) => Date.parse(b.start_at) > nowMs);
    const next = upcoming[0] ?? null;
    const laterToday = upcoming.slice(1).filter((b) => {
      try {
        return localDateOf(Date.parse(b.start_at), zone) === today;
      } catch {
        return false;
      }
    });
    return { space, now, next, laterToday };
  });
}
