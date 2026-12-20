// Incidents domain services: incident and accident reports, choices (lookups), status moves and
// notes. Reads go through the caller's session client, so RLS decides what is visible. Every
// change is a database RPC. Injury details (Restricted) are read by exactly one function, for
// one report at a time, through the audited get_accident_details RPC (each call writes a "viewed"
// row to the audit log), and are never logged or put in an error: failure() logs only a code.
import { createClient } from '@/lib/supabase/server';
import type { Database, Json, Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows, fetchClampedPage, type Paged } from '@/lib/paging';
import type { AccidentSubmit, IncidentSubmit, LookupKind, LookupSave } from './schemas';

/** A report as listed: no summary, answers or people. `events_capped`: its alert was held back. */
export type ReportRow = Pick<
  Tables<'incidents'>,
  | 'id'
  | 'kind'
  | 'location_id'
  | 'space_id'
  | 'occurred_at'
  | 'incident_type_id'
  | 'severity_id'
  | 'activity_id'
  | 'status'
  | 'status_changed_at'
  | 'reported_by_person_id'
  | 'created_at'
  | 'events_capped'
>;
export type ReportDetail = ReportRow & { summary: string };
export type PartyRow = Pick<
  Tables<'incident_parties'>,
  'id' | 'position' | 'role' | 'name' | 'phone' | 'email' | 'is_minor'
>;
export type HistoryRow = Pick<
  Tables<'incident_history'>,
  'id' | 'kind' | 'actor_person_id' | 'from_status' | 'to_status' | 'body' | 'created_at'
>;
export type LookupRow = Pick<
  Tables<'incident_lookups'>,
  'id' | 'kind' | 'key' | 'label' | 'sort_order' | 'archived_at'
>;
export type SensitiveDetails =
  Database['public']['Functions']['get_accident_details']['Returns'][number];
export type AccidentSummary = {
  incident_id: string;
  location_id: string;
  space_id: string | null;
  occurred_at: string;
  status: string;
  submitted_at: string;
  /** The location's hourly cap held back the alert for this report. */
  events_capped: boolean;
};

const LIST_COLUMNS =
  'id, kind, location_id, space_id, occurred_at, incident_type_id, severity_id, activity_id, status, status_changed_at, reported_by_person_id, created_at, events_capped';
const PARTY_COLUMNS = 'id, position, role, name, phone, email, is_minor';
const HISTORY_COLUMNS = 'id, kind, actor_person_id, from_status, to_status, body, created_at';
const LOOKUP_COLUMNS = 'id, kind, key, label, sort_order, archived_at';

function done<T>(error: DbErrorLike | null, data: T, context = {}): Result<T> {
  return error ? failure(error, context) : ok(data);
}

export type ReportFilter = {
  kind?: 'incident' | 'accident';
  locationIds?: readonly string[];
  status?: string;
  /** Only this person's own reports. */
  reporterId?: string;
};

/** Reports, newest first, one page at a time. Row-level security decides which are visible. */
export async function listReports(
  orgId: string,
  filter: ReportFilter,
  page: number,
): Promise<Result<Paged<ReportRow>>> {
  const supabase = await createClient();
  return fetchClampedPage(page, (from, to) => {
    let q = supabase
      .from('incidents')
      .select(LIST_COLUMNS, { count: 'exact' })
      .eq('organization_id', orgId);
    if (filter.kind) q = q.eq('kind', filter.kind);
    if (filter.reporterId) q = q.eq('reported_by_person_id', filter.reporterId);
    if (filter.status) q = q.eq('status', filter.status);
    if (filter.locationIds) q = q.in('location_id', [...filter.locationIds]);
    return q.order('occurred_at', { ascending: false }).order('id').range(from, to);
  });
}

export async function getReport(orgId: string, id: string): Promise<Result<ReportDetail | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('incidents')
    .select(`${LIST_COLUMNS}, summary`)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  if (error) return failure(error);
  return ok(data ?? null);
}

export async function listParties(orgId: string, incidentId: string): Promise<Result<PartyRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('incident_parties')
    .select(PARTY_COLUMNS)
    .eq('organization_id', orgId)
    .eq('incident_id', incidentId)
    .order('position')
    .limit(20); // row-cap: at most 20 people per report
  return done(error, data ?? []);
}

export async function listHistory(
  orgId: string,
  incidentId: string,
): Promise<Result<HistoryRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<HistoryRow>((from, to) =>
    supabase
      .from('incident_history')
      .select(HISTORY_COLUMNS)
      .eq('organization_id', orgId)
      .eq('incident_id', incidentId)
      .order('created_at')
      .order('id')
      .range(from, to),
  );
}

