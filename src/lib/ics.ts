// iCalendar text pieces (RFC 5545), shared by the public facility feed (src/domains/scheduling/ics.ts)
// and each person's shift feed (src/domains/staffing/shift-feed.ts). Pure: unit tested through both.
// Text is escaped (3.3.11), lines are folded at 75 octets without splitting a character (3.1).
export const CRLF = '\r\n';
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

/** Content lines as one iCalendar text: folded, CRLF line ends, a CRLF after the last line. */
export function icsText(lines: readonly string[]): string {
  return lines.map(foldIcsLine).join(CRLF) + CRLF;
}
