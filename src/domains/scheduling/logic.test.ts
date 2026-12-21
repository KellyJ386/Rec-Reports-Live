import { describe, expect, it } from 'vitest';
import {
  anchorLabel,
  dateRun,
  describeSeriesOutcome,
  formatBookingSpan,
  formatDateList,
  formatTimeSpan,
  groupByLocalDay,
  kindLabel,
  layoutDay,
  localDateOf,
  localDayBounds,
  orderSpaces,
  parseDateParam,
  type BookingInfo,
  type SpaceInfo,
} from './logic';

const TZ = 'America/New_York';

const space = (id: string, name: string, parent: string | null = null, sort = 0): SpaceInfo => ({
  id,
  name,
  parent_space_id: parent,
  sort_order: sort,
  archived_at: null,
});

const gym = space('gym', 'Gym', null, 1);
const courtA = space('a', 'Court A', 'gym', 1);
const courtB = space('b', 'Court B', 'gym', 2);
const pool = space('pool', 'Pool', null, 2);

const booking = (over: Partial<BookingInfo> & { id: string; space_id: string }): BookingInfo => ({
  title: 'Practice',
  kind: 'practice',
  // 6:00 PM to 7:00 PM New York on Fri Dec 11, 2026 (EST, UTC-5).
  start_at: '2026-12-11T23:00:00.000Z',
  end_at: '2026-12-12T00:00:00.000Z',
  setup_minutes: 0,
  cleanup_minutes: 0,
  status: 'confirmed',
  ...over,
});

describe('local dates', () => {
  it('parses a date param only when it is a real date', () => {
    expect(parseDateParam('2026-12-11')).toBe('2026-12-11');
    expect(parseDateParam('2026-02-30')).toBeNull();
    expect(parseDateParam('12/11/2026')).toBeNull();
    expect(parseDateParam(undefined)).toBeNull();
  });

  it('finds the local date of an instant and the bounds of a local day', () => {
    // 2026-12-12T03:00Z is still Dec 11 in New York.
    expect(localDateOf(Date.parse('2026-12-12T03:00:00Z'), TZ)).toBe('2026-12-11');
    expect(localDayBounds('2026-12-11', TZ)).toEqual({
      start: '2026-12-11T05:00:00.000Z',
      end: '2026-12-12T05:00:00.000Z',
    });
  });

  it('knows a 23 hour and a 25 hour day', () => {
    const spring = localDayBounds('2027-03-14', TZ);
    const fall = localDayBounds('2026-11-01', TZ);
    const hours = (b: { start: string; end: string } | null) =>
      b ? (Date.parse(b.end) - Date.parse(b.start)) / 3_600_000 : 0;
    expect(hours(spring)).toBe(23);
    expect(hours(fall)).toBe(25);
  });

  it('makes a run of dates', () => {
    expect(dateRun('2026-12-30', 3)).toEqual(['2026-12-30', '2026-12-31', '2027-01-01']);
  });
});

describe('plain time text', () => {
  it('shows a span in the zone of the location', () => {
    expect(formatTimeSpan('2026-12-11T23:00:00Z', '2026-12-12T00:00:00Z', TZ)).toBe(
      '6:00 PM to 7:00 PM',
    );
    expect(formatBookingSpan('2026-12-11T23:00:00Z', '2026-12-12T00:00:00Z', TZ)).toBe(
      'Fri Dec 11, 6:00 PM to 7:00 PM',
    );
    expect(
      formatBookingSpan('2026-12-11T23:00:00Z', '2026-12-12T00:00:00Z', 'America/Los_Angeles'),
    ).toBe('Fri Dec 11, 3:00 PM to 4:00 PM');
  });

  it('names both days across midnight', () => {
    expect(formatBookingSpan('2026-12-12T03:00:00Z', '2026-12-12T07:00:00Z', TZ)).toBe(
      'Fri Dec 11, 10:00 PM to Sat Dec 12, 2:00 AM',
    );
  });

  it('gives nothing for a bad instant', () => {
    expect(formatBookingSpan('nope', '2026-12-12T00:00:00Z', TZ)).toBe('');
  });

  it('labels kinds and anchors', () => {
    expect(kindLabel('practice')).toBe('Practice');
    expect(kindLabel('mystery')).toBe('mystery');
    expect(anchorLabel('before_start')).toBe('before the start');
    expect(anchorLabel('after_end')).toBe('after the end');
  });
});

