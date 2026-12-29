// What the phone can check about a reading before it keeps it offline: the safe range travels with
// the form. Without this, an out-of-range reading with nothing written under "What was done" would
// be refused hours later, when nobody can say any more what was done. Pure (vitest checks that it
// agrees with noteRequired in the readings domain); the server and the database decide again.
export type ReadingRange = {
  min: number | null;
  max: number | null;
  decimals: number;
  /** The reading type's name, to say which reading a kept one is. */
  name?: string;
};

export const READING_CORRECTION_ONLINE =
  'Fixing a reading needs a connection. Do it when you are back online.';
export const READING_NEEDS_NUMBER = 'Enter a number.';
export const READING_NEEDS_CHOICE = 'Choose a reading from the list.';
export const READING_TOO_OLD =
  'That time is more than 4 hours ago, or later than now. Check it, or write the reading on paper.';
export const READING_NEEDS_NOTE = 'Out of range: say what was done.';

function round(value: number, decimals: number): number {
  const f = 10 ** decimals;
  const rounded = Math.round(Math.abs(value) * f + 1e-9) / f;
  return value < 0 ? -rounded : rounded;
}

/** Minutes since midnight on the location's clock, or null when the zone is unknown. */
function minutesAt(nowMs: number, timeZone: string): number | null {
  try {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone,
      hour: '2-digit',
      minute: '2-digit',
      hourCycle: 'h23',
    }).formatToParts(new Date(nowMs));
    const n = (type: string) => Number(parts.find((p) => p.type === type)?.value);
    return n('hour') * 60 + n('minute');
  } catch {
    return null;
  }
}

/**
 * How far a typed time may be later than the moment Save was pressed and still mean "just now": the
 * wall clock and the phone rarely agree to the minute. Used by the server as well.
 */
export const TYPED_TIME_SLACK_MINUTES = 10;

/** A typed "taken at" 4 hours back or more (a time later than now counts as yesterday's). */
function tooOld(time: string, clock: { nowMs: number; timeZone: string }): boolean {
  const m = /^(\d{2}):(\d{2})/.exec(time);
  const now = minutesAt(clock.nowMs, clock.timeZone);
  if (!m || now === null) return false;
  const back = (now - (Number(m[1]) * 60 + Number(m[2])) + 1440) % 1440;
  return back >= 240 && back < 1440 - TYPED_TIME_SLACK_MINUTES;
}

/** Why this reading cannot be kept as typed, or null. */
export function readingProblem(
  value: (name: string) => string,
  ranges: Readonly<Record<string, ReadingRange>>,
  clock: { nowMs: number; timeZone: string },
): string | null {
  if (value('corrects_reading_id').trim() !== '') return READING_CORRECTION_ONLINE;
  const id = value('reading_type_id').trim();
  const range = Object.hasOwn(ranges, id) ? ranges[id] : undefined;
  if (!range) return READING_NEEDS_CHOICE;
  const typed = value('value').trim().replace(',', '.');
  if (!/^-?\d+(\.\d+)?$/.test(typed)) return READING_NEEDS_NUMBER;
  if (tooOld(value('taken_time').trim(), clock)) return READING_TOO_OLD;
  const v = round(Number(typed), range.decimals);
  const out = (range.min !== null && v < range.min) || (range.max !== null && v > range.max);
  return out && value('action_note').trim() === '' ? READING_NEEDS_NOTE : null;
}
