// Input validation for the headcounts domain. Mirrors save_headcount_point,
// archive_headcount_point and record_headcount in
// supabase/migrations/20261210000100_daily_log_headcounts_admin_home.sql and
// private.valid_count_times: same limits. The database stays the authority; these schemas reject
// bad input before it reaches an RPC. Strict objects: unknown keys are rejected.
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';

export const MAX_COUNT = 100000;
export const MAX_NOTE = 500;
export const MAX_POINT_LABEL = 100;
export const MAX_POINT_TIMES = 24;
/** Active counting points per location. */
export const MAX_POINTS_PER_LOCATION = 100;
/** A count may be dated at most this far ahead and back (the database checks its own clock). */
export const FUTURE_SLACK_MS = 5 * 60 * 1000;
export const PAST_LIMIT_MS = 7 * 24 * 60 * 60 * 1000;

const ID = z.guid('Reload the page and try again');
const optionalId = z.guid('Reload the page and try again').nullable().optional();

function text(min: number, max: number, message: string) {
  return z.string().refine((v) => {
    const n = charLength(btrim(v));
    return n >= min && n <= max;
  }, message);
}

const TIME_PATTERN = /^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$/;

/** A time of day as HH:MM or HH:MM:SS, normalised to HH:MM:SS for comparing. */
export function normalizeTime(value: string): string {
  return value.length === 5 ? `${value}:00` : value;
}

const timeOfDay = z.string().refine((v) => TIME_PATTERN.test(v), 'Enter times like 09:00');

/** The times of day to count at a point: 1 to 24 different times, or none (any time). */
export const countTimesSchema = z
  .array(timeOfDay, 'Times are 1 to 24 different times of day')
  .min(1, 'Times are 1 to 24 different times of day')
  .max(MAX_POINT_TIMES, 'Times are 1 to 24 different times of day')
  .refine(
    (list) => new Set(list.map(normalizeTime)).size === list.length,
    'Times are 1 to 24 different times of day',
  );

/** record_headcount. counted_at is a UTC ISO string; blank means now. */
export const countRecordSchema = z.strictObject({
  location_id: ID,
  space_id: ID,
  count: z
    .number('A count is a whole number from 0 to 100000')
    .int('A count is a whole number from 0 to 100000')
    .min(0, 'A count is a whole number from 0 to 100000')
    .max(MAX_COUNT, 'A count is a whole number from 0 to 100000'),
  client_submission_id: z.guid('Reload the page and try again'),
  counted_at: z
    .string()
    .nullable()
    .optional()
    .refine((v) => v == null || !Number.isNaN(Date.parse(v)), 'That time is not valid')
    .refine(
      (v) => v == null || Date.parse(v) <= Date.now() + FUTURE_SLACK_MS,
      'The count time cannot be in the future',
    )
    .refine(
      (v) => v == null || Date.parse(v) >= Date.now() - PAST_LIMIT_MS,
      'The count time is more than 7 days ago',
    ),
  point_id: optionalId,
  note: z
    .string()
    .nullable()
    .optional()
    .refine(
      (v) => v == null || charLength(btrim(v)) <= MAX_NOTE,
      'A note can have at most 500 characters',
    ),
});

/** save_headcount_point: create (no id) or change. The space never changes. */
export const pointSaveSchema = z.strictObject({
  location_id: ID,
  space_id: ID,
  label: text(1, MAX_POINT_LABEL, 'A label needs 1 to 100 characters'),
  times: countTimesSchema.nullable().optional(),
  point_id: optionalId,
});

/** archive_headcount_point */
export const pointArchiveSchema = z.strictObject({
  point_id: ID,
  archived: z.boolean(),
});

export type CountRecord = z.infer<typeof countRecordSchema>;
export type PointSave = z.infer<typeof pointSaveSchema>;
