// Input validation for slice 5e: timesheets, the payroll report, settings, kiosks and PINs.
// Mirrors the RPCs of docs/plans/timesheets-and-kiosk.md (same limits, same sentences); the
// database stays the authority. Strict objects. Messages never repeat what was typed (a reopen
// reason is free text; a PIN is a secret).
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';
import { breakMinutesSchema, dateOnlySchema, idSchema } from './schemas';

export const PAY_PERIOD_KINDS = ['weekly', 'biweekly', 'semimonthly', 'monthly'] as const;
export type PayPeriodKind = (typeof PAY_PERIOD_KINDS)[number];
export const GEO_MODES = ['off', 'record', 'require'] as const;
export type GeoMode = (typeof GEO_MODES)[number];

export const MIN_OVERTIME_MINUTES = 60;
export const MAX_OVERTIME_MINUTES = 10080;
export const MIN_RADIUS_M = 25;
export const MAX_RADIUS_M = 5000;
export const MAX_APPROVE_AT_ONCE = 500;
export const KIOSK_NAME_MAX = 100;
export const PIN_MIN = 4;
export const PIN_MAX = 8;

// ---- Timesheets -------------------------------------------------------------------------------

export const periodQuerySchema = z.strictObject({
  location_id: idSchema,
  period_start: dateOnlySchema,
});
export type PeriodQuery = z.infer<typeof periodQuerySchema>;

export const personPeriodSchema = z.strictObject({
  location_id: idSchema,
  person_id: idSchema,
  period_start: dateOnlySchema,
});
export type PersonPeriod = z.infer<typeof personPeriodSchema>;

export const approveManySchema = z.strictObject({
  location_id: idSchema,
  period_start: dateOnlySchema,
  person_ids: z
    .array(idSchema)
    .min(1, 'Tick at least one person.')
    .max(MAX_APPROVE_AT_ONCE, 'Approve at most 500 people at once.'),
});
export type ApproveMany = z.infer<typeof approveManySchema>;

const reopenReason = z.string('Say why (1 to 500 characters)').refine((v) => {
  const n = charLength(btrim(v));
  return n >= 1 && n <= 500;
}, 'Say why (1 to 500 characters)');
export const reopenSchema = personPeriodSchema.extend({ reason: reopenReason });
export type Reopen = z.infer<typeof reopenSchema>;

export const periodStartOnlySchema = z.strictObject({ period_start: dateOnlySchema });

/** location_id null = every location (organization admins only; the database decides). */
export const payrollQuerySchema = z.strictObject({
  location_id: idSchema.nullable(),
  period_start: dateOnlySchema,
});
export type PayrollQuery = z.infer<typeof payrollQuerySchema>;

export const PAYROLL_LAYOUTS = ['people', 'pay_codes'] as const;
export type PayrollLayout = (typeof PAYROLL_LAYOUTS)[number];
export const PAYROLL_FORMATS = ['csv', 'xlsx'] as const;
export type PayrollFormat = (typeof PAYROLL_FORMATS)[number];

/** The payroll file: the report's place and period, how the lines are laid out, and the file type. */
export const payrollFileQuerySchema = payrollQuerySchema.extend({
  layout: z.enum(PAYROLL_LAYOUTS, 'Choose what each line is'),
  format: z.enum(PAYROLL_FORMATS, 'Choose CSV or Excel'),
  /** Hours that are not approved are left out unless this is ticked. */
  include_unapproved: z.boolean(),
});
export type PayrollFileQuery = z.infer<typeof payrollFileQuerySchema>;

/** What payroll_export answers. Any other key is dropped. */
export const payrollFileSchema = z.object({
  period_start: z.string(),
  period_end: z.string(),
  location_name: z.string().nullable(),
  left_out: z.number().int(),
  rows: z.array(
    z.object({
      location_name: z.string(),
      first_name: z.string().nullable(),
      last_name: z.string().nullable(),
      employee_number: z.string().nullable(),
      regular_minutes: z.number().int(),
      overtime_minutes: z.number().int(),
      worked_minutes: z.number().int(),
      status: z.enum(['open', 'confirmed', 'approved']),
      open_punches: z.number().int(),
    }),
  ),
});
export type PayrollFile = z.infer<typeof payrollFileSchema>;

// ---- Settings ---------------------------------------------------------------------------------

export const timeClockSettingsSchema = z
  .strictObject({
    pay_period_kind: z.enum(PAY_PERIOD_KINDS, 'Choose a pay period'),
    pay_period_anchor: dateOnlySchema.nullable(),
    week_starts_on: z
      .number('Choose a week start')
      .int('Choose a week start')
      .min(0, 'Choose a week start')
      .max(6, 'Choose a week start'),
    /** Minutes; null = no overtime. */
    weekly_overtime_minutes: z
      .number('Overtime is 1 to 168 hours a week, or none')
      .int('Overtime is 1 to 168 hours a week, or none')
      .min(MIN_OVERTIME_MINUTES, 'Overtime is 1 to 168 hours a week, or none')
      .max(MAX_OVERTIME_MINUTES, 'Overtime is 1 to 168 hours a week, or none')
      .nullable(),
  })
  .superRefine((v, ctx) => {
    if (
      (v.pay_period_kind === 'weekly' || v.pay_period_kind === 'biweekly') &&
      !v.pay_period_anchor
    ) {
      ctx.addIssue({ code: 'custom', message: 'Choose the first day of a pay period' });
    }
  });
