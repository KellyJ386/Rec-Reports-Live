// Pure parsing for the public link forms (kept out of the 'use server' file). Unit tested.
import { DEFAULT_DAYS_AHEAD } from '@/domains/scheduling';

/** Days ahead from the text box: blank is the default (14); anything not a whole number is NaN. */
export function readLinkDays(text: string): number {
  const t = text.trim();
  if (t === '') return DEFAULT_DAYS_AHEAD;
  return /^\d{1,3}$/.test(t) ? Number(t) : Number.NaN;
}
