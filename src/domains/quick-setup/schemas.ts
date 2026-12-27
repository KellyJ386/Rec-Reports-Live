// Input validation for quick setup. Mirrors create_customer_organization and apply_quick_setup in
// supabase/migrations/20261227000600_quick_setup.sql: same limits. The database stays the
// authority. Strict objects: unknown keys are rejected.
import { z } from 'zod';
import { STARTER_KEYS as CHECKLIST_KEYS } from '@/domains/forms';
import { STARTER_KEYS as READING_KEYS } from '@/domains/readings';
import { listTimeZones } from '@/lib/time';

/** At most this many of each kind of thing in one press. */
export const MAX_PER_LIST = 30;
export const SPACE_KINDS = [
  'pool',
  'gym',
  'court',
  'studio',
  'rink',
  'field',
  'room',
  'other',
] as const;
export type SpaceKind = (typeof SPACE_KINDS)[number];

const text = (max: number, message: string) => z.string().trim().min(1, message).max(max, message);

export const customerSchema = z.strictObject({
  name: text(200, 'Enter the name of the organization (1 to 200 characters)'),
  location_name: text(200, 'Enter the name of the first location (1 to 200 characters)'),
  timezone: z
    .string()
    .refine((v) => v === 'UTC' || listTimeZones().includes(v), 'Choose a time zone from the list'),
  first_name: text(100, "Enter the first admin's first name"),
  last_name: text(100, "Enter the first admin's last name"),
  email: z.email("Enter the first admin's email address").max(254),
});
export type NewCustomer = z.infer<typeof customerSchema>;

const list = <T extends z.ZodType>(item: T) =>
  z.array(item).max(MAX_PER_LIST, `Choose at most ${MAX_PER_LIST} of each`);

export const quickSetupSchema = z.strictObject({
  location_id: z.guid('Reload the page and try again'),
  plan: z.strictObject({
    spaces: list(
      z.strictObject({
        kind: z.enum(SPACE_KINDS, 'Choose what kind of space it is'),
        name: text(200, 'Give every space a name'),
        count: z.boolean(),
      }),
    ),
    job_titles: list(text(100, 'A job title has 1 to 100 characters')),
    positions: list(text(100, 'A position has 1 to 100 characters')),
    checklists: list(z.enum(CHECKLIST_KEYS, 'Choose starter checklists from the list')),
    readings: list(z.enum(READING_KEYS, 'Choose starter readings from the list')),
    modules_off: list(z.string().regex(/^[a-z][a-z_]{0,39}$/, 'Pick modules from the list')),
  }),
});
export type QuickSetup = z.infer<typeof quickSetupSchema>;
export type SetupPlan = QuickSetup['plan'];