export type TimeClockSettingsInput = z.infer<typeof timeClockSettingsSchema>;

export const locationSettingsSchema = z
  .strictObject({
    location_id: idSchema,
    geo_mode: z.enum(GEO_MODES, 'Choose off, record or require'),
    latitude: z
      .number('Enter the latitude')
      .min(-90, 'Latitude is -90 to 90')
      .max(90, 'Latitude is -90 to 90')
      .nullable(),
    longitude: z
      .number('Enter the longitude')
      .min(-180, 'Longitude is -180 to 180')
      .max(180, 'Longitude is -180 to 180')
      .nullable(),
    radius_m: z
      .number('The circle is 25 to 5000 metres')
      .int('The circle is 25 to 5000 metres')
      .min(MIN_RADIUS_M, 'The circle is 25 to 5000 metres')
      .max(MAX_RADIUS_M, 'The circle is 25 to 5000 metres'),
    phone_clock_in: z.boolean(),
  })
  .superRefine((v, ctx) => {
    const one = (v.latitude === null) !== (v.longitude === null);
    if (one || (v.geo_mode !== 'off' && (v.latitude === null || v.longitude === null))) {
      ctx.addIssue({ code: 'custom', message: "Set the location's map point first" });
    }
  });
export type LocationSettingsInput = z.infer<typeof locationSettingsSchema>;

// ---- PINs -------------------------------------------------------------------------------------

/**
 * The shape of a PIN, mirroring the database rule (set_my_time_clock_pin): 4 to 8 digits, not one
 * digit repeated, not a straight run up or down (1234, 9876). Returns the sentence to show, or
 * null when the PIN is fine. The database checks again.
 */
export function pinProblem(pin: string): string | null {
  if (!new RegExp(`^\\d{${PIN_MIN},${PIN_MAX}}$`).test(pin)) return 'A PIN is 4 to 8 digits';
  const d = [...pin].map(Number);
  if (d.every((x) => x === d[0])) return 'Choose a harder PIN';
  const step = d[1]! - d[0]!;
  if ((step === 1 || step === -1) && d.every((x, i) => i === 0 || x - d[i - 1]! === step)) {
    return 'Choose a harder PIN';
  }
  return null;
}

export const pinSchema = z.string('A PIN is 4 to 8 digits').superRefine((v, ctx) => {
  const problem = pinProblem(v);
  if (problem) ctx.addIssue({ code: 'custom', message: problem });
});

export const setPinSchema = z
  .strictObject({ pin: pinSchema, again: z.string('Type the PIN again') })
  .refine((v) => v.pin === v.again, 'The two PINs are different. Type them again.');
export type SetPin = z.infer<typeof setPinSchema>;

export const clearPinSchema = z.strictObject({ person_id: idSchema });

// ---- Kiosks -----------------------------------------------------------------------------------

export const createKioskSchema = z.strictObject({
  location_id: idSchema,
  name: z
    .string('Name the kiosk (1 to 100 characters)')
    .transform((v) => btrim(v))
    .refine(
      (v) => charLength(v) >= 1 && charLength(v) <= KIOSK_NAME_MAX,
      'Name the kiosk (1 to 100 characters)',
    ),
});
export type CreateKiosk = z.infer<typeof createKioskSchema>;

export const kioskIdSchema = z.strictObject({ kiosk_id: idSchema });

/** The device token: 32 random bytes as 64 lowercase hex characters. Never shown, never logged. */
export const kioskTokenSchema = z.string().regex(/^[0-9a-f]{64}$/, 'This kiosk is not set up');

export const kioskCheckSchema = z.strictObject({ person_id: idSchema, pin: pinInput() });
export const kioskClockInSchema = z.strictObject({
  person_id: idSchema,
  pin: pinInput(),
  client_submission_id: idSchema,
});
export const kioskClockOutSchema = z.strictObject({
  person_id: idSchema,
  pin: pinInput(),
  punch_id: idSchema,
  break_minutes: breakMinutesSchema,
  client_submission_id: idSchema,
});

/** A typed PIN at the kiosk: digits only, 4 to 8 (the weak-PIN rule applies only when setting one). */
function pinInput() {
  return z
    .string('Enter your PIN')
    .regex(new RegExp(`^\\d{${PIN_MIN},${PIN_MAX}}$`), 'A PIN is 4 to 8 digits');
}
