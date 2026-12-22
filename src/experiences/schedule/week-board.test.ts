import { describe, expect, it } from 'vitest';
import { boardTotals, chipClock, weekBoard } from './week-board';

const zone = 'America/New_York';
const dates = ['2026-12-20', '2026-12-21', '2026-12-22'];
const shift = (
  id: string,
  who: string | null,
  start: string,
  end: string,
  status = 'scheduled',
) => ({
  id,
  assigned_person_id: who,
  position_id: 'p',
  starts_at: start,
  ends_at: end,
  status,
});

describe('weekBoard', () => {
  const shifts = [
    shift('a', 'x', '2026-12-21T14:00:00Z', '2026-12-21T22:00:00Z'),
    shift('b', null, '2026-12-22T14:00:00Z', '2026-12-22T18:00:00Z'),
    shift('c', 'x', '2026-12-22T14:00:00Z', '2026-12-22T18:00:00Z', 'cancelled'),
  ];
  const rows = weekBoard(shifts, dates, zone, [
    { id: 'y', name: 'Avery' },
    { id: 'x', name: 'Blake' },
  ]);
  it('puts open shifts first, then everyone by name, free people included', () => {
    expect(rows.map((r) => r.name)).toEqual(['Open shifts', 'Avery', 'Blake']);
    expect(rows[1]?.days.flat()).toEqual([]);
  });
  it('counts hours without cancelled shifts', () => {
    expect(rows[2]?.hours).toBe(8);
    expect(rows[0]?.hours).toBe(4);
  });
  it('places a shift on its local start day', () => {
    expect(rows[2]?.days[1]?.map((s) => s.id)).toEqual(['a']);
  });
  it('totals the week', () => {
    expect(boardTotals(shifts)).toEqual({ shifts: 2, open: 1, hours: 12 });
  });
});

describe('chipClock', () => {
  it('writes short times', () => {
    expect(chipClock('2026-12-21T14:00:00Z', zone)).toBe('9a');
    expect(chipClock('2026-12-21T22:30:00Z', zone)).toBe('5:30p');
  });
});
