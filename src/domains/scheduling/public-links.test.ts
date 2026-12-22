import { describe, expect, it } from 'vitest';
import {
  boardRows,
  bookingPublicTitleSchema,
  feedTokenOf,
  groupPublicByDay,
  heldLabel,
  isTokenShape,
  parsePublicSchedule,
  publicLinkOptionsSchema,
  publicLinkTargetSchema,
  publicLinkUrl,
  publicTitleSchema,
  type PublicSchedule,
} from './public-links';

const TOKEN = 'Abc_-' + 'x'.repeat(38);
const LOC = '11111111-1111-4111-8111-111111111111';
const ID = '22222222-2222-4222-8222-222222222222';

function booking(uid: string, space: string, start: string, end: string, title = 'Booked') {
  return { uid: uid.repeat(64), space_key: 1, space, start_at: start, end_at: end, title };
}

const answer = {
  location: 'A1 Arena',
  time_zone: 'America/New_York',
  kind: 'board',
  from: '2026-12-20T05:00:00+00:00',
  to: '2026-12-27T05:00:00+00:00',
  generated_at: '2026-12-20T17:30:00+00:00', // 12:30 PM at A1
  truncated: false,
  spaces: [
    { key: 2, name: 'Pool' },
    { key: 1, name: 'Gym' },
  ],
  bookings: [
    booking('a', 'Gym', '2026-12-20T17:00:00+00:00', '2026-12-20T18:00:00+00:00', 'Open gym'),
    booking('b', 'Gym', '2026-12-20T19:00:00+00:00', '2026-12-20T20:00:00+00:00'),
    booking('c', 'Gym', '2026-12-20T21:00:00+00:00', '2026-12-20T22:00:00+00:00'),
    booking('d', 'Gym', '2026-12-21T15:00:00+00:00', '2026-12-21T16:00:00+00:00'),
    booking('e', 'Pool', '2026-12-22T15:00:00+00:00', '2026-12-22T16:00:00+00:00'),
    booking('f', 'Gym', '2026-12-20T15:00:00+00:00', '2026-12-20T16:00:00+00:00'),
  ],
};

describe('tokens and URLs', () => {
  it('knows the token shape', () => {
    expect(isTokenShape(TOKEN)).toBe(true);
    expect(isTokenShape(TOKEN.slice(1))).toBe(false);
    expect(isTokenShape(TOKEN + 'a')).toBe(false);
    expect(isTokenShape(TOKEN.slice(1) + '=')).toBe(false);
    expect(isTokenShape(TOKEN.slice(1) + '/')).toBe(false);
  });
  it('reads a feed file name', () => {
    expect(feedTokenOf(`${TOKEN}.ics`)).toBe(TOKEN);
    expect(feedTokenOf(TOKEN)).toBeNull();
    expect(feedTokenOf(`${TOKEN}.ics.ics`)).toBeNull();
    expect(feedTokenOf(`../${TOKEN}.ics`)).toBeNull();
  });
  it('builds each address from the site origin', () => {
    expect(publicLinkUrl('https://x.example/', 'schedule', TOKEN)).toBe(
      `https://x.example/p/schedule/${TOKEN}`,
    );
    expect(publicLinkUrl('https://x.example', 'board', TOKEN)).toBe(
      `https://x.example/board/${TOKEN}`,
    );
    expect(publicLinkUrl('https://x.example', 'feed', TOKEN)).toBe(
      `https://x.example/feeds/${TOKEN}.ics`,
    );
    expect(publicLinkUrl('https://x.example', 'feed', TOKEN, ID)).toBe(
      `https://x.example/feeds/${TOKEN}.ics?space=${ID}`,
    );
  });
});

describe('schemas', () => {
  it('public names: blank is none, at most 80, no card number', () => {
    expect(publicTitleSchema.parse('  Open gym ')).toBe('Open gym');
    expect(publicTitleSchema.parse('   ')).toBeNull();
    expect(publicTitleSchema.parse(null)).toBeNull();
    expect(publicTitleSchema.safeParse('x'.repeat(80)).success).toBe(true);
    expect(publicTitleSchema.safeParse('x'.repeat(81)).success).toBe(false);
    expect(publicTitleSchema.safeParse('4111 1111 1111 1111').success).toBe(false);
  });
  it('strict objects', () => {
    expect(bookingPublicTitleSchema.safeParse({ booking_id: ID, public_title: 'A' }).success).toBe(
      true,
    );
    expect(
      bookingPublicTitleSchema.safeParse({ booking_id: ID, public_title: 'A', title: 'x' }).success,
    ).toBe(false);
    expect(publicLinkTargetSchema.safeParse({ location_id: LOC, kind: 'feed' }).success).toBe(true);
    expect(publicLinkTargetSchema.safeParse({ location_id: LOC, kind: 'calendar' }).success).toBe(
      false,
    );
    expect(publicLinkTargetSchema.safeParse({ location_id: 'x', kind: 'feed' }).success).toBe(
      false,
    );
  });
  it('options: 1 to 31 days', () => {
    const base = { location_id: LOC, kind: 'schedule', show_public_titles: true };
    expect(publicLinkOptionsSchema.safeParse({ ...base, days_ahead: 1 }).success).toBe(true);
    expect(publicLinkOptionsSchema.safeParse({ ...base, days_ahead: 31 }).success).toBe(true);
    expect(publicLinkOptionsSchema.safeParse({ ...base, days_ahead: 0 }).success).toBe(false);
    expect(publicLinkOptionsSchema.safeParse({ ...base, days_ahead: 32 }).success).toBe(false);
    expect(publicLinkOptionsSchema.safeParse({ ...base, days_ahead: Number.NaN }).success).toBe(
      false,
    );
  });
});