describe('orderSpaces', () => {
  it('puts each sub-space right after its parent and drops archived spaces', () => {
    const archived = { ...space('old', 'Old', null, 0), archived_at: '2026-01-01T00:00:00Z' };
    const out = orderSpaces([courtB, pool, archived, courtA, gym]);
    expect(out.map((o) => [o.space.id, o.depth])).toEqual([
      ['gym', 0],
      ['a', 1],
      ['b', 1],
      ['pool', 0],
    ]);
  });

  it('shows a sub-space whose parent is archived or missing as a top-level space', () => {
    const out = orderSpaces([courtA]);
    expect(out.map((o) => [o.space.id, o.depth])).toEqual([['a', 0]]);
  });
});

describe('layoutDay', () => {
  const bounds = localDayBounds('2026-12-11', TZ) as { start: string; end: string };

  it('has a column per space, sub-spaces under their parent', () => {
    const layout = layoutDay([pool, courtB, gym, courtA], [], bounds, TZ);
    expect(layout.columns.map((c) => c.name)).toEqual(['Gym', 'Court A', 'Court B', 'Pool']);
    expect(layout.columns.map((c) => c.depth)).toEqual([0, 1, 1, 0]);
    expect(layout.columns[1]?.parentName).toBe('Gym');
    expect(layout.columns[0]?.parentName).toBeNull();
    expect(layout.hours).toHaveLength(24);
    expect(layout.hours[0]).toEqual({ label: '12 AM', topPct: 0 });
    expect(layout.hours[18]?.label).toBe('6 PM');
  });

  it('places a block by the local time of day', () => {
    const layout = layoutDay([gym, pool], [booking({ id: 'x', space_id: 'pool' })], bounds, TZ);
    const block = layout.columns[1]?.blocks[0];
    expect(block?.bookingId).toBe('x');
    expect(block?.held).toBe(false);
    expect(block?.topPct).toBeCloseTo((18 / 24) * 100, 5);
    expect(block?.heightPct).toBeCloseTo((1 / 24) * 100, 5);
    expect(layout.columns[0]?.blocks).toEqual([]);
  });

  it('marks imported bookings and their clashes on the block', () => {
    const layout = layoutDay(
      [gym, pool],
      [
        booking({ id: 'a', space_id: 'pool' }),
        booking({ id: 'b', space_id: 'pool', source: 'imported', import_clash: true }),
      ],
      bounds,
      TZ,
    );
    const [a, b] = layout.columns[1]?.blocks ?? [];
    expect([a?.imported, a?.clash]).toEqual([false, false]);
    expect([b?.imported, b?.clash]).toEqual([true, true]);
  });

  it('stretches the hold over setup and cleanup', () => {
    const layout = layoutDay(
      [pool],
      [booking({ id: 'x', space_id: 'pool', setup_minutes: 30, cleanup_minutes: 15 })],
      bounds,
      TZ,
    );
    const block = layout.columns[0]?.blocks[0];
    expect(block?.holdTopPct).toBeCloseTo(((18 - 0.5) / 24) * 100, 5);
    expect(block?.holdHeightPct).toBeCloseTo(((1 + 0.75) / 24) * 100, 5);
  });

  it('shows a booking of the whole space, dashed, in each sub-space column', () => {
    const layout = layoutDay(
      [gym, courtA, courtB],
      [
        booking({ id: 'g', space_id: 'gym' }),
        booking({
          id: 'c',
          space_id: 'a',
          start_at: '2026-12-11T15:00:00Z',
          end_at: '2026-12-11T16:00:00Z',
        }),
      ],
      bounds,
      TZ,
    );
    const [g, a, b] = layout.columns;
    expect(g?.blocks.map((x) => [x.bookingId, x.held])).toEqual([['g', false]]);
    expect(a?.blocks.map((x) => [x.bookingId, x.held])).toEqual([
      ['c', false],
      ['g', true],
    ]);
    expect(b?.blocks.map((x) => [x.bookingId, x.held])).toEqual([['g', true]]);
  });

  it('leaves out cancelled bookings and bookings of another day', () => {
    const layout = layoutDay(
      [pool],
      [
        booking({ id: 'cancelled', space_id: 'pool', status: 'cancelled' }),
        booking({
          id: 'later',
          space_id: 'pool',
          start_at: '2026-12-13T15:00:00Z',
          end_at: '2026-12-13T16:00:00Z',
        }),
      ],
      bounds,
      TZ,
    );
    expect(layout.columns[0]?.blocks).toEqual([]);
  });

  it('clips a booking that crosses midnight to the day', () => {
    const late = booking({
      id: 'late',
      space_id: 'pool',
      start_at: '2026-12-12T03:00:00Z',
      end_at: '2026-12-12T08:00:00Z',
    });
    const day = layoutDay([pool], [late], bounds, TZ).columns[0]?.blocks[0];
    expect(day?.topPct).toBeCloseTo((22 / 24) * 100, 5);
    expect((day?.topPct ?? 0) + (day?.heightPct ?? 0)).toBeCloseTo(100, 5);
    const nextBounds = localDayBounds('2026-12-12', TZ) as { start: string; end: string };
    const next = layoutDay([pool], [late], nextBounds, TZ).columns[0]?.blocks[0];
    expect(next?.topPct).toBe(0);
    expect(next?.heightPct).toBeCloseTo((3 / 24) * 100, 5);
  });

  it('lines up on a 25 hour day', () => {
    const fall = localDayBounds('2026-11-01', TZ) as { start: string; end: string };
    const layout = layoutDay([pool], [], fall, TZ);
    expect(layout.hours).toHaveLength(25);
    const last = layout.hours[24];
    expect(last?.topPct).toBeCloseTo((24 / 25) * 100, 5);
  });

  it('gives an empty layout for a bad day', () => {
    expect(layoutDay([pool], [], { start: 'x', end: 'y' }, TZ)).toEqual({ columns: [], hours: [] });
  });

  it('keeps a minimum height so a short booking can be tapped', () => {
    const short = booking({ id: 's', space_id: 'pool', end_at: '2026-12-11T23:05:00.000Z' });
    const block = layoutDay([pool], [short], bounds, TZ).columns[0]?.blocks[0];
    expect(block?.heightPct).toBeGreaterThanOrEqual(2.5);
  });
});

