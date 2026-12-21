// Pure parsing of the billing form fields (kept out of the 'use server' files, which may export
// only async functions). Money is typed in dollars and becomes whole cents here with string
// arithmetic; the domain schemas then check every limit. Nothing here logs or repeats a note.
import {
  parseDollarsToCents,
  parsePercentToBasisPoints,
  parseQuantityToMilli,
} from '@/domains/billing';

export const BAD_MONEY = 'Enter an amount in dollars, like 125.50.';
export const BAD_QUANTITY = 'Enter a quantity like 2 or 1.5.';

/** A text box value or null when blank. */
export function blankToNull(text: string): string | null {
  const t = text.trim();
  return t === '' ? null : t;
}

/** Dollars from a text box: cents, or null when it is not an amount. Blank is null too. */
export function centsOrNull(text: string): number | null {
  return parseDollarsToCents(text);
}

/** A whole number from a text box; NaN (refused by the schema) for anything else. */
export function wholeNumber(text: string): number {
  const t = text.trim();
  return /^\d{1,5}$/.test(t) ? Number(t) : Number.NaN;
}

export function quantityOrNull(text: string): number | null {
  return parseQuantityToMilli(text);
}

export function basisPointsOrNaN(text: string): number {
  const bp = parsePercentToBasisPoints(text);
  return bp === null ? Number.NaN : bp;
}

/** Checkbox values of one name, as ISO weekday numbers 1..7 (Monday is 1, Sunday is 7). */
export function weekdays(values: FormDataEntryValue[]): number[] {
  return values.filter((v): v is string => typeof v === 'string' && /^[1-7]$/.test(v)).map(Number);
}
