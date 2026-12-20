// The calendar feed (/feeds/<token>.ics) as iCalendar text (RFC 5545). Pure: unit tested.
// Only the public answer goes in: the location name, space names, times and the public name or
// "Booked". Every time is UTC ("Z"), every UID is the database's opaque uid (stable for a booking,
// it does not give its id away), DTSTAMP is when the answer was made. Text is escaped (3.3.11) and
// lines are folded at 75 octets without splitting a character (3.1), with CRLF line ends.
import type { PublicSchedule } from './public-links';

const CRLF = '\r\n';
const MAX_OCTETS = 75;

/** TEXT value escaping: backslash, semicolon, comma and line breaks. Control characters dropped. */
export function escapeIcsText(value: string): string {
  return (
    value
      .replace(/\\/g, '\\\\')
      .replace(/;/g, '\\;')
      .replace(/,/g, '\\,')
      .replace(/\r\n|\r|\n/g, '\\n')
      // Other control characters are not allowed in a TEXT value (RFC 5545 3.3.11).
      .replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, '')
  );
}

/** Folds one content line: at most 75 octets per line, continuation lines start with a space. */
export function foldIcsLine(line: string): string {
  const encoder = new TextEncoder();
  const parts: string[] = [];
  let current = '';
  let octets = 0;
  let limit = MAX_OCTETS;
  for (const ch of line) {
    const size = encoder.encode(ch).length;
    if (octets + size > limit) {
      parts.push(current);
      current = '';
      octets = 0;
      limit = MAX_OCTETS - 1; // the leading space of a continuation line counts
    }
    current += ch;
    octets += size;
  }
  parts.push(current);
  return parts.join(`${CRLF} `);
}

/** An instant as an iCalendar UTC DATE-TIME: 20261221T230000Z. */
export function icsUtc(iso: string): string {
  const ms = Date.parse(iso);
  if (Number.isNaN(ms)) throw new Error('invalid time');
  return new Date(ms)
    .toISOString()
    .replace(/\.\d{3}Z$/, 'Z')
    .replace(/[-:]/g, '');
}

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
  return lines.map(foldIcsLine).join(CRLF) + CRLF;
}
