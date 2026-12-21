// Input validation for retention and legal hold (slice 7a). Mirrors the RPCs of
// supabase/migrations/20261222000100_retention_and_legal_hold.sql: same limits. The database stays
// the authority (it checks the floors, the fixed keep periods, the hold cap and who may act); these
// schemas reject bad input before it reaches an RPC. Strict objects: unknown keys are rejected.
// Messages never repeat what was typed: a hold reason is free text.
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';

/** keep_days: 0 means "forever"; otherwise 1 to 36,500 days (100 years). */
export const MAX_KEEP_DAYS = 36500;
export const MIN_REASON = 3;
export const MAX_REASON = 1000;

const ID = z.guid('Reload the page and try again');

/** A registry key such as work_orders or audit_log (the database knows the list). */
export const recordTypeSchema = z
  .string('Choose a kind of record')
  .regex(/^[a-z_]{1,40}$/, 'Choose a kind of record');

const dateOnly = z
  .string('Choose a date')
  .regex(/^\d{4}-\d{2}-\d{2}$/, 'That date is not valid')
  .refine((v) => {
    const ms = Date.parse(`${v}T00:00:00Z`);
    return !Number.isNaN(ms) && new Date(ms).toISOString().slice(0, 10) === v;
  }, 'That date is not valid');

const reason = z.string(`Say why (${MIN_REASON} to ${MAX_REASON} characters)`).refine((v) => {
  const n = charLength(btrim(v));
  return n >= MIN_REASON && n <= MAX_REASON;
}, `Say why (${MIN_REASON} to ${MAX_REASON} characters)`);

const keepDays = z
  .number('Choose how long to keep it')
  .int('Choose how long to keep it')
  .min(0, 'Choose how long to keep it')
  .max(MAX_KEEP_DAYS, `At most ${MAX_KEEP_DAYS} days`);

/** Set (keep_days) or remove (null: back to the default) a keep period. */
export const retentionSettingSchema = z.strictObject({
  organization_id: ID,
  location_id: ID.nullable(),
  record_type: recordTypeSchema,
  keep_days: keepDays.nullable(),
  auto_purge: z.boolean(),
});
export type RetentionSettingInput = z.infer<typeof retentionSettingSchema>;

/** A hold on every record of a date range (optionally one kind, optionally one location). */
export const rangeHoldSchema = z
  .strictObject({
    scope: z.literal('range'),
    organization_id: ID,
    location_id: ID.nullable(),
    record_type: recordTypeSchema.nullable(),
    from_date: dateOnly,
    until_date: dateOnly,
    reason,
  })
  .refine((v) => v.from_date <= v.until_date, {
    message: 'The last day must be on or after the first day',
    path: ['until_date'],
  });

/** A hold on one record, by its id (shown on the record's page and in its address). */
export const recordHoldSchema = z.strictObject({
  scope: z.literal('record'),
  organization_id: ID,
  record_type: recordTypeSchema.refine(
    (v) => v !== 'audit_log',
    'The audit log is held by date range only',
  ),
  record_id: z
    .string('Paste the record id')
    .trim()
    .toLowerCase()
    .pipe(z.guid('That is not a record id. Copy it from the record page.')),
  reason,
});

export const placeHoldSchema = z.union([rangeHoldSchema, recordHoldSchema]);
export type PlaceHoldInput = z.infer<typeof placeHoldSchema>;

export const releaseHoldSchema = z.strictObject({ hold_id: ID, reason });
export type ReleaseHoldInput = z.infer<typeof releaseHoldSchema>;

export const idSchema = ID;

/** Reads a keep period from a form: "forever" -> 0, a whole number of days, "" -> undefined. */
export function parseKeepDays(text: string): number | undefined {
  const t = text.trim().toLowerCase();
  if (t === 'forever') return 0;
  if (!/^\d{1,6}$/.test(t)) return undefined;
  return Number(t);
}
