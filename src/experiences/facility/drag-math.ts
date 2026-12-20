// Pure geometry for dragging a booking in the day view: pixels to time, snapping to 15 minutes
// of the local day, keeping the booking inside the drawn day window, and which space column a
// pointer is over. No DOM and no imports, so it is unit tested directly and runs in the browser.

export const SNAP_MS = 15 * 60_000;
/** The longest booking the database takes (24 hours). */
export const MAX_BOOKING_MS = 24 * 60 * 60_000;
/** How far a mouse or pen moves before a press becomes a drag (a smaller move is a tap). */
export const DRAG_THRESHOLD_PX = 5;

/** The drawn part of one local day, as instants. */
export type DayWindowMs = {
  /** Local midnight that starts the day: the snap grid counts from here. */
  dayStartMs: number;
  /** The first and last instant drawn. */
  winStartMs: number;
  winEndMs: number;
};

export type Span = { startMs: number; endMs: number };

/** The window in instants from the day bounds and the drawn percents (dayWindow). */
export function windowMs(
  bounds: { start: string; end: string },
  pct: { startPct: number; endPct: number },
): DayWindowMs | null {
  const s = Date.parse(bounds.start);
  const e = Date.parse(bounds.end);
  if (!(e > s)) return null;
  const len = e - s;
  return {
    dayStartMs: s,
    winStartMs: s + (pct.startPct / 100) * len,
    winEndMs: s + (pct.endPct / 100) * len,
  };
}

/** A vertical pointer move in pixels as a length of time, for a column `heightPx` tall. */
export function pxToMs(dyPx: number, heightPx: number, win: DayWindowMs): number {
  if (!(heightPx > 0) || !Number.isFinite(dyPx)) return 0;
  return (dyPx / heightPx) * (win.winEndMs - win.winStartMs);
}

/** An instant as a percent of the drawn window from its top. */
export function msToWindowPct(ms: number, win: DayWindowMs): number {
  const span = win.winEndMs - win.winStartMs;
  return span > 0 ? ((ms - win.winStartMs) / span) * 100 : 0;
}

/** The nearest quarter hour of the local day (counted from local midnight). */
export function snapMs(ms: number, dayStartMs: number, step: number = SNAP_MS): number {
  return dayStartMs + Math.round((ms - dayStartMs) / step) * step;
}

const clamp = (v: number, lo: number, hi: number) => Math.min(Math.max(v, lo), hi);

/**
 * Where a booking lands when moved by `deltaMs`: the start snaps to a quarter hour, the length
 * stays the same, and the booking stays inside the drawn window.
 */
export function moveSpan(span: Span, deltaMs: number, win: DayWindowMs): Span {
  const length = span.endMs - span.startMs;
  const latest = Math.max(win.winStartMs, win.winEndMs - length);
  const start = clamp(snapMs(span.startMs + deltaMs, win.dayStartMs), win.winStartMs, latest);
  return { startMs: start, endMs: start + length };
}

/**
 * Where a booking ends when its bottom edge is dragged by `deltaMs`: the end snaps to a quarter
 * hour, the booking lasts at least 15 minutes and at most 24 hours, and the end stays inside the
 * drawn window (unless 15 minutes would not fit, then it is the shortest booking).
 */
export function resizeSpan(span: Span, deltaMs: number, win: DayWindowMs): Span {
  const shortest = span.startMs + SNAP_MS;
  const longest = Math.max(shortest, Math.min(win.winEndMs, span.startMs + MAX_BOOKING_MS));
  const end = clamp(snapMs(span.endMs + deltaMs, win.dayStartMs), shortest, longest);
  return { startMs: span.startMs, endMs: end };
}

/**
 * Which column (by index) a pointer at `x` is over. Left of the first column is the first, right
 * of the last is the last, and a gap between two goes to the nearer one. Null with no columns.
 */
export function hitColumn(
  x: number,
  columns: readonly { left: number; right: number }[],
): number | null {
  if (columns.length === 0 || !Number.isFinite(x)) return null;
  let best = 0;
  let bestDistance = Infinity;
  for (let i = 0; i < columns.length; i++) {
    const c = columns[i] as { left: number; right: number };
    if (x >= c.left && x < c.right) return i;
    const d = x < c.left ? c.left - x : x - c.right;
    if (d < bestDistance) {
      bestDistance = d;
      best = i;
    }
  }
  return best;
}

/** True once a press has moved far enough to be a drag rather than a tap. */
export function pastThreshold(
  dx: number,
  dy: number,
  threshold: number = DRAG_THRESHOLD_PX,
): boolean {
  return dx * dx + dy * dy >= threshold * threshold;
}

/** True when a drop would change the booking (a different space or time). */
export function isChange(
  from: Span & { spaceId: string },
  to: Span & { spaceId: string },
): boolean {
  return from.spaceId !== to.spaceId || from.startMs !== to.startMs || from.endMs !== to.endMs;
}

/** A booking can be dragged when its own time lies inside the drawn window. */
export function draggableInWindow(span: Span, win: DayWindowMs): boolean {
  return span.startMs >= win.winStartMs && span.endMs <= win.winEndMs && span.endMs > span.startMs;
}
