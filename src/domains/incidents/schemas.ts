// Input validation for the incidents domain (incident and accident reports). Mirrors
// private.incident_parties_problem and private.accident_details_problem and the RPCs of
// supabase/migrations/20261209000100_incidents_and_accidents.sql: same keys, types, limits and
// allowlists. The database stays the authority; these schemas reject bad input before it reaches
// an RPC. Strict objects: unknown keys are rejected.
//
// Every message here is a plain sentence that names a field, never a value: the injury details
// are Restricted (docs/SECURITY.md) and must not reach a log, an error or a URL.
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';

export const REPORT_KINDS = ['incident', 'accident'] as const;
export type ReportKind = (typeof REPORT_KINDS)[number];

export const REPORT_STATUSES = ['submitted', 'in_review', 'resolved', 'archived'] as const;
export type ReportStatus = (typeof REPORT_STATUSES)[number];

export const LOOKUP_KINDS = ['incident_type', 'severity', 'activity'] as const;
export type LookupKind = (typeof LOOKUP_KINDS)[number];

/** private.incident_body_parts(): the order is the order of the database list. */
export const BODY_PARTS = [
  'head',
  'face',
  'eye_left',
  'eye_right',
  'mouth_teeth',
  'neck',
  'shoulder_left',
  'shoulder_right',
  'arm_left',
  'arm_right',
  'elbow_left',
  'elbow_right',
  'wrist_left',
  'wrist_right',
  'hand_left',
  'hand_right',
  'chest',
  'abdomen',
  'back',
  'hip_left',
  'hip_right',
  'leg_left',
  'leg_right',
  'knee_left',
  'knee_right',
  'ankle_left',
  'ankle_right',
  'foot_left',
  'foot_right',
  'other',
] as const;
export type BodyPart = (typeof BODY_PARTS)[number];

/** private.incident_injury_types() */
export const INJURY_TYPES = [
  'cut',
  'scrape',
  'bruise',
  'sprain',
  'fracture_suspected',
  'head_injury',
  'burn',
  'drowning_near_miss',
  'allergic_reaction',
  'breathing_problem',
  'other',
] as const;
export type InjuryType = (typeof INJURY_TYPES)[number];

/** private.incident_treatment_levels() */
export const TREATMENT_LEVELS = [
  'none',
  'first_aid',
  'referred_to_doctor',
  'ems_called',
  'hospital',
] as const;
export type TreatmentLevel = (typeof TREATMENT_LEVELS)[number];

export const MAX_PARTIES = 20;
export const MAX_SUMMARY = 4000;
export const MAX_NOTE = 2000;
export const MAX_LABEL = 100;
export const MAX_LOOKUPS_PER_KIND = 100;
export const MAX_SUMMARY_LIST = 500;
/** The database refuses answers and details larger than this. */
export const MAX_JSON_BYTES = 65536;

const MAX_AGE_MS = 365 * 24 * 60 * 60 * 1000;

const ID = z.guid('Reload the page and try again');
const optionalId = z.guid('Reload the page and try again').nullable().optional();

/** Postgres char_length of the btrimmed text must be within the range. */
function text(min: number, max: number, message: string) {
  return z.string().refine((v) => {
    const n = charLength(btrim(v));
    return n >= min && n <= max;
  }, message);
}

/** An optional text: blank or missing means none. */
function optionalText(max: number, message: string) {
  return z
    .string()
    .nullable()
    .optional()
    .refine((v) => v == null || charLength(btrim(v)) <= max, message);
}

// A UTC instant as an ISO string, not in the future and at most a year back (the database
// checks the same against its own clock).
const occurredAt = z
  .string('Enter the time it happened')
  .refine((v) => /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(v) && !Number.isNaN(Date.parse(v)), {
    message: 'Enter the time it happened',
  })
  .refine((v) => Date.parse(v) <= Date.now(), {
    message: 'The time it happened cannot be in the future',
  })
  .refine((v) => Date.parse(v) >= Date.now() - MAX_AGE_MS, {
    message: 'The time it happened is more than a year ago. Check the date',
  });

