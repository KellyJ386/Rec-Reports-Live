// Input validation for the forms domain. Mirrors private.form_fields_problem and
// private.form_answers_problem in supabase/migrations/20261208000100_forms_and_checklists.sql:
// same keys, types, limits and answer formats. The database stays the authority; these schemas
// reject bad input before it reaches an RPC. Strict objects: unknown keys are rejected.
import { z } from 'zod';

export const FORM_KINDS = ['checklist', 'incident', 'daily_log'] as const;
export type FormKind = (typeof FORM_KINDS)[number];

export const FIELD_TYPES = [
  'text',
  'long_text',
  'number',
  'yes_no',
  'pass_fail',
  'choice',
  'multi_choice',
  'date',
  'time',
] as const;
export type FieldType = (typeof FIELD_TYPES)[number];

export const MAX_FIELDS = 200;
export const MAX_OPTIONS = 50;
export const MAX_ANSWER_TEXT = 4000;
/** The database refuses fields and answers larger than 256 kB. */
export const MAX_JSON_BYTES = 262144;

const KEY_PATTERN = /^[a-z][a-z0-9_]{0,62}$/;
const DATE_PATTERN = /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/;
const TIME_PATTERN = /^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$/;

/** Postgres btrim trims spaces only. */
export function btrim(text: string): string {
  return text.replace(/^ +| +$/g, '');
}

/** Postgres char_length counts characters (code points), not UTF-16 units. */
export function charLength(text: string): number {
  return Array.from(text).length;
}

/** The size the database measures: jsonb text, which puts a space after ':' and ','. */
export function jsonbBytes(value: unknown): number {
  const text = (function render(v: unknown): string {
    if (Array.isArray(v)) return `[${v.map(render).join(', ')}]`;
    if (v !== null && typeof v === 'object') {
      return `{${Object.entries(v as Record<string, unknown>)
        .filter(([, x]) => x !== undefined)
        .map(([k, x]) => `${JSON.stringify(k)}: ${render(x)}`)
        .join(', ')}}`;
    }
    return JSON.stringify(v) ?? 'null';
  })(value);
  return new TextEncoder().encode(text).length;
}

/** A real calendar date as YYYY-MM-DD (Postgres refuses 2026-02-30 and year 0000). */
export function isCalendarDate(text: string): boolean {
  if (!DATE_PATTERN.test(text)) return false;
  const [y, m, d] = text.split('-').map(Number) as [number, number, number];
  if (y < 1 || m < 1 || m > 12 || d < 1) return false;
  const leap = (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0;
  const days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1] as number;
  return d <= days;
}

// ---- field definitions (private.form_fields_problem) ----

const fieldObject = z.strictObject({
  key: z
    .string()
    .regex(KEY_PATTERN, 'A key is lowercase letters, numbers and _, starting with a letter'),
  label: z.string().refine((v) => {
    const n = charLength(btrim(v));
    return n >= 1 && n <= 200;
  }, 'A label needs 1 to 200 characters'),
  type: z.enum(FIELD_TYPES, 'Pick a type from the list'),
  required: z.boolean('Required is yes or no').optional(),
  options: z
    .array(
      z.string().refine((v) => {
        const n = charLength(btrim(v));
        return n >= 1 && n <= 200;
      }, 'An option needs 1 to 200 characters'),
    )
    .optional(),
  min: z.number('The lowest value must be a number').nullable().optional(),
  max: z.number('The highest value must be a number').nullable().optional(),
  help: z
    .string()
    .refine((v) => charLength(v) <= 500, 'Help text is at most 500 characters')
    .optional(),
  fail_creates_task: z.boolean('Make a task is yes or no').optional(),
  // Phase 5b: a failed pass/fail item of a checklist opens a work order (and may name the asset).
  fail_creates_work_order: z.boolean('Open a work order is yes or no').optional(),
  asset_id: z.guid('Pick an asset from the list').optional(),
});

export const formFieldSchema = fieldObject.superRefine((f, ctx) => {
  const issue = (message: string, path: string) =>
    ctx.addIssue({ code: 'custom', message, path: [path] });
  const choice = f.type === 'choice' || f.type === 'multi_choice';
  if (choice) {
    if (f.options === undefined || f.options.length < 1 || f.options.length > MAX_OPTIONS) {
      issue(`A choice needs 1 to ${MAX_OPTIONS} options`, 'options');
    } else if (new Set(f.options).size !== f.options.length) {
      issue('Options must differ', 'options');
    }
  } else if (f.options !== undefined) {
    issue('Options are only for choice fields', 'options');
  }
  if (f.type === 'number') {
    if (typeof f.min === 'number' && typeof f.max === 'number' && f.min > f.max) {
      issue('The lowest value is above the highest', 'min');
    }
  } else {
    if (f.min !== undefined) issue('Lowest and highest are only for number fields', 'min');
    if (f.max !== undefined) issue('Lowest and highest are only for number fields', 'max');
  }
  if (f.fail_creates_task !== undefined && f.type !== 'pass_fail') {
    issue('Make a task is only for pass or fail fields', 'fail_creates_task');
  }
  if (f.fail_creates_work_order !== undefined && f.type !== 'pass_fail') {
    issue('Open a work order is only for pass or fail fields', 'fail_creates_work_order');
  }
  if (f.asset_id !== undefined && f.fail_creates_work_order !== true) {
    issue('An asset goes with opening a work order', 'asset_id');
  }
});

