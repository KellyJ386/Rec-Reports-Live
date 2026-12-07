// Input validation for the checklists domain (assignments and runs). Mirrors
// supabase/migrations/20261208000100_forms_and_checklists.sql: save_checklist_assignment and
// submit_checklist_run. The database stays the authority; these schemas reject bad input before
// it reaches an RPC. Strict objects: unknown keys are rejected. Answers are validated against
// the form version with buildAnswersSchema from the forms domain.
import { z } from 'zod';

const timeOfDay = z
  .string()
  .regex(/^([01]\d|2[0-3]):[0-5]\d(:[0-5]\d)?$/, 'Enter a time like 09:00');

/** ISO weekdays 1 (Monday) to 7 (Sunday); the database sorts and drops repeats. */
const days = z
  .array(z.number().int().min(1).max(7), 'Pick at least one day')
  .min(1, 'Pick at least one day')
  .max(7, 'Pick each day once')
  .transform((v) => [...new Set(v)].sort((a, b) => a - b));

export const assignmentSaveSchema = z.strictObject({
  organization_id: z.uuid(),
  location_id: z.uuid(),
  template_id: z.uuid(),
  days_of_week: days,
  due_time: timeOfDay,
  window_minutes: z
    .number('Enter the window in minutes')
    .int('Enter whole minutes')
    .min(15, 'The window is 15 minutes to 24 hours')
    .max(1440, 'The window is 15 minutes to 24 hours'),
  space_id: z.uuid().nullable(),
  job_title_id: z.uuid().nullable(),
  assignment_id: z.uuid().nullable().optional(),
});

export const assignmentArchiveSchema = z.strictObject({
  assignment_id: z.uuid(),
  archived: z.boolean(),
});

/** A scheduled run, or a form filled in on the spot (never both). Answers come separately. */
export const runTargetSchema = z.union([
  z.strictObject({ run_id: z.uuid() }),
  z.strictObject({
    template_id: z.uuid(),
    location_id: z.uuid(),
    space_id: z.uuid().nullable(),
  }),
]);

export const clientSubmissionIdSchema = z.uuid('Reload the page and try again');

export type AssignmentSave = z.infer<typeof assignmentSaveSchema>;
export type RunTarget = z.infer<typeof runTargetSchema>;