describe('parsePublicSchedule', () => {
  it('keeps only the public keys', () => {
    const parsed = parsePublicSchedule({
      ...answer,
      contact_name: 'Pat',
      bookings: [{ ...answer.bookings[0], contact_note: 'secret', id: ID }],
    });
    expect(parsed).not.toBeNull();
    expect(JSON.stringify(parsed)).not.toMatch(/Pat|secret|contact|22222222/);
  });
  it('refuses something else', () => {
    expect(parsePublicSchedule(null)).toBeNull();
    expect(parsePublicSchedule({ ...answer, kind: 'other' })).toBeNull();
    expect(parsePublicSchedule({ ...answer, bookings: [{ uid: 'short' }] })).toBeNull();
  });
});

describe('grouping', () => {
  const schedule = parsePublicSchedule(answer) as PublicSchedule;
  it('groups by local day in time order', () => {
    const days = groupPublicByDay(schedule);
    expect(days.map((d) => d.date)).toEqual(['2026-12-20', '2026-12-21', '2026-12-22']);
    expect(days[0]?.bookings.map((b) => b.uid[0])).toEqual(['f', 'a', 'b', 'c']);
  });
  it('board: now, next and the rest of today per space, in the database order', () => {
    const rows = boardRows(schedule, Date.parse(schedule.generated_at));
    expect(rows.map((r) => r.space)).toEqual(['Gym', 'Pool']);
    const gym = rows[0];
    expect(gym?.now?.title).toBe('Open gym');
    expect(gym?.next?.uid[0]).toBe('b');
    expect(gym?.laterToday.map((b) => b.uid[0])).toEqual(['c']);
    const pool = rows[1];
    expect(pool?.now).toBeNull();
    expect(pool?.next?.uid[0]).toBe('e');
    expect(pool?.laterToday).toEqual([]);
  });
  it('board: a booking of a space no longer listed still shows', () => {
    const rows = boardRows({ ...schedule, spaces: [] }, Date.parse(schedule.generated_at));
    expect(rows.map((r) => r.space).sort()).toEqual(['Gym', 'Pool']);
  });
});

describe('held spaces (ADR-0006, review fix M2)', () => {
  const start = '2026-12-20T17:00:00+00:00';
  const end = '2026-12-20T18:00:00+00:00';
  const held = parsePublicSchedule({
    ...answer,
    spaces: [
      { key: 1, name: 'Full gym' },
      { key: 2, name: 'Court A' },
      { key: 3, name: 'Court B' },
    ],
    bookings: [
      { ...booking('a', 'Full gym', start, end, 'Open gym'), held_by: null },
      { ...booking('b', 'Court A', start, end, 'Open gym'), held_by: 'Full gym' },
      { ...booking('c', 'Court B', start, end, 'Booked'), held_by: 'Full gym' },
    ],
  }) as PublicSchedule;
  const now = Date.parse('2026-12-20T17:30:00+00:00');

  it('a held court is in use on the board, never Free', () => {
    const rows = boardRows(held, now);
    expect(rows.map((r) => r.space)).toEqual(['Full gym', 'Court A', 'Court B']);
    expect(rows.every((r) => r.now !== null)).toBe(true);
    expect(rows.map((r) => (r.now ? heldLabel(r.now) : 'Free'))).toEqual([
      'Open gym',
      'Open gym (Full gym)',
      'In use (Full gym)',
    ]);
  });
  it('the schedule link lists the booking once, with the spaces it holds', () => {
    const days = groupPublicByDay(held);
    expect(days[0]?.bookings).toHaveLength(1);
    expect(days[0]?.bookings[0]?.space).toBe('Full gym');
    expect(days[0]?.bookings[0]?.holds).toEqual(['Court A', 'Court B']);
  });
  it('a held row without its parent row still shows, labelled', () => {
    const only = { ...held, bookings: held.bookings.filter((b) => b.held_by !== null) };
    const days = groupPublicByDay(only);
    expect(days[0]?.bookings.map((b) => b.title)).toEqual([
      'Open gym (Full gym)',
      'In use (Full gym)',
    ]);
  });
  it('an answer without held_by reads as not held', () => {
    expect(parsePublicSchedule(answer)?.bookings.every((b) => b.held_by === null)).toBe(true);
  });
});
