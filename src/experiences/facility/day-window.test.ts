import { describe, expect, it } from 'vitest';
import { dayWindow, nowInDay } from './day-window';

const hours = Array.from({ length: 24 }, (_, i) => ({ label: `${i}`, topPct: (i / 24) * 100 }));
const pct = (h: number) => (h / 24) * 100;
const block = (from: number, to: number) => ({
  bookingId: 'b',
  title: 't',
  kind: 'practice',
  held: false,
  imported: false,
  clash: false,
  startAt: '',
  endAt: '',
  topPct: pct(from),
  heightPct: pct(to - from),
  holdTopPct: pct(from),
  holdHeightPct: pct(to - from),
});
const column = (blocks: ReturnType<typeof block>[]) => ({
  spaceId: 's',
  name: 'Gym',
  depth: 0 as const,
  parentName: null,
  blocks,
});

describe('dayWindow', () => {
  it('draws 6 AM to 10 PM on a quiet day', () => {
    const w = dayWindow({ hours, columns: [column([])] });
    expect(w.startPct).toBeCloseTo(pct(6));
    expect(w.endPct).toBeCloseTo(pct(22));
  });
  it('widens to an early or late booking, on whole hours', () => {
    const w = dayWindow({ hours, columns: [column([block(4.5, 5.5), block(22, 23.25)])] });
    expect(w.startPct).toBeCloseTo(pct(4));
    expect(w.endPct).toBeCloseTo(100);
  });
  it('draws the whole day when there are no hour marks', () => {
    expect(dayWindow({ hours: [], columns: [] })).toEqual({ startPct: 0, endPct: 100 });
  });
});

describe('nowInDay', () => {
  const bounds = { start: '2026-12-20T05:00:00Z', end: '2026-12-21T05:00:00Z' };
  it('gives the percent through the day', () => {
    expect(nowInDay(Date.parse('2026-12-20T17:00:00Z'), bounds)).toBeCloseTo(50);
  });
  it('is null outside the day', () => {
    expect(nowInDay(Date.parse('2026-12-21T06:00:00Z'), bounds)).toBeNull();
  });
});
