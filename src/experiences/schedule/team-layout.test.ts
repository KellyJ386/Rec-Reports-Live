import { describe, expect, it } from 'vitest';
import { teamDay, teamDayBounds, teamHourMarks, teamWeek, type TeamShift } from './team-layout';

const NY = 'America/New_York';
const shift = (
  id: string,
  starts_at: string,
  ends_at: string,
  person: string | null = 'p1',
): TeamShift => ({ id, starts_at, ends_at, assigned_person_id: person, position_id: 'pos' });

describe('teamDayBounds', () => {
  it('is local midnight to local midnight', () => {
    expect(teamDayBounds('2026-12-11', NY)).toEqual({
      start: '2026-12-11T05:00:00.000Z',
      end: '2026-12-12T05:00:00.000Z',
    });
  });
  it('is 23 hours on the spring clock change', () => {
    const b = teamDayBounds('2027-03-14', NY);
    expect(b && (Date.parse(b.end) - Date.parse(b.start)) / 3_600_000).toBe(23);
  });
  it('refuses a bad date', () => {
    expect(teamDayBounds('soon', NY)).toBeNull();
  });
});

describe('teamDay', () => {
  const bounds = { start: '2026-12-11T05:00:00.000Z', end: '2026-12-12T05:00:00.000Z' };
  it('places each shift across the day, by start', () => {
    const rows = teamDay(
      [
        // 12:00 PM to 6:00 PM
        shift('b', '2026-12-11T17:00:00.000Z', '2026-12-11T23:00:00.000Z'),
        // 6:00 AM to 12:00 PM
        shift('a', '2026-12-11T11:00:00.000Z', '2026-12-11T17:00:00.000Z', null),
      ],
      bounds,
    );
    expect(rows.map((r) => r.shift.id)).toEqual(['a', 'b']);
    expect(rows[0]?.leftPct).toBeCloseTo(25, 6);
    expect(rows[0]?.widthPct).toBeCloseTo(25, 6);
  });
  it('clips an overnight shift and says so', () => {
    const rows = teamDay(
      [
        // 10:00 PM the day before to 6:00 AM
        shift('n', '2026-12-11T03:00:00.000Z', '2026-12-11T11:00:00.000Z'),
        // 8:00 PM to 4:00 AM the next day
        shift('m', '2026-12-12T01:00:00.000Z', '2026-12-12T09:00:00.000Z'),
      ],
      bounds,
    );
    expect(rows[0]).toMatchObject({ fromBefore: true, intoAfter: false, leftPct: 0 });
    expect(rows[0]?.widthPct).toBeCloseTo(25, 6);
    expect(rows[1]).toMatchObject({ fromBefore: false, intoAfter: true });
    expect((rows[1]?.leftPct ?? 0) + (rows[1]?.widthPct ?? 0)).toBeCloseTo(100, 6);
  });
  it('leaves out shifts of other days and duplicates', () => {
    const s = shift('x', '2026-12-11T17:00:00.000Z', '2026-12-11T23:00:00.000Z');
    const rows = teamDay(
      [s, s, shift('y', '2026-12-12T06:00:00.000Z', '2026-12-12T08:00:00.000Z')],
      bounds,
    );
    expect(rows.map((r) => r.shift.id)).toEqual(['x']);
  });
});

describe('teamWeek', () => {
  const dates = ['2026-12-13', '2026-12-14', '2026-12-15'];
  const names: Record<string, string> = { p1: 'Sam', p2: 'Alex' };
  it('makes a row per person by name, open shifts last, on the local start day', () => {
    const rows = teamWeek(
      [
        // 8:00 PM Dec 13 New York (01:00 UTC Dec 14): counts on the 13th.
        shift('s1', '2026-12-14T01:00:00.000Z', '2026-12-14T05:00:00.000Z', 'p1'),
        shift('s2', '2026-12-14T14:00:00.000Z', '2026-12-14T22:00:00.000Z', 'p2'),
        shift('s3', '2026-12-15T14:00:00.000Z', '2026-12-15T22:00:00.000Z', null),
        shift('s4', '2026-12-15T14:00:00.000Z', '2026-12-15T18:00:00.000Z', 'p1'),
        // Outside the dates.
        shift('s5', '2026-12-20T14:00:00.000Z', '2026-12-20T18:00:00.000Z', 'p1'),
      ],
      dates,
      NY,
      (id) => names[id] ?? 'Someone',
    );
    expect(rows.map((r) => r.name)).toEqual(['Alex', 'Sam', 'Open']);
    const sam = rows[1];
    expect(sam?.days.map((d) => d.map((s) => s.id))).toEqual([['s1'], [], ['s4']]);
    expect(sam?.count).toBe(2);
    expect(rows[2]?.personId).toBeNull();
  });
});

describe('teamHourMarks', () => {
  it('labels every few hours', () => {
    const marks = teamHourMarks(
      { start: '2026-12-11T05:00:00.000Z', end: '2026-12-12T05:00:00.000Z' },
      NY,
    );
    expect(marks.map((m) => m.label)).toEqual(['12 AM', '6 AM', '12 PM', '6 PM']);
    expect(marks[2]?.leftPct).toBeCloseTo(50, 6);
  });
});
