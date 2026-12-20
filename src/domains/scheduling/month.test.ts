import { describe, expect, it } from 'vitest';
import {
  addMonths,
  formatMonthLabel,
  gridDates,
  layoutMonth,
  monthBounds,
  monthGrid,
  monthStartOf,
  weekdayHeaders,
} from './month';

const NY = 'America/New_York';

describe('monthStartOf and addMonths', () => {
  it('finds the first of the month', () => {
    expect(monthStartOf('2026-12-20')).toBe('2026-12-01');
    expect(monthStartOf('2026-02-30')).toBeNull();
    expect(monthStartOf('nope')).toBeNull();
  });
  it('steps months across a year', () => {
    expect(addMonths('2026-12-20', 1)).toBe('2027-01-01');
    expect(addMonths('2027-01-31', -1)).toBe('2026-12-01');
    expect(addMonths('2027-03-15', 12)).toBe('2028-03-01');
    expect(addMonths('2027-03-15', 1.5)).toBeNull();
  });
});

describe('monthGrid', () => {
  it('starts on the week day before the 1st when the month starts mid-week', () => {
    // September 2027 starts on a Wednesday.
    const g = monthGrid('2027-09-10', 0);
    expect(g?.month).toBe('2027-09-01');
    const first = g?.weeks[0];
    expect(first?.[0]).toEqual({ date: '2027-08-29', inMonth: false });
    expect(first?.[3]).toEqual({ date: '2027-09-01', inMonth: true });
    const last = g?.weeks[g.weeks.length - 1];
    expect(last?.[6]?.date).toBe('2027-10-02');
    expect(g?.weeks).toHaveLength(5);
    for (const w of g?.weeks ?? []) expect(w).toHaveLength(7);
  });

  it('honours a Monday week start', () => {
    const g = monthGrid('2027-09-10', 1);
    expect(g?.weeks[0]?.[0]?.date).toBe('2027-08-30');
    expect(g?.weeks[0]?.[2]?.date).toBe('2027-09-01');
  });

  it('has four weeks for a February that fits exactly', () => {
    // February 2026 starts on a Sunday and has 28 days.
    const g = monthGrid('2026-02-14', 0);
    expect(g?.weeks).toHaveLength(4);
    expect(g && gridDates(g)[0]).toBe('2026-02-01');
    expect(g && gridDates(g)[27]).toBe('2026-02-28');
  });

  it('has six weeks when the month needs them', () => {
    // May 2027 starts on a Saturday and has 31 days.
    const g = monthGrid('2027-05-01', 0);
    expect(g?.weeks).toHaveLength(6);
    expect(g?.weeks[5]?.[6]?.date).toBe('2027-06-05');
  });

  it('refuses a bad date and treats a bad week start as Sunday', () => {
    expect(monthGrid('2027-13-01', 0)).toBeNull();
    expect(monthGrid('2027-09-10', 9)?.weeks[0]?.[0]?.date).toBe('2027-08-29');
  });
});

describe('monthBounds', () => {
  it('runs from local midnight of the first cell to local midnight after the last', () => {
    const g = monthGrid('2027-03-10', 0);
    if (!g) throw new Error('no grid');
    // Feb 28 (EST, UTC-5) to Apr 4 (EDT, UTC-4): March 14 is the spring clock change.
    expect(monthBounds(g, NY)).toEqual({
      start: '2027-02-28T05:00:00.000Z',
      end: '2027-04-04T04:00:00.000Z',
    });
  });
});

describe('layoutMonth', () => {
  const b = (id: string, start: string, status = 'confirmed') => ({
    id,
    title: `T ${id}`,
    start_at: start,
    status,
  });

  it('counts bookings on the local day they start, with the first few titles', () => {
    const g = monthGrid('2027-03-10', 0);
    if (!g) throw new Error('no grid');
    const days = layoutMonth(
      g,
      [
        // 11:30 PM New York on Mar 13 (EST): still the 13th locally, the 14th in UTC.
        b('late', '2027-03-14T04:30:00.000Z'),
        // Mar 14, the clock-change day: 1:30 AM EST and 3:30 AM EDT.
        b('c', '2027-03-14T07:30:00.000Z'),
        b('a', '2027-03-14T06:30:00.000Z'),
        b('d', '2027-03-14T20:00:00.000Z'),
        b('e', '2027-03-14T22:00:00.000Z'),
        b('gone', '2027-03-14T12:00:00.000Z', 'cancelled'),
        // Outside the grid.
        b('far', '2027-06-01T12:00:00.000Z'),
      ],
      NY,
    );
    const cell = (date: string) => days.flat().find((d) => d.date === date);
    expect(cell('2027-03-13')?.count).toBe(1);
    expect(cell('2027-03-13')?.first.map((x) => x.id)).toEqual(['late']);
    const dst = cell('2027-03-14');
    expect(dst?.count).toBe(4);
    expect(dst?.first.map((x) => x.id)).toEqual(['a', 'c', 'd']);
    expect(dst?.more).toBe(1);
    expect(cell('2027-03-15')?.count).toBe(0);
    expect(days.flat().reduce((n, d) => n + d.count, 0)).toBe(5);
  });

  it('puts days of the month before and after in the grid as well', () => {
    const g = monthGrid('2027-09-10', 0);
    if (!g) throw new Error('no grid');
    const days = layoutMonth(g, [b('x', '2027-08-30T16:00:00.000Z')], NY, 2);
    const first = days[0]?.[1];
    expect(first?.date).toBe('2027-08-30');
    expect(first?.inMonth).toBe(false);
    expect(first?.count).toBe(1);
  });
});

describe('labels', () => {
  it('names the month and the week days in order', () => {
    expect(formatMonthLabel('2026-12-01')).toBe('December 2026');
    expect(weekdayHeaders(0)[0]).toBe('Sun');
    expect(weekdayHeaders(1)).toEqual(['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun']);
  });
});
