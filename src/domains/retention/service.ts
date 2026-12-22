// Retention and legal hold services (slice 7a). Every change is a database RPC (tenants have no
// table write): keep periods, legal holds, archive downloads, and the two-admin approval of an
// audit log deletion. Reads go through the caller's session client: the overview and the archive
// list are RPCs (organization audit_log admins only); holds and deletions are table reads that RLS
// limits to audit_log admins. A hold reason and an archive's contents are never logged here.
import { createClient } from '@/lib/supabase/server';
import type { Database } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import type { PlaceHoldInput, ReleaseHoldInput, RetentionSettingInput } from './schemas';

type Fns = Database['public']['Functions'];
type Tables = Database['public']['Tables'];
export type RetentionOverviewRow = Fns['retention_overview']['Returns'][number];
export type RetentionArchive = Fns['list_retention_archives']['Returns'][number];
export type ArchiveDownload = Fns['download_retention_archive']['Returns'][number];
export type LegalHold = Tables['legal_holds']['Row'];
export type AuditDestruction = Tables['audit_destructions']['Row'];
export type LocationSetting = Pick<
  Tables['retention_settings']['Row'],
  'id' | 'location_id' | 'record_type' | 'keep_days' | 'auto_purge'
>;

/** Holds listed per screen (an organization has at most 500 active ones). */
export const HOLD_LIST_LIMIT = 500;
/** Archives listed on the settings screen (newest first). */
export const ARCHIVE_LIST_LIMIT = 100;
/** Audit log deletions listed (the pending one and the recent past). */
export const DESTRUCTION_LIST_LIMIT = 20;

const HOLD_COLUMNS =
  'id, organization_id, location_id, scope, record_type, record_id, from_date, until_date, covers_from, covers_until, reason, placed_by_person_id, placed_at, placed_scope, released_by_person_id, released_at, release_reason, created_at, updated_at';
const DESTRUCTION_COLUMNS =
  'id, organization_id, status, covers_from, covers_until, row_count, archive_ids, requested_at, first_approved_by_person_id, first_approved_at, second_approved_by_person_id, second_approved_at, cancelled_by_person_id, cancelled_at, destroyed_at, destroyed_count, created_at, updated_at';

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

/** Every kind of record with the organization's keep period, auto purge and the last purge. */
export async function getRetentionOverview(orgId: string): Promise<Result<RetentionOverviewRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('retention_overview', { p_organization_id: orgId });
  return done(error, (data ?? []) as RetentionOverviewRow[]);
}

/** Location keep periods that differ from the organization's (organization admins read them). */
export async function listLocationSettings(orgId: string): Promise<Result<LocationSetting[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('retention_settings')
    .select('id, location_id, record_type, keep_days, auto_purge')
    .eq('organization_id', orgId)
    .not('location_id', 'is', null)
    .order('record_type')
    .limit(500);
  return done(error, (data ?? []) as LocationSetting[]);
}

/** Set a keep period (or remove it with keep_days null, back to the default). Returns its id. */
export async function setRetentionSetting(
  input: RetentionSettingInput,
): Promise<Result<string | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('set_retention_setting', {
    p_organization_id: input.organization_id,
    p_location_id: input.location_id,
    p_record_type: input.record_type,
    p_keep_days: input.keep_days,
    p_auto_purge: input.auto_purge,
  });
  return done(error, (data ?? null) as string | null);
}

/** Archives the caller may see (newest first); sealed ones are never listed. */
export async function listRetentionArchives(
  orgId: string,
  recordType: string | null = null,
): Promise<Result<RetentionArchive[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('list_retention_archives', {
    p_organization_id: orgId,
    p_record_type: recordType,
    p_limit: ARCHIVE_LIST_LIMIT,
  });
  return done(error, (data ?? []) as RetentionArchive[]);
}

/** One archive's CSV. The database writes an audit "view" row on every call. */
export async function downloadRetentionArchive(
  archiveId: string,
): Promise<Result<ArchiveDownload | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('download_retention_archive', {
    p_archive_id: archiveId,
  });
  const rows = (data ?? []) as ArchiveDownload[];
  return done(error, rows[0] ?? null);
}

/** Audit log deletions of the organization, newest first. */
export async function listAuditDestructions(orgId: string): Promise<Result<AuditDestruction[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('audit_destructions')
    .select(DESTRUCTION_COLUMNS)
    .eq('organization_id', orgId)
    .order('requested_at', { ascending: false })
    .limit(DESTRUCTION_LIST_LIMIT);
  return done(error, (data ?? []) as AuditDestruction[]);
}

/** Approve a pending deletion: 'approved' after the first admin, 'destroyed' after a second one. */
export async function approveAuditDestruction(
  id: string,
): Promise<Result<'approved' | 'destroyed'>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('approve_audit_destruction', {
    p_destruction_id: id,
  });
  return done(error, data as 'approved' | 'destroyed');
}

/** Cancel a pending deletion (any organization admin). The archive stays. */
export async function cancelAuditDestruction(id: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('cancel_audit_destruction', { p_destruction_id: id });
  return done(error, null);
}

/** Holds the caller may see: active ones, or released ones (most recent first). */
export async function listLegalHolds(
  orgId: string,
  which: 'active' | 'released',
): Promise<Result<LegalHold[]>> {
  const supabase = await createClient();
  const base = supabase.from('legal_holds').select(HOLD_COLUMNS).eq('organization_id', orgId);
  const query =
    which === 'active'
      ? base.is('released_at', null).order('placed_at', { ascending: false })
      : base.not('released_at', 'is', null).order('released_at', { ascending: false });
  const { data, error } = await query.limit(HOLD_LIST_LIMIT);
  return done(error, (data ?? []) as LegalHold[]);
}

/** One hold by id (RLS: audit_log admins of its organization or location). */
export async function getLegalHold(orgId: string, id: string): Promise<Result<LegalHold | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('legal_holds')
    .select(HOLD_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, (data ?? null) as LegalHold | null);
}

/** Place a hold on one record or on a date range. Returns the hold's id. */
export async function placeLegalHold(input: PlaceHoldInput): Promise<Result<string>> {
  const supabase = await createClient();
  const args =
    input.scope === 'record'
      ? {
          p_organization_id: input.organization_id,
          p_location_id: null,
          p_record_type: input.record_type,
          p_record_id: input.record_id,
          p_from_date: null,
          p_until_date: null,
          p_reason: input.reason.trim(),
        }
      : {
          p_organization_id: input.organization_id,
          p_location_id: input.location_id,
          p_record_type: input.record_type,
          p_record_id: null,
          p_from_date: input.from_date,
          p_until_date: input.until_date,
          p_reason: input.reason.trim(),
        };
  const { data, error } = await supabase.rpc('place_legal_hold', args);
  return done(error, data as string);
}

/** Release a hold, with a reason. */
export async function releaseLegalHold(input: ReleaseHoldInput): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('release_legal_hold', {
    p_hold_id: input.hold_id,
    p_reason: input.reason.trim(),
  });
  return done(error, null);
}
