// Input validation for the time clock (Phase 5c). Mirrors the RPCs of
// supabase/migrations/20261213000100_time_clock.sql and 20261213000200_time_clock_review_fixes.sql
// (clock_out takes the punch id; a missed punch needs a clock-out): same limits. The database stays the authority
// (it also checks that a time is not in the future, at most a year back, and that punches never
// overlap); these schemas reject bad input before it reaches an RPC. Strict objects: unknown keys
// are rejected. Messages never repeat what was typed: a fix reason is free text.
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';

export const MAX_BREAK_MINUTES = 480;
export const MAX_REASON = 500;
/** A punch is at most this long (clock-out after clock-in). */
export const MAX_PUNCH_HOURS = 24;
/** my_punches reads at most this many days at once. */
export const MAX_RANGE_DAYS = 31;

const ID = z.guid('Reload the page and try again');

const dateOnly = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}$/, 'That date is not valid')
  .refine((v) => {
    const ms = Date.parse(`${v}T00:00:00Z`);
    return !Number.isNaN(ms) && new Date(ms).toISOString().slice(0, 10) === v;
  }, 'That date is not valid');

/** An instant (ISO text with a zone), as the server builds it from the local time typed. */
const instant = z
  .string('That time is not valid')
  .refine(
    (v) => /[zZ]|[+-]\d{2}:?\d{2}$/.test(v) && !Number.isNaN(Date.parse(v)),
    'That time is not valid',
  );

/** A clock-out the admin must enter (a missed punch is always closed). */
const requiredOut = z
  .string('Enter the clock-out time.')
  .refine(
    (v) => /[zZ]|[+-]\d{2}:?\d{2}$/.test(v) && !Number.isNaN(Date.parse(v)),
    'That time is not valid',
  );

const breakMinutes = z
  .number('A break is 0 to 480 minutes')
  .int('A break is 0 to 480 minutes')
  .min(0, 'A break is 0 to 480 minutes')
  .max(MAX_BREAK_MINUTES, 'A break is 0 to 480 minutes');

const reason = z.string('Say why (1 to 500 characters)').refine((v) => {
  const n = charLength(btrim(v));
  return n >= 1 && n <= MAX_REASON;
}, 'Say why (1 to 500 characters)');

function timesInOrder(
  v: { clock_in_at: string; clock_out_at: string | null; break_minutes: number },
  ctx: z.RefinementCtx,
) {
  if (v.clock_out_at === null) {
    if (v.break_minutes !== 0) {
      ctx.addIssue({ code: 'custom', message: 'A break is entered at clock-out. Leave it at 0.' });
    }
    return;
  }
  const minutes = (Date.parse(v.clock_out_at) - Date.parse(v.clock_in_at)) / 60000;
  if (minutes <= 0) {
    ctx.addIssue({ code: 'custom', message: 'Clock-out must be after clock-in.' });
  } else if (minutes > MAX_PUNCH_HOURS * 60) {
    ctx.addIssue({ code: 'custom', message: 'A punch is at most 24 hours long.' });
  } else if (v.break_minutes >= minutes) {
    ctx.addIssue({ code: 'custom', message: 'The break must be shorter than the time worked.' });
  }
}

/**
 * One position read at the tap (slice 5e, docs/plans/timesheets-and-kiosk.md section 5). Raw
 * coordinates go to the server for one call and are never stored; the database keeps only the
 * result and the distance. All three are optional: a phone that cannot say where it is sends none.
 */
export const geoReadingSchema = z.strictObject({
  latitude: z.number().min(-90).max(90).nullable().optional(),
  longitude: z.number().min(-180).max(180).nullable().optional(),
  accuracy_m: z.number().min(0).max(100000).nullable().optional(),
});
export type GeoReading = z.infer<typeof geoReadingSchema>;

export const clockInSchema = z.strictObject({
  location_id: ID,
  shift_id: ID.nullable().optional(),
  client_submission_id: ID,
  ...geoReadingSchema.shape,
});
export type ClockIn = z.infer<typeof clockInSchema>;

export const clockOutSchema = z.strictObject({
  punch_id: ID,
  break_minutes: breakMinutes,
  client_submission_id: ID,
  ...geoReadingSchema.shape,
});
export type ClockOut = z.infer<typeof clockOutSchema>;

export const punchFixSchema = z
  .strictObject({
    punch_id: ID,
    clock_in_at: instant,
    clock_out_at: instant.nullable(),
    break_minutes: breakMinutes,
    reason,
  })
  .superRefine(timesInOrder);
export type PunchFix = z.infer<typeof punchFixSchema>;

export const punchAddSchema = z
  .strictObject({
    person_id: ID,
    location_id: ID,
    clock_in_at: instant,
    clock_out_at: requiredOut,
    break_minutes: breakMinutes,
    reason,
  })
  .superRefine(timesInOrder);
export type PunchAdd = z.infer<typeof punchAddSchema>;

export const dayQuerySchema = z.strictObject({
  location_id: ID,
  date: dateOnly,
});
export type DayQuery = z.infer<typeof dayQuerySchema>;

export const rangeQuerySchema = z.strictObject({ from: dateOnly, to: dateOnly }).refine((v) => {
  const days = (Date.parse(`${v.to}T00:00:00Z`) - Date.parse(`${v.from}T00:00:00Z`)) / 86400000;
  return days >= 0 && days < MAX_RANGE_DAYS;
}, 'Choose at most 31 days');
export type RangeQuery = z.infer<typeof rangeQuerySchema>;

/**
 * Break minutes as typed: blank is 0, otherwise whole digits only. Returns NaN for anything else,
 * so the schema refuses it with its own sentence.
 */
export function parseBreakMinutes(text: string): number {
  const t = text.trim();
  if (t === '') return 0;
  return /^\d{1,4}$/.test(t) ? Number(t) : Number.NaN;
}

/** Shared with the timesheet and kiosk schemas (same limits, same sentences). */
export {
  ID as idSchema,
  dateOnly as dateOnlySchema,
  breakMinutes as breakMinutesSchema,
  reason as reasonSchema,
};
