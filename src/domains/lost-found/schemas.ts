// Input validation for lost and found. Mirrors record_lost_item, update_lost_item,
// return_lost_item, dispose_lost_item and set_lost_found_settings in
// supabase/migrations/20261227000400_lost_found_and_checkout.sql: same limits. The database stays
// the authority. Strict objects: unknown keys are rejected.
import { z } from 'zod';

export const CATEGORIES = [
  'clothing',
  'bag',
  'bottle',
  'electronics',
  'keys',
  'wallet',
  'jewelry',
  'sports_gear',
  'other',
] as const;
export type Category = (typeof CATEGORIES)[number];
export const DISPOSALS = ['donated', 'thrown_out', 'police'] as const;
export type Disposal = (typeof DISPOSALS)[number];

export const MAX_DESCRIPTION = 500;
export const MAX_PLACE = 200;
export const MAX_NAME = 200;
export const MAX_CLOSING_NOTE = 500;
export const DEFAULT_HOLD_DAYS = 30;
export const MAX_HOLD_DAYS = 365;
/** An item may be logged at most this long after it was found (the database checks its own clock). */
export const BACK_DAYS = 30;

const ID = z.guid('Reload the page and try again');
const optionalText = (max: number, message: string) =>
  z.string().trim().max(max, message).nullable();

const itemFields = {
  category: z.enum(CATEGORIES, 'Choose what kind of item it is'),
  description: z
    .string()
    .trim()
    .min(1, 'Describe the item')
    .max(MAX_DESCRIPTION, `Describe the item in at most ${MAX_DESCRIPTION} characters`),
  space_id: ID.nullable(),
  found_place: optionalText(MAX_PLACE, `Use at most ${MAX_PLACE} characters for the place`),
  kept_at: optionalText(MAX_PLACE, `Use at most ${MAX_PLACE} characters for where it is kept`),
};

export const lostItemRecordSchema = z.strictObject({
  location_id: ID,
  client_submission_id: ID,
  /** A UTC ISO string; null means now. */
  found_at: z.iso.datetime({ message: 'Enter the date and time it was found' }).nullable(),
  ...itemFields,
});
export type LostItemRecord = z.infer<typeof lostItemRecordSchema>;

export const lostItemUpdateSchema = z.strictObject({ item_id: ID, ...itemFields });
export type LostItemUpdate = z.infer<typeof lostItemUpdateSchema>;

const note = optionalText(MAX_CLOSING_NOTE, `A note has at most ${MAX_CLOSING_NOTE} characters`);

export const lostItemReturnSchema = z.strictObject({
  item_id: ID,
  returned_to: z
    .string()
    .trim()
    .min(1, 'Enter who collected it')
    .max(MAX_NAME, `Use at most ${MAX_NAME} characters for the name`),
  note,
});
export type LostItemReturn = z.infer<typeof lostItemReturnSchema>;

export const lostItemDisposeSchema = z.strictObject({
  item_id: ID,
  disposal: z.enum(DISPOSALS, 'Choose donated, thrown out or handed to the police'),
  note,
});
export type LostItemDispose = z.infer<typeof lostItemDisposeSchema>;

export const holdDaysSchema = z.strictObject({
  location_id: ID,
  hold_days: z.coerce
    .number(`Keep found items for 1 to ${MAX_HOLD_DAYS} days`)
    .int(`Keep found items for 1 to ${MAX_HOLD_DAYS} days`)
    .min(1, `Keep found items for 1 to ${MAX_HOLD_DAYS} days`)
    .max(MAX_HOLD_DAYS, `Keep found items for 1 to ${MAX_HOLD_DAYS} days`),
});
