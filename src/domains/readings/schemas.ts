// Input validation for the readings domain. Mirrors save_reading_type, set_reading_type_status,
// archive_reading_type, apply_starter_reading_types and record_reading in
// supabase/migrations/20261225000300_readings_logs.sql (private.check_reading_type): same limits,
// same rules. The database stays the authority; these schemas reject bad input before it reaches
// an RPC. Strict objects: unknown keys are rejected.
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';

export const MAX_NAME = 100;
export const MAX_UNIT = 20;
export const MAX_NOTE = 500;
export const MAX_TIMES = 24;
export const MIN_EVERY_MINUTES = 15;
export const MAX_EVERY_MINUTES = 720;
export const MIN_GRACE_MINUTES = 5;
export const MAX_GRACE_MINUTES = 240;
export const MAX_DECIMALS = 3;
/** Values (and safe limits) are strictly between these. */
export const VALUE_LIMIT = 1000000;
/** Reading types per location (not archived). */
export const MAX_TYPES_PER_LOCATION = 100;
/** A reading may be dated at most this far back (and never later than now). */
export const BACK_WINDOW_MS = 4 * 60 * 60 * 1000;
/** The database checks its own clock; a phone a little ahead is not refused here. */
export const FUTURE_SLACK_MS = 60 * 1000;

/** The starters of private.starter_reading_keys(), in the order the admin screen lists them. */
export const STARTER_KEYS = [
  'pool_free_chlorine',
  'pool_combined_chlorine',
  'pool_ph',
  'pool_total_alkalinity',
  'pool_water_temperature',
  'food_cooler',
  'food_freezer',
  'food_hot_holding',
] as const;
export type StarterKey = (typeof STARTER_KEYS)[number];

export const SCHEDULE_KINDS = ['none', 'times', 'every'] as const;
export type ScheduleKind = (typeof SCHEDULE_KINDS)[number];

const ID = z.guid('Reload the page and try again');
const optionalId = z.guid('Reload the page and try again').nullable().optional();

const TIME_PATTERN = /^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$/;

/** A time of day as HH:MM or HH:MM:SS, normalised to HH:MM:SS for comparing. */
export function normalizeTime(value: string): string {
  return value.length === 5 ? `${value}:00` : value;
}

const timeOfDay = z.string().refine((v) => TIME_PATTERN.test(v), 'Enter times like 09:00');

const safeValue = z
  .number('A safe value is a number')
  .refine(
    (v) => Number.isFinite(v) && v > -VALUE_LIMIT && v < VALUE_LIMIT,
    'A safe value is between -999999 and 999999',
  );

/** ISO weekdays: 1 (Monday) to 7 (Sunday), 1 to 7 different days. */
export const daysSchema = z
  .array(z.number().int().min(1).max(7), 'Choose 1 to 7 different days')
  .min(1, 'Choose 1 to 7 different days')
  .max(7, 'Choose 1 to 7 different days')
  .refine((d) => new Set(d).size === d.length, 'Choose 1 to 7 different days');