describe('groupByLocalDay', () => {
  it('groups by the local start date, keeps empty days and sorts by time', () => {
    const rows = [
      { start_at: '2026-12-12T15:00:00Z', n: 'late-sat' },
      { start_at: '2026-12-12T03:00:00Z', n: 'fri-night' },
      { start_at: '2026-12-12T13:00:00Z', n: 'early-sat' },
    ];
    const groups = groupByLocalDay(dateRun('2026-12-11', 3), rows, TZ);
    expect(groups.map((g) => [g.date, g.bookings.map((b) => b.n)])).toEqual([
      ['2026-12-11', ['fri-night']],
      ['2026-12-12', ['early-sat', 'late-sat']],
      ['2026-12-13', []],
    ]);
  });
});

describe('series sentences', () => {
  it('lists dates and cuts a long list', () => {
    expect(formatDateList(['2026-12-14', '2026-12-21'])).toBe('Mon Dec 14, Mon Dec 21');
    const many = dateRun('2026-12-01', 12);
    expect(formatDateList(many, 3)).toBe('Tue Dec 1, Wed Dec 2, Thu Dec 3 and 9 more');
  });

  it('says nothing was booked, and offers skip mode only when it was off', () => {
    const none = {
      series_id: null,
      booking_count: 0,
      clash_dates: ['2026-12-14'],
      closed_dates: ['2026-12-25'],
      dst_dates: [],
    };
    const all = describeSeriesOutcome(none, false);
    expect(all.written).toBe(false);
    expect(all.message).toContain('Nothing was booked.');
    expect(all.message).toContain('Already booked on: Mon Dec 14.');
    expect(all.message).toContain('Closed or outside opening hours on: Fri Dec 25.');
    expect(all.message).toContain('Skip dates that clash');
    const skipped = describeSeriesOutcome(none, true);
    expect(skipped.message).not.toContain('Skip dates that clash');
    expect(
      describeSeriesOutcome(
        { series_id: null, booking_count: 0, clash_dates: [], closed_dates: [], dst_dates: [] },
        true,
      ).message,
    ).toBe('Nothing was booked. No dates were left.');
    expect(
      describeSeriesOutcome(
        {
          series_id: null,
          booking_count: 0,
          clash_dates: [],
          closed_dates: [],
          dst_dates: ['2027-03-14'],
        },
        false,
      ).message,
    ).toBe('Nothing was booked. Clock change, book these by hand: Sun Mar 14.');
  });

  it('lists the skipped and closed dates after a write', () => {
    const out = describeSeriesOutcome(
      {
        series_id: 's',
        booking_count: 10,
        clash_dates: ['2026-12-14'],
        closed_dates: ['2026-12-25'],
        dst_dates: ['2027-11-07'],
      },
      true,
    );
    expect(out.written).toBe(true);
    expect(out.message).toBe(
      'Booked 10 times. Skipped, already booked: Mon Dec 14. Skipped, closed or outside opening hours: Fri Dec 25. Clock change, book these by hand: Sun Nov 7.',
    );
    expect(
      describeSeriesOutcome(
        { series_id: 's', booking_count: 1, clash_dates: [], closed_dates: [], dst_dates: [] },
        false,
      ).message,
    ).toBe('Booked 1 time.');
  });
});
