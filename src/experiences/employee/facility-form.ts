// Pure parsing of the facility schedule form fields (kept out of the 'use server' files, which may
// export only async functions). Times are typed in the time zone of the location and turned into
// UTC here; the domain schemas then check every limit. Nothing here logs or repeats a contact.
import { z } from 'zod';
import { zonedLocalToUtc } from '@/lib/time';
import { publicTitleSchema } from '@/domains/scheduling';

/** What a form gives: one value, or every value of a repeated field (the day checkboxes). */
export type Fields = {
  get(name: string): string;
  all(name: string): string[];
};

export function fieldsOf(formData: FormData): Fields {
  const text = (v: FormDataEntryValue) => (typeof v === 'string' ? v : '');
  return {
    get: (name) => text(formData.get(name) ?? ''),
    all: (name) => formData.getAll(name).map(text),
  };
}

export type Parsed<T> = { ok: true; value: T } | { ok: false; message: string };

/** A whole number of minutes from the text box. Blank is `blank`; anything else that is not a whole number is NaN. */
export function parseMinutes(text: string, blank = 0): number {
  const t = text.trim();
  if (t === '') return blank;
  return /^\d{1,5}$/.test(t) ? Number(t) : Number.NaN;
}

/** Day checkboxes ("1" Monday to "7" Sunday) as sorted, distinct numbers; null when any value is not a day. */
export function parseDays(values: readonly string[]): number[] | null {
  const days = new Set<number>();
  for (const v of values) {
    if (!/^[1-7]$/.test(v.trim())) return null;
    days.add(Number(v));
  }
  return [...days].sort((a, b) => a - b);
}

/** A blank text box means "none". */
export function blankToNull(text: string): string | null {
  const t = text.trim();
  return t === '' ? null : t;
}

export type CommonFields = {
  title: string;
  space_id: string;
  setup_minutes: number;
  cleanup_minutes: number;
  contact_name: string | null;
  contact_note: string | null;
  override: boolean;
};

/** The fields every booking form has. The kind is read separately (an edit never changes it). */
export function readCommon(f: Fields): CommonFields {
  return {
    title: f.get('title'),
    space_id: f.get('space_id').trim(),
    setup_minutes: parseMinutes(f.get('setup_minutes')),
    cleanup_minutes: parseMinutes(f.get('cleanup_minutes')),
    contact_name: blankToNull(f.get('contact_name')),
    contact_note: blankToNull(f.get('contact_note')),
    override: f.get('override') === 'yes',
  };
}

/**
 * The public name (shown on the public schedule, feed and display board; blank shows "Booked").
 * Read apart from the other fields: it is saved by its own RPC after the booking is written.
 */
export function readPublicTitle(f: Fields): Parsed<string | null> {
  const parsed = publicTitleSchema.safeParse(f.get('public_title'));
  if (!parsed.success)
    return { ok: false, message: parsed.error.issues[0]?.message ?? 'Check the public name.' };
  return { ok: true, value: parsed.data };
}

/** The start and end of a one-off booking, typed as local date and time. */
export function readOneOff(
  f: Fields,
  timeZone: string,
): Parsed<{ start_at: string; end_at: string }> {
  const start = zonedLocalToUtc(f.get('start').trim(), timeZone);
  if (!start) return { ok: false, message: 'Enter when it starts.' };
  const end = zonedLocalToUtc(f.get('end').trim(), timeZone);
  if (!end) return { ok: false, message: 'Enter when it ends.' };
  return { ok: true, value: { start_at: start, end_at: end } };
}

export type WeeklyFields = {
  days_of_week: number[];
  start_time: string;
  duration_minutes: number;
  starts_on: string;
  ends_on: string;
  skip_conflicts: boolean;
};

/** The weekly pattern: days, local start time, length, first and last day. */
export function readWeekly(f: Fields): Parsed<WeeklyFields> {
  const days = parseDays(f.all('day'));
  if (!days || days.length === 0)
    return { ok: false, message: 'Choose one or more days of the week.' };
  const startTime = f.get('start_time').trim();
  if (startTime === '') return { ok: false, message: 'Choose a start time.' };
  return {
    ok: true,
    value: {
      days_of_week: days,
      start_time: startTime.length === 5 ? `${startTime}:00` : startTime,
      duration_minutes: parseMinutes(f.get('duration_minutes'), Number.NaN),
      starts_on: f.get('starts_on').trim(),
      ends_on: f.get('ends_on').trim(),
      skip_conflicts: f.get('skip_conflicts') === 'yes',
    },
  };
}

const GUID = z.guid();

/** A booking id from a hidden field, or null. */
export function readId(f: Fields, name: string): string | null {
  const parsed = GUID.safeParse(f.get(name).trim());
  return parsed.success ? parsed.data : null;
}

/** The first and last minute of a free-space search: start, then a length in minutes or an end. */
export function readSearchRange(
  f: Fields,
  timeZone: string,
): Parsed<{ start_at: string; end_at: string; setup_minutes: number; cleanup_minutes: number }> {
  const range = readOneOff(f, timeZone);
  if (!range.ok) return range;
  return {
    ok: true,
    value: {
      ...range.value,
      setup_minutes: parseMinutes(f.get('setup_minutes')),
      cleanup_minutes: parseMinutes(f.get('cleanup_minutes')),
    },
  };
}
