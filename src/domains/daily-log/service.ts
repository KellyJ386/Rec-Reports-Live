// Daily log services: entries, handoff reads and categories. Reads go through the caller's
// session client, so RLS decides what is visible. Every change is a database RPC. An entry body is
// free text that may hold names: it is never logged and never put in an error (failure() logs
// only a code).
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows, fetchClampedPage, type Paged } from '@/lib/paging';
import type { CategorySave, EntryPost } from './schemas';

export type EntryRow = Pick<
  Tables<'daily_log_entries'>,
  | 'id'
  | 'location_id'
  | 'business_date'
  | 'space_id'
  | 'author_person_id'
  | 'category_id'
  | 'body'
  | 'is_handoff'
  | 'corrects_entry_id'
  | 'events_capped'
  | 'created_at'
>;
export type CategoryRow = Pick<
  Tables<'daily_log_categories'>,
  'id' | 'key' | 'label' | 'sort_order' | 'archived_at'
>;

const ENTRY_COLUMNS =
  'id, location_id, business_date, space_id, author_person_id, category_id, body, is_handoff, corrects_entry_id, events_capped, created_at';
const CATEGORY_COLUMNS = 'id, key, label, sort_order, archived_at';

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

/** The entries of one location on one local date, newest first, one page at a time. */
export async function listEntries(
  orgId: string,
  locationId: string,
  businessDate: string,
  page: number,
): Promise<Result<Paged<EntryRow>>> {
  const supabase = await createClient();
  return fetchClampedPage(page, (from, to) =>
    supabase
      .from('daily_log_entries')
      .select(ENTRY_COLUMNS, { count: 'exact' })
      .eq('organization_id', orgId)
      .eq('location_id', locationId)
      .eq('business_date', businessDate)
      .order('created_at', { ascending: false })
      .order('id')
      .range(from, to),
  );
}

/** Which of these entries the person has marked read (their own reads only are visible). */
export async function listMyReadEntryIds(
  orgId: string,
  personId: string,
  entryIds: readonly string[],
): Promise<Result<Set<string>>> {
  if (entryIds.length === 0) return ok(new Set());
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('daily_log_reads')
    .select('entry_id')
    .eq('organization_id', orgId)
    .eq('person_id', personId)
    .in('entry_id', [...entryIds])
    .limit(entryIds.length); // row-cap: one read per entry, and the caller passes one page of entries
  if (error) return failure(error);
  return ok(new Set((data ?? []).map((r) => r.entry_id)));
}

/** One entry (to correct it). Null when it is not visible to the caller. */
export async function getEntry(orgId: string, id: string): Promise<Result<EntryRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('daily_log_entries')
    .select(ENTRY_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, data ?? null);
}

/**
 * The entry this person already wrote with this submission id, if any: an offline replay that
 * already arrived (slice 5d pattern, Phase 14). RLS applies.
 */
export async function findEntryBySubmission(
  orgId: string,
  personId: string,
  clientSubmissionId: string,
): Promise<Result<string | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('daily_log_entries')
    .select('id')
    .eq('organization_id', orgId)
    .eq('author_person_id', personId)
    .eq('client_submission_id', clientSubmissionId)
    .maybeSingle();
  return done(error, data ? data.id : null);
}

export async function listCategories(
  orgId: string,
  includeArchived = false,
): Promise<Result<CategoryRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<CategoryRow>((from, to) => {
    let q = supabase
      .from('daily_log_categories')
      .select(CATEGORY_COLUMNS)
      .eq('organization_id', orgId);
    if (!includeArchived) q = q.is('archived_at', null);
    return q.order('sort_order').order('label').order('id').range(from, to);
  });
}

/** Add an entry. A repeat with the same submission id returns the first entry's id. */
export async function postEntry(input: EntryPost): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('post_daily_log_entry', {
    p_location_id: input.location_id,
    p_category_id: input.category_id,
    p_body: input.body.trim(),
    p_client_submission_id: input.client_submission_id,
    p_space_id: input.space_id ?? null,
    p_is_handoff: input.is_handoff ?? false,
    p_corrects_entry_id: input.corrects_entry_id ?? null,
  });
  return done(error, data as string);
}

export async function markHandoffRead(entryId: string): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('mark_handoff_read', { p_entry_id: entryId });
  return done(error, data as string);
}

export async function saveCategory(input: CategorySave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_daily_log_category', {
    p_organization_id: input.organization_id,
    p_label: input.label.trim(),
    p_sort_order: input.sort_order ?? null,
    p_category_id: input.category_id ?? null,
  });
  return done(error, data as string);
}

/** Put every active category in this order, in one call (reorder_daily_log_categories). */
export async function reorderCategories(orgId: string, ids: string[]): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('reorder_daily_log_categories', {
    p_organization_id: orgId,
    p_ids: ids,
  });
  return done(error, null);
}

export async function archiveCategory(id: string, archived: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_daily_log_category', {
    p_category_id: id,
    p_archived: archived,
  });
  return done(error, null);
}
