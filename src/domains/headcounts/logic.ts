// Pure helpers for headcounts: the bounds of "today" at a location, and times of day typed as a
// list ("09:00, 12:30") and shown back.
import { addDays, utcToZonedLocal, zonedLocalToUtc } from '@/lib/time';
import { normalizeTime } from './schemas';

/** The UTC instants that start and end the local day at a location (end is exclusive). */
export function dayBoundsUtc(
  nowMs: number,
  timeZone: string,
): { start: string; end: string } | null {
  const date = utcToZonedLocal(new Date(nowMs).toISOString(), timeZone).slice(0, 10);
  const next = addDays(date, 1);
  if (!date || !next) return null;
  const start = zonedLocalToUtc(`${date}T00:00`, timeZone);
  const end = zonedLocalToUtc(`${next}T00:00`, timeZone);
  return start && end ? { start, end } : null;
}

/**
 * Times typed as "09:00, 12:30" (commas, spaces or new lines) to a list. Blank gives null (any
 * time). A time that is not HH:MM is kept as typed so the schema refuses it with a plain message.
 */
export function parseTimesText(text: string): string[] | null {
  const parts = text
    .split(/[\s,;]+/)
    .map((p) => p.trim())
    .filter((p) => p !== '');
  return parts.length === 0 ? null : parts;
}

/** Stored times (HH:MM:SS) shown as HH:MM, in time order. */
export function timesLabel(times: readonly string[] | null | undefined): string {
  if (!times || times.length === 0) return 'Any time';
  return [...times]
    .map(normalizeTime)
    .sort()
    .map((t) => t.slice(0, 5))
    .join(', ');
}

/** "120 of 100" for a count above capacity; just the number otherwise. */
export function countText(count: number, capacity: number | null, over: boolean): string {
  return over && capacity !== null ? `${count} (capacity ${capacity})` : String(count);
}
