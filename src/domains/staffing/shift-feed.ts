// A person's own shifts as a calendar feed (Phase 8, migration 20261227000100): the address, the
// shape of the anon answer and the iCalendar text. Pure: unit tested.
//
// What the feed may hold is decided by public.staff_shift_feed in the database: only this person's
// published shifts, each with the position, the area, the location name, the start and the end and
// an opaque uid. Never a note, a coworker, a draft week or an id. The schema strips any other key.
import { z } from 'zod';
import { escapeIcsText, icsText, icsUtc } from '@/lib/ics';

/** A feed token: 43 characters of base64url (32 random bytes). Only its SHA-256 is stored. */
const TOKEN = /^[A-Za-z0-9_-]{43}$/;
export function isShiftFeedToken(value: string): boolean {
  return TOKEN.test(value);
}

/** The feed's address. It holds the token, so it is a secret of that person. */
export function shiftFeedUrl(origin: string, token: string): string {
  return `${origin.replace(/\/+$/, '')}/feeds/shifts/${token}.ics`;
}

/** The token in the last part of the address ("<token>.ics"), or null. */
export function shiftFeedTokenOf(file: string): string | null {
  const m = /^([A-Za-z0-9_-]{43})\.ics$/.exec(file);
  return m?.[1] ?? null;
}

const instant = z.string().refine((v) => !Number.isNaN(Date.parse(v)), 'bad time');

export const shiftFeedSchema = z.object({
  generated_at: instant,
  truncated: z.boolean(),
  shifts: z.array(
    z.object({
      uid: z.string().regex(/^[0-9a-f]{64}$/),
      position: z.string(),
      area: z.string().nullable(),
      location: z.string(),
      start_at: instant,
      end_at: instant,
    }),
  ),
});
export type ShiftFeed = z.infer<typeof shiftFeedSchema>;

export function parseShiftFeed(value: unknown): ShiftFeed | null {
  const parsed = shiftFeedSchema.safeParse(value);
  return parsed.success ? parsed.data : null;
}

/** The whole feed. A shift that was moved keeps its uid, so a calendar app moves it too. */
export function buildShiftIcs(feed: ShiftFeed): string {
  const stamp = icsUtc(feed.generated_at);
  const lines: string[] = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//Rec Reports//My shifts//EN',
    'CALSCALE:GREGORIAN',
    'METHOD:PUBLISH',
    'X-WR-CALNAME:My shifts',
    'REFRESH-INTERVAL;VALUE=DURATION:PT1H',
    'X-PUBLISHED-TTL:PT1H',
  ];
  const sorted = [...feed.shifts].sort(
    (a, b) => Date.parse(a.start_at) - Date.parse(b.start_at) || a.uid.localeCompare(b.uid),
  );
  for (const s of sorted) {
    lines.push(
      'BEGIN:VEVENT',
      `UID:${s.uid}@rec-reports`,
      `DTSTAMP:${stamp}`,
      `DTSTART:${icsUtc(s.start_at)}`,
      `DTEND:${icsUtc(s.end_at)}`,
      `SUMMARY:${escapeIcsText(`Shift: ${s.position}`)}`,
      `LOCATION:${escapeIcsText(s.area ? `${s.area}, ${s.location}` : s.location)}`,
      'STATUS:CONFIRMED',
      'TRANSP:OPAQUE',
      'END:VEVENT',
    );
  }
  lines.push('END:VCALENDAR');
  return icsText(lines);
}
