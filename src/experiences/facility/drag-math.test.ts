import { describe, expect, it } from 'vitest';
import {
  SNAP_MS,
  draggableInWindow,
  hitColumn,
  isChange,
  moveSpan,
  msToWindowPct,
  pastThreshold,
  pxToMs,
  resizeSpan,
  snapMs,
  windowMs,
} from './drag-math';

const H = 3_600_000;
const M = 60_000;
// Fri Dec 11, 2026 in New York: local midnight is 05:00 UTC, a 24-hour day.
const bounds = { start: '2026-12-11T05:00:00.000Z', end: '2026-12-12T05:00:00.000Z' };
const day = Date.parse(bounds.start);
// Drawn from 6 AM to 10 PM.
const win = windowMs(bounds, { startPct: 25, endPct: (22 / 24) * 100 });
if (!win) throw new Error('no window');

describe('windowMs and pxToMs', () => {
  it('turns the drawn percents into instants', () => {
    expect(win.dayStartMs).toBe(day);
    expect(win.winStartMs).toBe(day + 6 * H);
    expect(win.winEndMs).toBeCloseTo(day + 22 * H, 0);
    expect(
      windowMs({ start: bounds.end, end: bounds.start }, { startPct: 0, endPct: 100 }),
    ).toBeNull();
  });
  it('scales pixels by the drawn hours', () => {
    // 16 hours drawn in 768 px: 48 px per hour.
    expect(pxToMs(48, 768, win)).toBeCloseTo(H, 0);
    expect(pxToMs(-12, 768, win)).toBeCloseTo(-15 * M, 0);
    expect(pxToMs(10, 0, win)).toBe(0);
    expect(msToWindowPct(day + 14 * H, win)).toBeCloseTo(50, 6);
  });
});

describe('snapMs', () => {
  it('rounds to the nearest quarter hour of the local day', () => {
    expect(snapMs(day + 7 * M, day)).toBe(day);
    expect(snapMs(day + 8 * M, day)).toBe(day + 15 * M);
    expect(snapMs(day + 6 * H + 52 * M, day)).toBe(day + 6 * H + 45 * M);
  });
  it('counts from local midnight in a zone with a half-hour offset', () => {
    // Kolkata midnight is 18:30 UTC: quarter hours are local, not UTC.
    const kol = Date.parse('2026-12-10T18:30:00.000Z');
    expect(snapMs(kol + 9 * H + 20 * M, kol)).toBe(kol + 9 * H + 15 * M);
  });
  it('keeps local quarter hours after a spring clock change', () => {
    // Mar 14, 2027 New York: midnight is 05:00 UTC, 3:00 AM EDT is 07:00 UTC (2 hours later).
    const dst = Date.parse('2027-03-14T05:00:00.000Z');
    const threeAm = Date.parse('2027-03-14T07:00:00.000Z');
    expect(snapMs(threeAm + 7 * M, dst)).toBe(threeAm);
    expect((snapMs(threeAm + 22 * M, dst) - threeAm) / M).toBe(15);
  });
});

describe('moveSpan', () => {
  const span = { startMs: day + 18 * H, endMs: day + 19 * H };
  it('moves by a snapped amount and keeps the length', () => {
    expect(moveSpan(span, 50 * M, win)).toEqual({
      startMs: day + 18 * H + 45 * M,
      endMs: day + 19 * H + 45 * M,
    });
    expect(moveSpan(span, -7 * M, win)).toEqual(span);
  });
  it('snaps an odd start to the grid', () => {
    const odd = { startMs: day + 18 * H + 10 * M, endMs: day + 19 * H + 10 * M };
    expect(moveSpan(odd, 0, win).startMs).toBe(day + 18 * H + 15 * M);
  });
  it('stays inside the drawn window', () => {
    expect(moveSpan(span, -20 * H, win)).toEqual({ startMs: day + 6 * H, endMs: day + 7 * H });
    const late = moveSpan(span, 10 * H, win);
    expect(late.endMs).toBeCloseTo(win.winEndMs, 0);
    expect(late.endMs - late.startMs).toBe(H);
  });
});

describe('resizeSpan', () => {
  const span = { startMs: day + 18 * H, endMs: day + 19 * H };
  it('moves the end to a quarter hour', () => {
    expect(resizeSpan(span, 37 * M, win).endMs).toBe(day + 19 * H + 30 * M);
  });
  it('keeps at least 15 minutes', () => {
    expect(resizeSpan(span, -5 * H, win)).toEqual({
      startMs: span.startMs,
      endMs: span.startMs + SNAP_MS,
    });
  });
  it('stops at the end of the window', () => {
    expect(resizeSpan(span, 10 * H, win).endMs).toBeCloseTo(win.winEndMs, 0);
  });
});

describe('hitColumn', () => {
  const cols = [
    { left: 56, right: 184 },
    { left: 184, right: 312 },
    { left: 320, right: 448 },
  ];
  it('finds the column under the pointer', () => {
    expect(hitColumn(60, cols)).toBe(0);
    expect(hitColumn(184, cols)).toBe(1);
    expect(hitColumn(447, cols)).toBe(2);
  });
  it('clamps outside the columns and picks the nearer in a gap', () => {
    expect(hitColumn(0, cols)).toBe(0);
    expect(hitColumn(9999, cols)).toBe(2);
    expect(hitColumn(314, cols)).toBe(1);
    expect(hitColumn(318, cols)).toBe(2);
    expect(hitColumn(10, [])).toBeNull();
    expect(hitColumn(Number.NaN, cols)).toBeNull();
  });
});

describe('taps, changes and what can be dragged', () => {
  it('tells a tap from a drag', () => {
    expect(pastThreshold(2, 3)).toBe(false);
    expect(pastThreshold(3, 4)).toBe(true);
  });
  it('spots a real change', () => {
    const a = { spaceId: 's1', startMs: 1, endMs: 2 };
    expect(isChange(a, { ...a })).toBe(false);
    expect(isChange(a, { ...a, spaceId: 's2' })).toBe(true);
    expect(isChange(a, { ...a, endMs: 3 })).toBe(true);
  });
  it('only drags a booking drawn whole', () => {
    expect(draggableInWindow({ startMs: day + 7 * H, endMs: day + 8 * H }, win)).toBe(true);
    expect(draggableInWindow({ startMs: day - H, endMs: day + 8 * H }, win)).toBe(false);
  });
});