export type FormField = z.infer<typeof formFieldSchema>;

/** 1 to 200 fields, unique keys, at most 256 kB. A draft may also be empty: use draftFieldsSchema. */
export const formFieldsSchema = z
  .array(formFieldSchema)
  .min(1, 'A form needs at least one field')
  .max(MAX_FIELDS, `A form has at most ${MAX_FIELDS} fields`)
  .superRefine((fields, ctx) => {
    const seen = new Set<string>();
    fields.forEach((f, i) => {
      if (seen.has(f.key)) {
        ctx.addIssue({ code: 'custom', message: 'Two fields have the same key', path: [i, 'key'] });
      }
      seen.add(f.key);
    });
    if (jsonbBytes(fields) > MAX_JSON_BYTES) {
      ctx.addIssue({ code: 'custom', message: 'The form is too large' });
    }
  });

export const formTemplateSaveSchema = z.strictObject({
  organization_id: z.uuid(),
  location_id: z.uuid().nullable(),
  kind: z.enum(FORM_KINDS, 'Pick a kind from the list'),
  name: z.string().trim().min(1, 'Enter a name').max(100, 'Use 100 characters or fewer'),
});

export const formRenameSchema = z.strictObject({
  template_id: z.uuid(),
  organization_id: z.uuid(),
  location_id: z.uuid().nullable(),
  kind: z.enum(FORM_KINDS, 'Pick a kind from the list'),
  name: z.string().trim().min(1, 'Enter a name').max(100, 'Use 100 characters or fewer'),
});

export const formDraftSaveSchema = z.strictObject({
  template_id: z.uuid(),
  fields: formFieldsSchema,
});

export const formIdSchema = z.strictObject({ template_id: z.uuid() });
export const formArchiveSchema = z.strictObject({ template_id: z.uuid(), archived: z.boolean() });

export type FormTemplateSave = z.infer<typeof formTemplateSaveSchema>;
export type FormRename = z.infer<typeof formRenameSchema>;
export type FormDraftSave = z.infer<typeof formDraftSaveSchema>;

// ---- answers (private.form_answers_problem) ----

/** null, a blank string (spaces only) and an empty list all count as "no answer". */
export function isBlankAnswer(value: unknown): boolean {
  if (value === undefined || value === null) return true;
  if (typeof value === 'string') return btrim(value) === '';
  return Array.isArray(value) && value.length === 0;
}

/** The first problem with one non-blank answer, in plain words; null when it is valid. */
export function answerProblem(field: FormField, value: unknown): string | null {
  switch (field.type) {
    case 'text':
    case 'long_text':
      if (typeof value !== 'string' || charLength(value) > MAX_ANSWER_TEXT) {
        return `Use at most ${MAX_ANSWER_TEXT} characters`;
      }
      return null;
    case 'number':
      if (typeof value !== 'number' || !Number.isFinite(value)) return 'Enter a number';
      if (
        (typeof field.min === 'number' && value < field.min) ||
        (typeof field.max === 'number' && value > field.max)
      ) {
        return 'That number is out of range';
      }
      return null;
    case 'yes_no':
      return typeof value === 'boolean' ? null : 'Choose yes or no';
    case 'pass_fail':
      return value === 'pass' || value === 'fail' ? null : 'Choose pass or fail';
    case 'choice':
      return typeof value === 'string' && (field.options ?? []).includes(value)
        ? null
        : 'Choose one of the options';
    case 'multi_choice': {
      const options = field.options ?? [];
      if (
        !Array.isArray(value) ||
        value.some((v) => typeof v !== 'string' || !options.includes(v)) ||
        new Set(value).size !== value.length
      ) {
        return 'Choose from the options, each once';
      }
      return null;
    }
    case 'date':
      return typeof value === 'string' && isCalendarDate(value)
        ? null
        : 'Enter a date (YYYY-MM-DD)';
    case 'time':
      return typeof value === 'string' && TIME_PATTERN.test(value) ? null : 'Enter a time (HH:MM)';
  }
}

/**
 * The schema for answers to one form version: an object keyed by field key. Unknown keys are
 * refused, a required field needs an answer, and every answer must have the right shape. The
 * result drops blank answers.
 */
