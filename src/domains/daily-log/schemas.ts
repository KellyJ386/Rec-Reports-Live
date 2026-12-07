// Input validation for the daily log domain. Mirrors the RPCs of
// supabase/migrations/20261210000100_daily_log_headcounts_admin_home.sql (save_daily_log_category,
// archive_daily_log_category, post_daily_log_entry, mark_handoff_read) and of
// 20261210000200 (reorder_daily_log_categories): same limits. The database
// stays the authority; these schemas reject bad input before it reaches an RPC. Strict objects:
// unknown keys are rejected. Messages are plain sentences that never repeat what was typed: an
// entry body is free text that may hold names.
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';

export const MAX_ENTRY_BODY = 2000;
export const MAX_CATEGORY_LABEL = 100;
/** At most this many categories per organization, archived ones included. */
export const MAX_CATEGORIES = 50;
export const MAX_SORT_ORDER = 100000;

const ID = z.guid('Reload the page and try again');
const optionalId = z.guid('Reload the page and try again').nullable().optional();

/** Postgres char_length of the btrimmed text must be within the range. */
function text(min: number, max: number, message: string) {
  return z.string().refine((v) => {
    const n = charLength(btrim(v));
    return n >= min && n <= max;
  }, message);
}

/** post_daily_log_entry. A correction is a new entry that names the one it corrects. */
export const entryPostSchema = z.strictObject({
  location_id: ID,
  category_id: z.guid('Choose a category'),
  body: text(1, MAX_ENTRY_BODY, 'An entry needs 1 to 2000 characters'),
  client_submission_id: z.guid('Reload the page and try again'),
  space_id: optionalId,
  is_handoff: z.boolean().optional(),
  corrects_entry_id: optionalId,
});

/** save_daily_log_category: create (no id) or rename and move. */
export const categorySaveSchema = z.strictObject({
  organization_id: ID,
  label: text(1, MAX_CATEGORY_LABEL, 'A label needs 1 to 100 characters'),
  sort_order: z.number().int().min(0).max(MAX_SORT_ORDER).nullable().optional(),
  category_id: optionalId,
});

/** reorder_daily_log_categories: every active category, once. */
export const categoryReorderSchema = z.strictObject({
  organization_id: ID,
  ids: z
    .array(ID)
    .max(MAX_CATEGORIES)
    .refine((v) => new Set(v).size === v.length, 'List every category once'),
});

/** archive_daily_log_category */
export const categoryArchiveSchema = z.strictObject({
  category_id: ID,
  archived: z.boolean(),
});

/** mark_handoff_read */
export const markReadSchema = z.strictObject({ entry_id: ID });

export type EntryPost = z.infer<typeof entryPostSchema>;
export type CategorySave = z.infer<typeof categorySaveSchema>;
