// Input validation for the scheduling domain (the facility schedule). Mirrors the RPCs of
// supabase/migrations/20261211000100_facility_schedule.sql (create_booking, update_booking,
// cancel_booking, create_booking_series, cancel_booking_series, find_free_spaces,
// save_booking_task_template, archive_booking_task_template, save_coverage_rule,
// archive_coverage_rule): same limits. The database stays the authority; these schemas reject bad
// input before it reaches an RPC. Strict objects: unknown keys are rejected. Messages are plain
// sentences that never repeat what was typed: a contact name and note are personal free text.
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';

export const BOOKING_KINDS = [
  'practice',
  'game',
  'rental',
  'program',
  'event',
  'maintenance',
  'other',
] as const;
export type BookingKind = (typeof BOOKING_KINDS)[number];

export const MAX_TITLE = 200;
export const MAX_CONTACT_NAME = 200;
export const MAX_CONTACT_NOTE = 500;
export const MAX_BUFFER_MINUTES = 240;
export const MAX_BOOKING_MINUTES = 24 * 60;
export const MAX_SERIES_WEEKS = 52;
export const MAX_SERIES_BOOKINGS = 400;
export const MAX_TASK_OFFSET_MINUTES = 1440;
export const MAX_TASKS_PER_KIND = 5;
export const MIN_STAFF_MAX = 20;
export const MAX_GAP_WINDOW_DAYS = 31;

/** private.no_card_number: 13 or more digits, spaces and hyphens allowed between them. */
const CARD_NUMBER = /([0-9][ -]?){13,}/;
export function looksLikeCardNumber(value: string): boolean {
  return CARD_NUMBER.test(value);
}

const ID = z.guid('Reload the page and try again');
const optionalId = z.guid('Reload the page and try again').nullable().optional();
const kind = z.enum(BOOKING_KINDS, 'Choose a kind of booking');
const instant = z.string().refine((v) => !Number.isNaN(Date.parse(v)), 'That time is not valid');
const dateOnly = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}$/, 'That date is not valid')
  .refine((v) => {
    const ms = Date.parse(`${v}T00:00:00Z`);
    return !Number.isNaN(ms) && new Date(ms).toISOString().slice(0, 10) === v;
  }, 'That date is not valid');
const minutes = (message: string) =>
  z.number(message).int(message).min(0, message).max(MAX_BUFFER_MINUTES, message);
const bufferMinutes = minutes('Setup and cleanup are 0 to 240 minutes');

function text(min: number, max: number, message: string) {
  return z.string().refine((v) => {
    const n = charLength(btrim(v));
    return n >= min && n <= max;
  }, message);
}

/** A contact name: blank or null means none. */
const contactName = z
  .string()
  .nullable()
  .optional()
  .refine(
    (v) => v == null || charLength(btrim(v)) <= MAX_CONTACT_NAME,
    'A contact name has at most 200 characters',
  )
  .refine((v) => v == null || !looksLikeCardNumber(v), 'Do not enter card or account numbers');
const contactNote = z
  .string()
  .nullable()
  .optional()
  .refine(
    (v) => v == null || charLength(btrim(v)) <= MAX_CONTACT_NOTE,
    'A contact note has at most 500 characters',
  )
  .refine((v) => v == null || !looksLikeCardNumber(v), 'Do not enter card or account numbers');

const timeRange = (v: { start_at: string; end_at: string }) =>
  Date.parse(v.end_at) > Date.parse(v.start_at);
const RANGE_MESSAGE = 'A booking ends after it starts';
const withinDay = (v: { start_at: string; end_at: string }) =>
  Date.parse(v.end_at) - Date.parse(v.start_at) <= MAX_BOOKING_MINUTES * 60_000;
const DAY_MESSAGE = 'A booking lasts at most 24 hours';

/** create_booking. start_at / end_at are UTC ISO strings. */
export const bookingCreateSchema = z
  .strictObject({
    location_id: ID,
    space_id: ID,
    title: text(1, MAX_TITLE, 'A title needs 1 to 200 characters'),
    kind,
    start_at: instant,
    end_at: instant,
    client_submission_id: ID,
    setup_minutes: bufferMinutes,
    cleanup_minutes: bufferMinutes,
    contact_name: contactName,
    contact_note: contactNote,
    override: z.boolean().optional(),
  })
  .refine(timeRange, { message: RANGE_MESSAGE, path: ['end_at'] })
  .refine(withinDay, { message: DAY_MESSAGE, path: ['end_at'] });

/** update_booking: a full replace (the kind never changes). */
export const bookingUpdateSchema = z
  .strictObject({
    booking_id: ID,
    space_id: ID,
    title: text(1, MAX_TITLE, 'A title needs 1 to 200 characters'),
    start_at: instant,
    end_at: instant,
    setup_minutes: bufferMinutes,
    cleanup_minutes: bufferMinutes,
    contact_name: contactName,
    contact_note: contactNote,
    override: z.boolean().optional(),
  })
  .refine(timeRange, { message: RANGE_MESSAGE, path: ['end_at'] })
  .refine(withinDay, { message: DAY_MESSAGE, path: ['end_at'] });

export const bookingCancelSchema = z.strictObject({ booking_id: ID });

const days = z
  .array(z.number().int().min(1).max(7), 'Choose days of the week')
  .min(1, 'Choose days of the week')
  .max(7, 'Choose days of the week')
  .refine((v) => new Set(v).size === v.length, 'Choose days of the week');

const TIME_OF_DAY = /^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$/;

