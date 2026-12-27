// The calendar feed (/feeds/<token>.ics) as iCalendar text (RFC 5545). Pure: unit tested.
// Only the public answer goes in: the location name, space names, times and the public name or
// "Booked". Every time is UTC ("Z"), every UID is the database's opaque uid (stable for a booking,
// it does not give its id away), DTSTAMP is when the answer was made. Text is escaped (3.3.11) and
// lines are folded at 75 octets without splitting a character (3.1), with CRLF line ends.
import type { PublicSchedule } from './public-links';

import { escapeIcsText, icsText, icsUtc } from '@/lib/ics';

export { escapeIcsText, foldIcsLine, icsUtc } from '@/lib/ics';

/** The whole feed. */
export function buildIcs(schedule: PublicSchedule): string {
  const stamp = icsUtc(schedule.generated_at);
  const lines: string[] = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//Rec Reports//Facility schedule//EN',
    'CALSCALE:GREGORIAN',
    'METHOD:PUBLISH',
    `X-WR-CALNAME:${escapeIcsText(schedule.location)}`,
    `X-WR-TIMEZONE:${escapeIcsText(schedule.time_zone)}`,
    'REFRESH-INTERVAL;VALUE=DURATION:PT1H',
    'X-PUBLISHED-TTL:PT1H',
  ];
  // One event per booking: a held space's row (never in a feed answer today) is left out.
  const sorted = schedule.bookings
    .filter((b) => !b.held_by)
    .sort((a, b) => Date.parse(a.start_at) - Date.parse(b.start_at) || a.uid.localeCompare(b.uid));
  for (const b of sorted) {
    lines.push(
      'BEGIN:VEVENT',
      `UID:${b.uid}@rec-reports`,
      `DTSTAMP:${stamp}`,
      `DTSTART:${icsUtc(b.start_at)}`,
      `DTEND:${icsUtc(b.end_at)}`,
      `SUMMARY:${escapeIcsText(b.title)}`,
      `LOCATION:${escapeIcsText(b.space)}`,
      'STATUS:CONFIRMED',
      'TRANSP:OPAQUE',
      'END:VEVENT',
    );
  }
  lines.push('END:VCALENDAR');
  return icsText(lines);
}