/**
 * The injury details of one accident. Only an accidents admin at the location (or a platform
 * admin) gets them; anyone else is refused. Every call is recorded in the audit log as a read, so
 * call it once per page view and never in a loop.
 */
export async function getSensitiveDetails(
  incidentId: string,
): Promise<Result<SensitiveDetails | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('get_accident_details', {
    p_incident_id: incidentId,
  });
  if (error) {
    // Since 20261221000200 injury details need two-step sign-in whatever the role. Say so plainly.
    if (error.code === '42501') {
      const aal = await supabase.auth.mfa.getAuthenticatorAssuranceLevel();
      if (!aal.error && aal.data.currentLevel !== 'aal2') {
        return { ok: false, message: TWO_STEP_FOR_ACCIDENTS_MESSAGE };
      }
    }
    return failure(error);
  }
  return ok(data?.[0] ?? null);
}

export const TWO_STEP_FOR_ACCIDENTS_MESSAGE = 'Turn on two-step sign-in to open accident details.';

/** Time, place and status of accidents at one location, for people who may not see details. */
export async function listAccidentSummaries(
  locationId: string,
  limit = 100,
): Promise<Result<AccidentSummary[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('accident_summaries', {
    p_location_id: locationId,
    p_limit: limit,
  });
  return done(error, data ?? []);
}

export async function listLookups(
  orgId: string,
  includeArchived = false,
): Promise<Result<LookupRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<LookupRow>((from, to) => {
    let q = supabase.from('incident_lookups').select(LOOKUP_COLUMNS).eq('organization_id', orgId);
    if (!includeArchived) q = q.is('archived_at', null);
    return q.order('kind').order('sort_order').order('label').order('id').range(from, to);
  });
}

/**
 * The incident (never an accident) this person reported with this submission id, if any: an
 * offline replay that already arrived. RLS applies.
 */
export async function findIncidentBySubmission(
  orgId: string,
  personId: string,
  clientSubmissionId: string,
): Promise<Result<string | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('incidents')
    .select('id')
    .eq('organization_id', orgId)
    .eq('kind', 'incident')
    .eq('reported_by_person_id', personId)
    .eq('client_submission_id', clientSubmissionId)
    .maybeSingle();
  if (error) return failure(error);
  return ok(data ? data.id : null);
}

export async function submitIncident(input: IncidentSubmit): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('submit_incident', {
    p_location_id: input.location_id,
    p_occurred_at: input.occurred_at,
    p_incident_type_id: input.incident_type_id,
    p_severity_id: input.severity_id,
    p_summary: input.summary.trim(),
    p_client_submission_id: input.client_submission_id,
    p_space_id: input.space_id ?? null,
    p_activity_id: input.activity_id ?? null,
    p_parties: (input.parties ?? []) as Json,
    p_form_version_id: input.form_version_id ?? null,
    p_answers: (input.answers ?? null) as Json | null,
  });
  return done(error, data as string);
}

export async function submitAccident(input: AccidentSubmit): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('submit_accident', {
    p_location_id: input.location_id,
    p_occurred_at: input.occurred_at,
    p_summary: input.summary.trim(),
    p_details: input.details as Json,
    p_client_submission_id: input.client_submission_id,
    p_space_id: input.space_id ?? null,
    p_activity_id: input.activity_id ?? null,
    p_severity_id: input.severity_id ?? null,
    p_parties: (input.parties ?? []) as Json,
    p_form_version_id: input.form_version_id ?? null,
    p_answers: (input.answers ?? null) as Json | null,
  });
  return done(error, data as string);
}

export async function transitionReport(
  id: string,
  status: string,
  note: string | null,
): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('transition_incident', {
    p_incident_id: id,
    p_status: status,
    p_note: note && note.trim() !== '' ? note : null,
  });
  return done(error, null);
}

export async function addReportNote(id: string, body: string): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('add_incident_note', {
    p_incident_id: id,
    p_body: body,
  });
  return done(error, data as string);
}

export async function saveLookup(input: LookupSave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_incident_lookup', {
    p_organization_id: input.organization_id,
    p_kind: input.kind,
    p_label: input.label.trim(),
    p_sort_order: input.sort_order ?? null,
    p_lookup_id: input.lookup_id ?? null,
  });
  return done(error, data as string);
}

export async function reorderLookups(
  orgId: string,
  kind: LookupKind,
  ids: string[],
): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('reorder_incident_lookups', {
    p_organization_id: orgId,
    p_kind: kind,
    p_lookup_ids: ids,
  });
  return done(error, null);
}

export async function archiveLookup(id: string, archived: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_incident_lookup', {
    p_lookup_id: id,
    p_archived: archived,
  });
  return done(error, null);
}
