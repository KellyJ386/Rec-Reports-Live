// Which part of the day the day view draws: from 6 AM to 10 PM, widened to the first and last
// booking (setup and cleanup included), so an empty early morning does not fill a phone screen.
import type { DayLayout } from '@/domains/scheduling';

const FIRST_HOUR = 6;
const LAST_HOUR = 22;

/** Start and end of the drawn window, in percent of the local day, on whole hours. */
export function dayWindow(layout: Pick<DayLayout, 'columns' | 'hours'>): {
  startPct: number;
  endPct: number;
} {
  const marks = layout.hours.map((h) => h.topPct);
  if (marks.length === 0) return { startPct: 0, endPct: 100 };
  let start = marks[Math.min(FIRST_HOUR, marks.length - 1)] ?? 0;
  let end = marks[LAST_HOUR] ?? 100;
  for (const c of layout.columns) {
    for (const b of c.blocks) {
      start = Math.min(start, b.holdTopPct);
      end = Math.max(end, b.holdTopPct + b.holdHeightPct);
    }
  }
  // Round out to the hour marks around the window.
  const before = marks.filter((m) => m <= start + 1e-9);
  const startPct = before.length > 0 ? (before[before.length - 1] as number) : 0;
  const endPct = marks.find((m) => m >= end - 1e-9) ?? 100;
  return { startPct, endPct: Math.min(100, Math.max(endPct, startPct + 1)) };
}

/** Where now falls in the day, in percent, or null when now is outside it. */
export function nowInDay(nowMs: number, bounds: { start: string; end: string }): number | null {
  const s = Date.parse(bounds.start);
  const e = Date.parse(bounds.end);
  if (!(e > s) || nowMs < s || nowMs >= e) return null;
  return ((nowMs - s) / (e - s)) * 100;
}