/** The number of days from `a` to `b` (both YYYY-MM-DD), calendar arithmetic. */
export function daysBetween(a: string, b: string): number {
  return Math.round((Date.parse(`${b}T00:00:00Z`) - Date.parse(`${a}T00:00:00Z`)) / 86_400_000);
}

/** create_booking_series. start_time is local to the location (HH:MM); dates are local dates. */
export const seriesCreateSchema = z
  .strictObject({
    location_id: ID,
    space_id: ID,
    title: text(1, MAX_TITLE, 'A title needs 1 to 200 characters'),
    kind,
    days_of_week: days,
    start_time: z.string().regex(TIME_OF_DAY, 'Choose a start time'),
    duration_minutes: z
      .number('A booking lasts 1 to 1440 minutes')
      .int('A booking lasts 1 to 1440 minutes')
      .min(1, 'A booking lasts 1 to 1440 minutes')
      .max(MAX_BOOKING_MINUTES, 'A booking lasts 1 to 1440 minutes'),
    starts_on: dateOnly,
    ends_on: dateOnly,
    client_submission_id: ID,
    setup_minutes: bufferMinutes,
    cleanup_minutes: bufferMinutes,
    contact_name: contactName,
    contact_note: contactNote,
    skip_conflicts: z.boolean().optional(),
    override: z.boolean().optional(),
  })
  .refine((v) => v.ends_on >= v.starts_on, {
    message: 'A series ends on or after its first day',
    path: ['ends_on'],
  })
  .refine((v) => daysBetween(v.starts_on, v.ends_on) < MAX_SERIES_WEEKS * 7, {
    message: 'A series spans at most 52 weeks',
    path: ['ends_on'],
  });

/** cancel_booking_series: from a local date on. */
export const seriesCancelSchema = z.strictObject({ series_id: ID, from: dateOnly });

/** find_free_spaces */
export const freeSpacesSchema = z
  .strictObject({
    location_id: ID,
    start_at: instant,
    end_at: instant,
    setup_minutes: bufferMinutes.optional(),
    cleanup_minutes: bufferMinutes.optional(),
  })
  .refine(timeRange, { message: RANGE_MESSAGE, path: ['end_at'] })
  .refine(withinDay, { message: DAY_MESSAGE, path: ['end_at'] });

/** save_booking_task_template: create (no id) or change anchor and offset. */
export const taskTemplateSaveSchema = z.strictObject({
  location_id: ID,
  booking_kind: kind,
  task_template_id: ID,
  anchor: z.enum(['before_start', 'after_end'], 'Choose before the start or after the end'),
  offset_minutes: z
    .number('The offset is 0 to 1440 minutes')
    .int('The offset is 0 to 1440 minutes')
    .min(0, 'The offset is 0 to 1440 minutes')
    .max(MAX_TASK_OFFSET_MINUTES, 'The offset is 0 to 1440 minutes'),
  booking_task_template_id: optionalId,
});

export const taskTemplateArchiveSchema = z.strictObject({
  booking_task_template_id: ID,
  archived: z.boolean(),
});

/** save_coverage_rule: a space or a kind of space, not both. */
export const coverageRuleSaveSchema = z
  .strictObject({
    location_id: ID,
    position_id: ID,
    min_staff: z
      .number('The minimum is 1 to 20 people')
      .int('The minimum is 1 to 20 people')
      .min(1, 'The minimum is 1 to 20 people')
      .max(MIN_STAFF_MAX, 'The minimum is 1 to 20 people'),
    booking_kind: kind.nullable().optional(),
    space_id: optionalId,
    space_kind_id: optionalId,
    rule_id: optionalId,
  })
  .refine((v) => !(v.space_id && v.space_kind_id), {
    message: 'Choose a space or a kind of space, not both',
    path: ['space_id'],
  });

export const coverageRuleArchiveSchema = z.strictObject({ rule_id: ID, archived: z.boolean() });

/** coverage_gaps: at most 31 days. */
export const coverageGapsSchema = z
  .strictObject({ location_id: ID, from: instant, to: instant })
  .refine((v) => Date.parse(v.to) > Date.parse(v.from), { message: 'That window is not valid' })
  .refine((v) => Date.parse(v.to) - Date.parse(v.from) <= MAX_GAP_WINDOW_DAYS * 86_400_000, {
    message: 'Look at most 31 days at a time',
  });

export type BookingCreate = z.infer<typeof bookingCreateSchema>;
export type BookingUpdate = z.infer<typeof bookingUpdateSchema>;
export type SeriesCreate = z.infer<typeof seriesCreateSchema>;
export type SeriesCancel = z.infer<typeof seriesCancelSchema>;
export type FreeSpacesQuery = z.infer<typeof freeSpacesSchema>;
export type TaskTemplateSave = z.infer<typeof taskTemplateSaveSchema>;
export type CoverageRuleSave = z.infer<typeof coverageRuleSaveSchema>;

/**
 * A drag in the day view (move_booking): which booking, the space it was dropped on and its new
 * start and end, as the browser's Date#toISOString writes them (UTC). Nothing else: the database
 * keeps every other field from the booking.
 */
export const bookingMoveSchema = z.strictObject({
  booking_id: ID,
  space_id: ID,
  start_at: z.iso.datetime({ offset: false, message: 'That time is not valid' }),
  end_at: z.iso.datetime({ offset: false, message: 'That time is not valid' }),
});
export type BookingMove = z.infer<typeof bookingMoveSchema>;
