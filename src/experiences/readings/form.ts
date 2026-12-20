// Reading the readings forms (staff: record a reading; admin: a reading type). Pure, so it is unit
// tested: the Server Actions pass FormData, the tests pass a plain object. The zod schemas in the
// readings domain do the checking; these only turn form text into the shapes they expect.
import { parseNumber, parseTimesText, type ReadingTypeSave } from '@/domains/readings';
import { zonedLocalToUtc } from '@/lib/time';

export type FormLike = {
  get(name: string): FormDataEntryValue | null;
  getAll(name: string): FormDataEntryValue[];
};

const text = (f: FormLike, name: string): string => {
  const v = f.get(name);
  return typeof v === 'string' ? v : '';
};

/** The repeat choices of the admin form, in minutes. */
export const EVERY_CHOICES: readonly { minutes: number; label: string }[] = [
  { minutes: 15, label: '15 minutes' },
  { minutes: 30, label: '30 minutes' },
  { minutes: 60, label: '1 hour' },
  { minutes: 120, label: '2 hours' },
  { minutes: 180, label: '3 hours' },
  { minutes: 240, label: '4 hours' },
  { minutes: 360, label: '6 hours' },
  { minutes: 480, label: '8 hours' },
  { minutes: 720, label: '12 hours' },
];

export const DAY_CHOICES: readonly { day: number; label: string }[] = [
  { day: 1, label: 'Mon' },
  { day: 2, label: 'Tue' },
  { day: 3, label: 'Wed' },
  { day: 4, label: 'Thu' },
  { day: 5, label: 'Fri' },
  { day: 6, label: 'Sat' },
  { day: 7, label: 'Sun' },
];

/**
 * An admin reading type form to the save_reading_type input (unchecked: the schema checks it).
 * A blank number is null (no limit); junk stays NaN so the schema refuses it. Fields that do not
 * belong to the chosen schedule are dropped, so a switch from "Every" to "At set times" never
 * sends both.
 */
export function readingTypeFromForm(
  f: FormLike,
  ids: { locationId: string; readingTypeId: string | null; spaceId: string | null },
): Record<keyof ReadingTypeSave, unknown> {
  const kind = text(f, 'schedule_kind') || 'none';
  const days = f
    .getAll('days')
    .map((d) => (typeof d === 'string' ? Number(d) : Number.NaN))
    .filter((d) => !Number.isNaN(d));
  const decimals = parseNumber(text(f, 'decimals'));
  const grace = parseNumber(text(f, 'grace_minutes'));
  const every = parseNumber(text(f, 'every_minutes'));
  return {
    location_id: ids.locationId,
    name: text(f, 'name'),
    unit: text(f, 'unit').trim() === '' ? null : text(f, 'unit'),
    min_value: parseNumber(text(f, 'min_value')),
    max_value: parseNumber(text(f, 'max_value')),
    decimals: decimals ?? 0,
    schedule_kind: kind,
    times: kind === 'times' ? parseTimesText(text(f, 'times')) : null,
    every_minutes: kind === 'every' ? every : null,
    window_start: kind === 'every' ? text(f, 'window_start') || null : null,
    window_end: kind === 'every' ? text(f, 'window_end') || null : null,
    days: kind === 'none' ? null : days.length === 0 ? null : days,
    grace_minutes: grace ?? 30,
    space_id: ids.spaceId,
    reading_type_id: ids.readingTypeId,
  };
}

/**
 * The staff form to the record_reading input. "Earlier time" is a local time of today at the
 * location (blank: now, the server's clock). A time later than now is taken as yesterday's, so a
 * reading at 23:50 entered at 00:10 still works; the database refuses anything over 4 hours back.
 */
export function readingFromForm(
  f: FormLike,
  ctx: { nowMs: number; timeZone: string; today: string; yesterday: string },
): {
  reading_type_id: string;
  value: number | null;
  client_submission_id: string;
  taken_at: string | null;
  action_note: string | null;
  corrects_reading_id: string | null;
} {
  const earlier = text(f, 'taken_time').trim();
  let takenAt: string | null = null;
  if (earlier !== '') {
    const today = zonedLocalToUtc(`${ctx.today}T${earlier}`, ctx.timeZone);
    if (today && Date.parse(today) > ctx.nowMs) {
      takenAt = zonedLocalToUtc(`${ctx.yesterday}T${earlier}`, ctx.timeZone);
    } else {
      takenAt = today;
    }
    // Not a time at all: let the schema refuse it.
    if (takenAt === null) takenAt = 'invalid';
  }
  const note = text(f, 'action_note');
  const corrects = text(f, 'corrects_reading_id').trim();
  return {
    reading_type_id: text(f, 'reading_type_id').trim(),
    value: parseNumber(text(f, 'value')),
    client_submission_id: text(f, 'client_submission_id').trim(),
    taken_at: takenAt,
    action_note: note.trim() === '' ? null : note,
    corrects_reading_id: corrects === '' ? null : corrects,
  };
}
