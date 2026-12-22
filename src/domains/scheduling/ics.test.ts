import { describe, expect, it } from 'vitest';
import { buildIcs, escapeIcsText, foldIcsLine, icsUtc } from './ics';
import type { PublicSchedule } from './public-links';

const UID = 'a'.repeat(64);
const schedule: PublicSchedule = {
  location: 'Lakeside Arena, North',
  time_zone: 'America/New_York',
  kind: 'feed',
  from: '2026-12-13T05:00:00+00:00',
  to: '2027-03-20T04:00:00+00:00',
  generated_at: '2026-12-20T21:47:08.47821+00:00',
  truncated: false,
  spaces: [{ key: 1, name: 'Gym' }],
  bookings: [
    {
      uid: 'b'.repeat(64),
      space_key: 1,
      space: 'Gym',
      start_at: '2026-12-22T03:00:00+00:00',
      end_at: '2026-12-22T04:00:00+00:00',
      title: 'Booked',
      held_by: null,
    },
    {
      uid: UID,
      space_key: 1,
      space: 'Gym; Court A',
      start_at: '2026-12-21T23:00:00+00:00',
      end_at: '2026-12-22T00:00:00+00:00',
      title: 'Open gym, all ages\\fun\nnew line',
      held_by: null,
    },
  ],
};

describe('escapeIcsText', () => {
  it('escapes backslash, semicolon, comma and line breaks', () => {
    expect(escapeIcsText('a\\b;c,d\ne\r\nf')).toBe('a\\\\b\\;c\\,d\\ne\\nf');
  });
  it('drops control characters', () => {
    expect(escapeIcsText('a\u0001b\u007fc')).toBe('abc');
  });
});

describe('foldIcsLine', () => {
  it('leaves a short line alone', () => {
    expect(foldIcsLine('SUMMARY:Booked')).toBe('SUMMARY:Booked');
  });
  it('folds at 75 octets with a leading space', () => {
    const line = 'SUMMARY:' + 'x'.repeat(200);
    const parts = foldIcsLine(line).split('\r\n');
    expect(parts.length).toBeGreaterThan(1);
    for (const p of parts) expect(new TextEncoder().encode(p).length).toBeLessThanOrEqual(75);
    expect(parts.slice(1).every((p) => p.startsWith(' '))).toBe(true);
    expect(parts.map((p, i) => (i === 0 ? p : p.slice(1))).join('')).toBe(line);
  });
  it('never splits a multi-byte character', () => {
    const line = 'SUMMARY:' + 'é'.repeat(100) + '🏒'.repeat(20);
    const parts = foldIcsLine(line).split('\r\n');
    for (const p of parts) {
      expect(new TextEncoder().encode(p).length).toBeLessThanOrEqual(75);
      expect(p).not.toContain('\uFFFD');
    }
    expect(parts.map((p, i) => (i === 0 ? p : p.slice(1))).join('')).toBe(line);
  });
});

describe('icsUtc', () => {
  it('writes UTC with Z and no fractions', () => {
    expect(icsUtc('2026-12-21T23:00:00+00:00')).toBe('20261221T230000Z');
    expect(icsUtc('2026-12-21T18:00:00-05:00')).toBe('20261221T230000Z');
    expect(icsUtc('2026-12-20T21:47:08.47821+00:00')).toBe('20261220T214708Z');
  });
  it('refuses a bad time', () => {
    expect(() => icsUtc('nope')).toThrow();
  });
});

describe('buildIcs', () => {
  const ics = buildIcs(schedule);
  it('is a calendar with CRLF line ends', () => {
    expect(ics.startsWith('BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:')).toBe(true);
    expect(ics.endsWith('END:VCALENDAR\r\n')).toBe(true);
    expect(ics.replace(/\r\n/g, '')).not.toMatch(/[\r\n]/);
    expect(ics).toContain('X-WR-CALNAME:Lakeside Arena\\, North\r\n');
  });
  it('has one event per booking in time order with a stable UID, DTSTAMP and UTC times', () => {
    expect(ics.match(/BEGIN:VEVENT/g)).toHaveLength(2);
    // A UID line is longer than 75 octets, so it is folded: unfold to read it.
    const unfolded = ics.replace(/\r\n /g, '');
    const first = unfolded.indexOf(`UID:${UID}@rec-reports`);
    const second = unfolded.indexOf(`UID:${'b'.repeat(64)}@rec-reports`);
    expect(first).toBeGreaterThan(0);
    expect(second).toBeGreaterThan(first);
    expect(ics.match(/DTSTAMP:20261220T214708Z/g)).toHaveLength(2);
    expect(ics).toContain('DTSTART:20261221T230000Z\r\nDTEND:20261222T000000Z');
    expect(buildIcs(schedule)).toBe(ics);
  });
  it('escapes the summary and location', () => {
    expect(ics).toContain('SUMMARY:Open gym\\, all ages\\\\fun\\nnew line');
    expect(ics).toContain('LOCATION:Gym\\; Court A');
  });
  it('has no event for an empty answer', () => {
    expect(buildIcs({ ...schedule, bookings: [] })).not.toContain('VEVENT');
  });
});

describe('buildIcs and held spaces', () => {
  it('one event per booking: a held space row is left out', () => {
    const b = schedule.bookings[0]!;
    const out = buildIcs({
      ...schedule,
      bookings: [
        { ...b, held_by: null },
        { ...b, uid: 'e'.repeat(64), space: 'Court A', held_by: 'Gym' },
      ],
    });
    expect(out.match(/BEGIN:VEVENT/g)).toHaveLength(1);
    expect(out).not.toContain('Court A');
  });
});