const EMAIL_PATTERN = /^[^@\s]+@[^@\s]+$/;

/** A witness or person involved. Never the injured person of an accident. */
export const partySchema = z.strictObject({
  role: z.enum(['witness', 'involved'], 'Choose witness or involved'),
  name: text(1, 200, 'Each person needs a name of 1 to 200 characters'),
  phone: optionalText(40, 'A phone number is at most 40 characters'),
  email: z
    .string()
    .nullable()
    .optional()
    .refine(
      (v) =>
        v == null ||
        btrim(v) === '' ||
        (charLength(btrim(v)) >= 3 && charLength(btrim(v)) <= 254 && EMAIL_PATTERN.test(btrim(v))),
      'An email address is not valid',
    ),
  is_minor: z.boolean().nullable().optional(),
});

export const partiesSchema = z
  .array(partySchema, 'People must be a list')
  .max(MAX_PARTIES, `You can list at most ${MAX_PARTIES} people`);

const distinctCodes = <T extends readonly [string, ...string[]]>(
  allowed: T,
  max: number,
  message: string,
) =>
  z
    .array(z.enum(allowed, message), message)
    .min(1, message)
    .max(max, message)
    .refine((list) => new Set(list).size === list.length, message);

/**
 * The injury details of an accident (Restricted). Same rules as private.accident_details_problem:
 * a minor needs a guardian name and phone; the minor flag must agree with an age; EMS as the
 * treatment level needs ems_called; staff-injury fields only on a staff injury.
 */
export const accidentDetailsSchema = z
  .strictObject({
    injured_name: text(1, 200, 'Enter the name of the injured person (up to 200 characters)'),
    injured_age: z
      .number('Enter the age as a whole number from 0 to 120')
      .int('Enter the age as a whole number from 0 to 120')
      .min(0, 'Enter the age as a whole number from 0 to 120')
      .max(120, 'Enter the age as a whole number from 0 to 120')
      .nullable()
      .optional(),
    is_minor: z.boolean('Say whether the injured person is under 18'),
    guardian_name: z
      .string()
      .nullable()
      .optional()
      .refine(
        (v) => v == null || (charLength(btrim(v)) >= 1 && charLength(btrim(v)) <= 200),
        'A guardian name is 1 to 200 characters',
      ),
    guardian_phone: z
      .string()
      .nullable()
      .optional()
      .refine(
        (v) => v == null || (charLength(btrim(v)) >= 1 && charLength(btrim(v)) <= 40),
        'A guardian phone number is 1 to 40 characters',
      ),
    body_parts: distinctCodes(BODY_PARTS, BODY_PARTS.length, 'Pick at least one body part'),
    injury_types: distinctCodes(INJURY_TYPES, INJURY_TYPES.length, 'Pick at least one injury type'),
    treatment_level: z.enum(TREATMENT_LEVELS, 'Choose the treatment given'),
    ems_called: z.boolean().nullable().optional(),
    aed_used: z.boolean().nullable().optional(),
    care_refused: z.boolean().nullable().optional(),
    description: text(1, MAX_SUMMARY, 'Describe the injury in 1 to 4000 characters'),
    is_staff_injury: z.boolean().nullable().optional(),
    employee_person_id: z.guid('Choose the staff member again').nullable().optional(),
    reported_to_supervisor_at: z
      .string()
      .nullable()
      .optional()
      .refine(
        (v) =>
          v == null ||
          (/^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}/.test(v) && !Number.isNaN(Date.parse(v))),
        'Enter the time it was reported to a supervisor',
      ),
    lost_time: z.boolean().nullable().optional(),
  })
  .superRefine((d, ctx) => {
    const fail = (path: string, message: string) =>
      ctx.addIssue({ code: 'custom', path: [path], message });
    if (d.injured_age != null && d.injured_age < 18 !== d.is_minor) {
      fail('is_minor', 'The age and the under 18 answer do not match');
    }
    if (d.is_minor) {
      const name = d.guardian_name == null ? '' : btrim(d.guardian_name);
      const phone = d.guardian_phone == null ? '' : btrim(d.guardian_phone);
      if (name === '' || phone === '') {
        fail('guardian_name', 'A guardian name and phone number are needed for a minor');
      }
    }
    if (d.treatment_level === 'ems_called' && d.ems_called !== true) {
      fail('ems_called', 'Tick "EMS was called" when EMS was the treatment');
    }
    if (
      d.is_staff_injury !== true &&
      (d.employee_person_id != null || d.reported_to_supervisor_at != null || d.lost_time != null)
    ) {
      fail('is_staff_injury', 'The staff injury questions are only for a staff injury');
    }
  });