/** save_reading_type: create (no id) or change. The space never changes. */
export const readingTypeSaveSchema = z
  .strictObject({
    location_id: ID,
    name: z.string().refine((v) => {
      const n = charLength(btrim(v));
      return n >= 1 && n <= MAX_NAME;
    }, 'A name needs 1 to 100 characters'),
    unit: z
      .string()
      .nullable()
      .optional()
      .refine(
        (v) => v == null || charLength(btrim(v)) <= MAX_UNIT,
        'A unit has at most 20 characters',
      ),
    min_value: safeValue.nullable(),
    max_value: safeValue.nullable(),
    decimals: z
      .number('Decimals are 0 to 3')
      .int('Decimals are 0 to 3')
      .min(0, 'Decimals are 0 to 3')
      .max(MAX_DECIMALS, 'Decimals are 0 to 3'),
    schedule_kind: z.enum(SCHEDULE_KINDS, 'Choose when readings are due'),
    times: z.array(timeOfDay).nullable(),
    every_minutes: z.number().int().nullable(),
    window_start: timeOfDay.nullable(),
    window_end: timeOfDay.nullable(),
    days: daysSchema.nullable(),
    grace_minutes: z
      .number('The grace time is 5 to 240 minutes')
      .int('The grace time is 5 to 240 minutes')
      .min(MIN_GRACE_MINUTES, 'The grace time is 5 to 240 minutes')
      .max(MAX_GRACE_MINUTES, 'The grace time is 5 to 240 minutes'),
    space_id: optionalId,
    reading_type_id: optionalId,
  })
  .superRefine((v, ctx) => {
    const issue = (message: string) => ctx.addIssue({ code: 'custom', message });
    if (v.min_value !== null && v.max_value !== null && v.min_value > v.max_value) {
      issue('The lowest safe value is above the highest');
    }
    if (v.schedule_kind === 'none') {
      if (
        v.times !== null ||
        v.every_minutes !== null ||
        v.window_start !== null ||
        v.window_end !== null ||
        v.days !== null
      ) {
        issue('With no schedule, leave the times and days empty');
      }
      return;
    }
    if (v.days === null) issue('Choose 1 to 7 different days');
    if (v.schedule_kind === 'times') {
      const times = v.times ?? [];
      if (
        times.length < 1 ||
        times.length > MAX_TIMES ||
        new Set(times.map(normalizeTime)).size !== times.length
      ) {
        issue('Times are 1 to 24 different times of day');
      }
      if (v.every_minutes !== null || v.window_start !== null || v.window_end !== null) {
        issue('Fixed times have no repeat');
      }
      return;
    }
    if (v.times !== null) issue('A repeat has no fixed times');
    if (
      v.every_minutes === null ||
      v.every_minutes < MIN_EVERY_MINUTES ||
      v.every_minutes > MAX_EVERY_MINUTES
    ) {
      issue('Repeat every 15 minutes to 12 hours');
    }
    if (
      v.window_start === null ||
      v.window_end === null ||
      normalizeTime(v.window_start) >= normalizeTime(v.window_end)
    ) {
      issue('The first time must be before the last');
    }
  });

/** set_reading_type_status */
export const readingTypeStatusSchema = z.strictObject({
  reading_type_id: ID,
  status: z.enum(['draft', 'active'], 'Choose in use or draft'),
});

/** archive_reading_type */
export const readingTypeArchiveSchema = z.strictObject({
  reading_type_id: ID,
  archived: z.boolean(),
});

/** apply_starter_reading_types */
export const startersApplySchema = z.strictObject({
  location_id: ID,
  keys: z
    .array(z.enum(STARTER_KEYS, 'Choose starter readings from the list'))
    .min(1, 'Choose starter readings from the list')
    .max(STARTER_KEYS.length, 'Choose starter readings from the list')
    .refine((k) => new Set(k).size === k.length, 'Choose starter readings from the list'),
});

/**
 * record_reading. taken_at is a UTC ISO string; blank means now. Whether a note is required
 * depends on the type's range: see noteRequired in logic.ts (the server action checks it against
 * the type it read, and the database checks again).
 */
export const readingRecordSchema = z.strictObject({
  reading_type_id: ID,
  value: z
    .number('Enter a number')
    .refine((v) => Number.isFinite(v) && v > -VALUE_LIMIT && v < VALUE_LIMIT, 'Enter a number'),
  client_submission_id: z.guid('Reload the page and try again'),
  taken_at: z
    .string()
    .nullable()
    .optional()
    .refine((v) => v == null || !Number.isNaN(Date.parse(v)), 'That time is not valid')
    .refine(
      (v) => v == null || Date.parse(v) <= Date.now() + FUTURE_SLACK_MS,
      'The reading time cannot be in the future.',
    )
    .refine(
      (v) => v == null || Date.parse(v) >= Date.now() - BACK_WINDOW_MS,
      'The reading time is more than 4 hours ago.',
    ),
  action_note: z
    .string()
    .nullable()
    .optional()
    .refine(
      (v) => v == null || charLength(btrim(v)) <= MAX_NOTE,
      'A note can have at most 500 characters',
    ),
  corrects_reading_id: optionalId,
});

/** A local date (YYYY-MM-DD) for the admin day view. */
export const dayParamSchema = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);

export type ReadingTypeSave = z.infer<typeof readingTypeSaveSchema>;
export type ReadingRecord = z.infer<typeof readingRecordSchema>;
export type StartersApply = z.infer<typeof startersApplySchema>;
