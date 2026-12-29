// Lost and found services. Reads go through the caller's session client, so RLS decides what is
// visible; who collected an item and the note have no column grant and come only from
// lost_item_details (admins). Every change is a database RPC. Descriptions and names are never logged.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchClampedPage, type Paged } from '@/lib/paging';
import { parseEarlierClosings, type EarlierClosing } from './logic';
import {
  DEFAULT_HOLD_DAYS,
  type LostItemDispose,
  type LostItemRecord,
  type LostItemReturn,
  type LostItemUpdate,
} from './schemas';

export type LostItemRow = Pick<
  Tables<'lost_items'>,
  | 'id'
  | 'location_id'
  | 'space_id'
  | 'category'
  | 'description'
  | 'found_place'
  | 'kept_at'
  | 'found_at'
  | 'status'
  | 'disposal'
  | 'closed_at'
  | 'reopened_count'
>;
export type LostItemDetails = {
  recorded_by_name: string | null;
  returned_to: string | null;
  closing_note: string | null;
  closed_by_name: string | null;
  earlier: EarlierClosing[];
};

const COLUMNS =
  'id, location_id, space_id, category, description, found_place, kept_at, found_at, status, disposal, closed_at, reopened_count';

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}
const blankToNull = (v: string | null) => (v && v.trim() !== '' ? v.trim() : null);

export type LostItemFilter = {
  /** An ILIKE pattern from searchPattern, or null for everything. */
  pattern: string | null;
  category: string | null;
  /** Only items found before this instant (past their holding time). */
  foundBefore: string | null;
};

/** The items held at a location, newest first. */
export async function listHeldItems(
  orgId: string,
  locationId: string,
  filter: LostItemFilter,
  page: number,
): Promise<Result<Paged<LostItemRow>>> {
  const supabase = await createClient();
  return fetchClampedPage(page, (from, to) => {
    let q = supabase
      .from('lost_items')
      .select(COLUMNS, { count: 'exact' })
      .eq('organization_id', orgId)
      .eq('location_id', locationId)
      .eq('status', 'held');
    if (filter.pattern) q = q.ilike('description', filter.pattern);
    if (filter.category) q = q.eq('category', filter.category);
    if (filter.foundBefore) q = q.lt('found_at', filter.foundBefore);
    return q.order('found_at', { ascending: false }).order('id').range(from, to);
  });
}

/** The items handed back or given away, the last closed first. */
export async function listClosedItems(
  orgId: string,
  locationId: string,
  page: number,
): Promise<Result<Paged<LostItemRow>>> {
  const supabase = await createClient();
  return fetchClampedPage(page, (from, to) =>
    supabase
      .from('lost_items')
      .select(COLUMNS, { count: 'exact' })
      .eq('organization_id', orgId)
      .eq('location_id', locationId)
      .neq('status', 'held')
      .order('closed_at', { ascending: false })
      .order('id')
      .range(from, to),
  );
}

/** How many days a location keeps found items (30 until someone changes it). */
export async function getHoldDays(orgId: string, locationId: string): Promise<Result<number>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('lost_found_settings')
    .select('hold_days')
    .eq('organization_id', orgId)
    .eq('location_id', locationId)
    .maybeSingle();
  return done(error, data?.hold_days ?? DEFAULT_HOLD_DAYS);
}

export async function getLostItemDetails(id: string): Promise<Result<LostItemDetails | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('lost_item_details', { p_item_id: id });
  const row = data?.[0];
  if (error || !row) return done(error, null);
  const { earlier_closings, ...rest } = row;
  return ok({ ...rest, earlier: parseEarlierClosings(earlier_closings) });
}

/** Log a found item. A repeat with the same submission id returns the first one's id. */
export async function recordLostItem(input: LostItemRecord): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('record_lost_item', {
    p_location_id: input.location_id,
    p_category: input.category,
    p_description: input.description,
    p_client_submission_id: input.client_submission_id,
    p_space_id: input.space_id,
    p_found_place: blankToNull(input.found_place),
    p_kept_at: blankToNull(input.kept_at),
    p_found_at: input.found_at,
  });
  return done(error, data as string);
}

export async function updateLostItem(input: LostItemUpdate): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('update_lost_item', {
    p_item_id: input.item_id,
    p_category: input.category,
    p_description: input.description,
    p_space_id: input.space_id,
    p_found_place: blankToNull(input.found_place),
    p_kept_at: blankToNull(input.kept_at),
  });
  return done(error, null);
}

export async function returnLostItem(input: LostItemReturn): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('return_lost_item', {
    p_item_id: input.item_id,
    p_returned_to: input.returned_to,
    p_note: blankToNull(input.note),
  });
  return done(error, null);
}

export async function disposeLostItem(input: LostItemDispose): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('dispose_lost_item', {
    p_item_id: input.item_id,
    p_disposal: input.disposal,
    p_note: blankToNull(input.note),
  });
  return done(error, null);
}

export async function reopenLostItem(id: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('reopen_lost_item', { p_item_id: id });
  return done(error, null);
}

export async function setHoldDays(locationId: string, holdDays: number): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_lost_found_settings', {
    p_location_id: locationId,
    p_hold_days: holdDays,
  });
  return done(error, null);
}
