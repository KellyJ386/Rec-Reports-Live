// Headcount services: counting points and counts. Reads go through the caller's session client,
// so RLS decides what is visible. Every change is a database RPC. Counts are entered by staff,
// never detected. A count note is free text and is never logged.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows, fetchClampedPage, type Paged } from '@/lib/paging';
import type { CountRecord, PointSave } from './schemas';

export type CountRow = Pick<
  Tables<'headcounts'>,
  | 'id'
  | 'location_id'
  | 'space_id'
  | 'point_id'
  | 'counted_at'
  | 'count'
  | 'capacity'
  | 'over_capacity'
  | 'entered_by_person_id'
  | 'note'
>;
export type PointRow = Pick<
  Tables<'headcount_points'>,
  'id' | 'location_id' | 'space_id' | 'label' | 'times' | 'archived_at'
>;

const COUNT_COLUMNS =
  'id, location_id, space_id, point_id, counted_at, count, capacity, over_capacity, entered_by_person_id, note';
const POINT_COLUMNS = 'id, location_id, space_id, label, times, archived_at';

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

/** Counts of one location counted between two instants (end exclusive), newest first. */
export async function listCounts(
  orgId: string,
  locationId: string,
  range: { start: string; end: string },
  page: number,
): Promise<Result<Paged<CountRow>>> {
  const supabase = await createClient();
  return fetchClampedPage(page, (from, to) =>
    supabase
      .from('headcounts')
      .select(COUNT_COLUMNS, { count: 'exact' })
      .eq('organization_id', orgId)
      .eq('location_id', locationId)
      .gte('counted_at', range.start)
      .lt('counted_at', range.end)
      .order('counted_at', { ascending: false })
      .order('id')
      .range(from, to),
  );
}

/** The counting points of a location, in label order. */
export async function listPoints(
  orgId: string,
  locationId: string,
  includeArchived = false,
): Promise<Result<PointRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<PointRow>((from, to) => {
    let q = supabase
      .from('headcount_points')
      .select(POINT_COLUMNS)
      .eq('organization_id', orgId)
      .eq('location_id', locationId);
    if (!includeArchived) q = q.is('archived_at', null);
    return q.order('label').order('id').range(from, to);
  });
}

/**
 * The count this person already entered with this submission id, if any: an offline replay that
 * already arrived (slice 5d pattern, Phase 14). RLS applies.
 */
export async function findCountBySubmission(
  orgId: string,
  personId: string,
  clientSubmissionId: string,
): Promise<Result<string | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('headcounts')
    .select('id')
    .eq('organization_id', orgId)
    .eq('entered_by_person_id', personId)
    .eq('client_submission_id', clientSubmissionId)
    .maybeSingle();
  return done(error, data ? data.id : null);
}

/** Enter a count. A repeat with the same submission id returns the first count's id. */
export async function recordCount(input: CountRecord): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('record_headcount', {
    p_location_id: input.location_id,
    p_space_id: input.space_id,
    p_count: input.count,
    p_client_submission_id: input.client_submission_id,
    p_counted_at: input.counted_at ?? null,
    p_point_id: input.point_id ?? null,
    p_note: input.note && input.note.trim() !== '' ? input.note.trim() : null,
  });
  return done(error, data as string);
}

export async function savePoint(input: PointSave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_headcount_point', {
    p_location_id: input.location_id,
    p_space_id: input.space_id,
    p_label: input.label.trim(),
    p_times: input.times ?? null,
    p_point_id: input.point_id ?? null,
  });
  return done(error, data as string);
}

export async function archivePoint(id: string, archived: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_headcount_point', {
    p_point_id: id,
    p_archived: archived,
  });
  return done(error, null);
}