const baseSubmit = {
  location_id: ID,
  occurred_at: occurredAt,
  summary: text(1, MAX_SUMMARY, 'Describe what happened in 1 to 4000 characters'),
  space_id: optionalId,
  activity_id: optionalId,
  parties: partiesSchema.optional(),
  form_version_id: optionalId,
  answers: z.record(z.string(), z.unknown()).nullable().optional(),
  client_submission_id: z.guid('Reload the page and try again'),
};

/** submit_incident: type and severity are required. */
export const incidentSubmitSchema = z
  .strictObject({
    ...baseSubmit,
    incident_type_id: z.guid('Choose a type'),
    severity_id: z.guid('Choose how serious it was'),
  })
  .refine((v) => (v.form_version_id == null) === (v.answers == null), {
    message: 'Send a form and its answers together',
    path: ['form_version_id'],
  });

/** submit_accident: no incident type; severity is optional; the injury details are required. */
export const accidentSubmitSchema = z
  .strictObject({
    ...baseSubmit,
    severity_id: optionalId,
    details: accidentDetailsSchema,
  })
  .refine((v) => (v.form_version_id == null) === (v.answers == null), {
    message: 'Send a form and its answers together',
    path: ['form_version_id'],
  });

/** transition_incident. The database decides which moves are allowed from the current status. */
export const transitionSchema = z.strictObject({
  incident_id: ID,
  status: z.enum(REPORT_STATUSES, 'Pick a status from the list'),
  note: z
    .string()
    .nullable()
    .optional()
    .refine(
      (v) => v == null || charLength(v) <= MAX_NOTE,
      'A note can have at most 2,000 characters',
    ),
});

/** add_incident_note */
export const noteSchema = z.strictObject({
  incident_id: ID,
  body: text(1, MAX_NOTE, 'A note needs 1 to 2000 characters'),
});

/** save_incident_lookup: create (no id) or relabel. */
export const lookupSaveSchema = z.strictObject({
  organization_id: ID,
  kind: z.enum(LOOKUP_KINDS, 'Pick a list'),
  label: text(1, MAX_LABEL, 'A label needs 1 to 100 characters'),
  sort_order: z.number().int().min(0).max(100000).nullable().optional(),
  lookup_id: optionalId,
});

/** reorder_incident_lookups: every active choice of the kind, once. */
export const lookupReorderSchema = z.strictObject({
  organization_id: ID,
  kind: z.enum(LOOKUP_KINDS, 'Pick a list'),
  lookup_ids: z
    .array(ID)
    .max(MAX_LOOKUPS_PER_KIND)
    .refine((v) => new Set(v).size === v.length, 'List every choice once'),
});

/** archive_incident_lookup */
export const lookupArchiveSchema = z.strictObject({
  lookup_id: ID,
  archived: z.boolean(),
});

/** accident_summaries: time, place and status only. */
export const summariesQuerySchema = z.strictObject({
  location_id: ID,
  since: z.string().nullable().optional(),
  before: z.string().nullable().optional(),
  limit: z.number().int().min(1).max(MAX_SUMMARY_LIST).optional(),
});

export type Party = z.infer<typeof partySchema>;
export type AccidentDetails = z.infer<typeof accidentDetailsSchema>;
export type IncidentSubmit = z.infer<typeof incidentSubmitSchema>;
export type AccidentSubmit = z.infer<typeof accidentSubmitSchema>;
export type LookupSave = z.infer<typeof lookupSaveSchema>;
