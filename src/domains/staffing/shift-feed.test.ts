import { describe, expect, it } from 'vitest';
import {
  buildShiftIcs,
  isShiftFeedToken,
  parseShiftFeed,
  shiftFeedTokenOf,
  shiftFeedUrl,
} from './shift-feed';

const TOKEN = 'S'.repeat(43);
const answer = {
  generated_at: '2026-12-27T03:00:00+00:00',
  truncated: false,
  shifts: [
    {
      uid: 'b'.repeat(64),
      position: 'Lifeguard',
      area: null,
      location: 'North Pool',
      start_at: '2027-01-05T14:00:00+00:00',
      end_at: '2027-01-05T18:00:00+00:00',
    },
    {
      uid: 'a'.repeat(64),
      position: 'Desk; front, early',
      area: 'Lobby',
      location: 'North Pool',
      start_at: '2027-01-04T14:00:00+00:00',
      end_at: '2027-01-04T18:00:00+00:00',
    },
  ],
};

describe('shift feed address', () => {
  it('round trips the token and refuses anything else', () => {
    expect(shiftFeedUrl('https://x.example/', TOKEN)).toBe(
      `https://x.example/feeds/shifts/${TOKEN}.ics`,
    );
    expect(shiftFeedTokenOf(`${TOKEN}.ics`)).toBe(TOKEN);
    for (const bad of [TOKEN, 'short.ics', `${TOKEN}x.ics`, `${TOKEN}.ics.ics`, '']) {
      expect(shiftFeedTokenOf(bad)).toBeNull();
    }
    expect(isShiftFeedToken(TOKEN)).toBe(true);
    expect(isShiftFeedToken('short')).toBe(false);
  });
});

describe('parseShiftFeed', () => {
  it('drops any key that is not part of the feed', () => {
    const parsed = parseShiftFeed({
      ...answer,
      person: 'Someone',
      shifts: [{ ...answer.shifts[0], notes: 'private', id: 'x' }],
    });
    expect(parsed).not.toBeNull();
    expect(JSON.stringify(parsed)).not.toMatch(/Someone|private|"id"/);
  });
  it('refuses another shape', () => {
    expect(parseShiftFeed(null)).toBeNull();
    expect(parseShiftFeed({ ...answer, shifts: [{ uid: 'nope' }] })).toBeNull();
  });
});

describe('buildShiftIcs', () => {
  const parsed = parseShiftFeed(answer);
  if (!parsed) throw new Error('fixture');
  const text = buildShiftIcs(parsed);
  it('writes one event per shift, earliest first, in UTC', () => {
    expect(text.match(/BEGIN:VEVENT/g)).toHaveLength(2);
    expect(text.indexOf('DTSTART:20270104T140000Z')).toBeGreaterThan(0);
    expect(text.indexOf('DTSTART:20270104T140000Z')).toBeLessThan(
      text.indexOf('DTSTART:20270105T140000Z'),
    );
    expect(text).toContain('SUMMARY:Shift: Desk\\; front\\, early');
    expect(text).toContain('LOCATION:Lobby\\, North Pool');
    expect(text).toContain('LOCATION:North Pool\r\n');
  });
  it('is CRLF ended and folded at 75 octets', () => {
    expect(text.endsWith('END:VCALENDAR\r\n')).toBe(true);
    for (const line of text.split('\r\n')) {
      expect(new TextEncoder().encode(line).length).toBeLessThanOrEqual(75);
    }
  });
});