export function buildAnswersSchema(fields: readonly FormField[]) {
  const shape: Record<string, z.ZodType<unknown>> = {};
  for (const f of fields) shape[f.key] = z.unknown().optional();
  return z
    .strictObject(shape, 'Those answers do not belong to this form')
    .superRefine((answers, ctx) => {
      for (const f of fields) {
        const value = (answers as Record<string, unknown>)[f.key];
        if (isBlankAnswer(value)) {
          if (f.required === true) {
            ctx.addIssue({ code: 'custom', message: `${f.label}: answer this`, path: [f.key] });
          }
          continue;
        }
        const problem = answerProblem(f, value);
        if (problem)
          ctx.addIssue({ code: 'custom', message: `${f.label}: ${problem}`, path: [f.key] });
      }
      if (jsonbBytes(answers) > MAX_JSON_BYTES) {
        ctx.addIssue({ code: 'custom', message: 'The answers are too large' });
      }
    })
    .transform((answers) => {
      const kept: Record<string, unknown> = {};
      for (const f of fields) {
        const value = (answers as Record<string, unknown>)[f.key];
        if (!isBlankAnswer(value)) kept[f.key] = value;
      }
      return kept;
    });
}

/** pass_fail keys answered "fail", in form order (what the database stores as failed_keys). */
export function failedKeys(
  fields: readonly FormField[],
  answers: Record<string, unknown>,
): string[] {
  return fields
    .filter((f) => f.type === 'pass_fail' && answers[f.key] === 'fail')
    .map((f) => f.key);
}

/** private.starter_checklist_keys(): the starter checklists apply_starter_checklists knows. */
export const STARTER_KEYS = [
  'pool_opening',
  'pool_closing',
  'gym_opening',
  'gym_closing',
  'fitness_floor_walk',
  'building_close',
  'restroom_check',
  'locker_room_check',
  'front_desk_open',
  'front_desk_close',
  'weight_room_check',
  'studio_check',
  'court_changeover',
  'field_inspection',
  'playground_inspection',
  'room_turnover',
  'aed_first_aid_check',
  'fire_safety_walk',
] as const;
export type StarterKey = (typeof STARTER_KEYS)[number];

/** private.starter_checklist_name: the names the database gives the drafts. */
export const STARTER_LABELS: Record<StarterKey, string> = {
  pool_opening: 'Pool opening',
  pool_closing: 'Pool closing',
  gym_opening: 'Gym opening',
  gym_closing: 'Gym closing',
  fitness_floor_walk: 'Fitness floor walk',
  building_close: 'Building close',
  restroom_check: 'Restroom check',
  locker_room_check: 'Locker room check',
  front_desk_open: 'Front desk opening',
  front_desk_close: 'Front desk closing',
  weight_room_check: 'Weight room check',
  studio_check: 'Studio check',
  court_changeover: 'Court changeover',
  field_inspection: 'Field inspection',
  playground_inspection: 'Playground inspection',
  room_turnover: 'Room turnover',
  aed_first_aid_check: 'AED and first aid check',
  fire_safety_walk: 'Fire safety walk',
};

/** apply_starter_checklists: 1 to 18 different keys from the list, for one location. */
export const starterApplySchema = z.strictObject({
  location_id: z.guid('Choose a location'),
  keys: z
    .array(
      z.enum(STARTER_KEYS, 'Choose starter checklists from the list'),
      'Choose starter checklists from the list',
    )
    .min(1, 'Choose at least one starter checklist')
    .max(STARTER_KEYS.length, 'Choose starter checklists from the list')
    .refine((k) => new Set(k).size === k.length, 'Choose starter checklists from the list'),
});
export type StarterApply = z.infer<typeof starterApplySchema>;

// ---- push to other locations (20261227000300) ----

/** At most this many locations in one push (private.max_push_targets). */
export const MAX_PUSH_LOCATIONS = 20;
export const pushLocationIdsSchema = z
  .array(z.guid('Reload the page and try again'))
  .min(1, 'Choose at least one location')
  .max(MAX_PUSH_LOCATIONS, 'Choose at most 20 locations at a time');

export const formPushSchema = z
  .strictObject({
    template_id: z.guid('Reload the page and try again'),
    location_ids: pushLocationIdsSchema,
    publish: z.boolean(),
    schedule: z.boolean(),
  })
  .refine((v) => !v.schedule || v.publish, 'Publish it there to copy its days and times');
export type FormPush = z.infer<typeof formPushSchema>;

export const FORM_PUSH_OUTCOMES = ['new', 'change', 'same', 'has_draft'] as const;
export type FormPushOutcome = (typeof FORM_PUSH_OUTCOMES)[number];
/** One location's line of the preview, or of what was done. */
export type FormPushRow = {
  location_id: string;
  location_name: string;
  outcome: FormPushOutcome;
  template_id: string | null;
  fields_before: number;
  fields_after: number;
  assets_dropped: number;
  schedule_added: number;
  schedule_no_space: string[];
  /** Entries for an archived space or job title: not copied. */
  schedule_left_out: number;
  /** What the push sends back, so a change after the preview is noticed. */
  stamp: string;
};
