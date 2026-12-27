// Input validation for recurring reminders. Mirrors save_reminder in
// supabase/migrations/20261227000500_recurring_reminders.sql: same limits. The database stays the
// authority. Strict objects: unknown keys are rejected.
import { z } from 'zod';

export const AUDIENCES = ['everyone', 'on_shift', 'job_title'] as const;
export type Audience = (typeof AUDIENCES)[number];
export const REPEATS = ['weekly', 'monthly'] as const;
export type Repeats = (typeof REPEATS)[number];
/** private.reminder_screens: the staff screens a reminder may open, by the last part of the path. */
export const SCREENS = [
  'checklists',
  'readings',
  'headcounts',
  'log',
  'report',
  'maintenance',
  'schedule',
  'time',
  'documents',
  'my-work',
] as const;
export type Screen = (typeof SCREENS)[number];
export const MAX_TITLE = 100;
export const MAX_BODY = 500;

const ID = z.guid('Reload the page and try again');

export const reminderSaveSchema = z
  .strictObject({
    location_id: ID,
    reminder_id: ID.nullable(),
    title: z
      .string()
      .trim()
      .min(1, 'Enter what to remind people of')
      .max(MAX_TITLE, `Use at most ${MAX_TITLE} characters for the reminder`),
    body: z
      .string()
      .trim()
      .max(MAX_BODY, `The details have at most ${MAX_BODY} characters`)
      .nullable(),
    audience: z.enum(AUDIENCES, 'Choose who gets the reminder'),
    job_title_id: ID.nullable(),
    repeats: z.enum(REPEATS, 'Choose weekly or monthly'),
    days_of_week: z.array(z.number().int().min(1).max(7)).max(7),
    day_of_month: z
      .number('Choose a day of the month')
      .int('Choose a day of the month')
      .min(1, 'Choose a day of the month')
      .max(31, 'Choose a day of the month')
      .nullable(),
    at_time: z.string().regex(/^([01][0-9]|2[0-3]):[0-5][0-9]$/, 'Enter a time like 09:00'),
    screen: z.enum(SCREENS, 'Choose a screen from the list').nullable(),
  })
  .refine((r) => r.audience !== 'job_title' || r.job_title_id !== null, 'Choose a job title')
  .refine((r) => r.repeats !== 'weekly' || r.days_of_week.length > 0, 'Choose the days of the week')
  .refine((r) => r.repeats !== 'monthly' || r.day_of_month !== null, 'Choose a day of the month');
export type ReminderSave = z.infer<typeof reminderSaveSchema>;

export const reminderStatusSchema = z.strictObject({
  reminder_id: ID,
  status: z.enum(['active', 'paused', 'archived']),
});
