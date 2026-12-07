// Incidents domain services: incident and accident reports, choices (lookups), status moves and
// notes. Reads go through the caller's session client, so RLS decides what is visible. Every
// change is a database RPC. Injury details (Restricted) are read by exactly one function, for
// one report at a time, and are never logged or put in an error: failure() logs only a code.
import { createClient } from '@/lib/supabase/server';
import type { Json, Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows, fetchClampedPage, type Paged } from '@/lib/paging';
import type { AccidentSubmit, IncidentSubmit, LookupKind, LookupSave } from './schemas';

/** A report as listed: no summary, answers or people. */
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
export type SensitiveDetails = Omit<
  Tables<'incident_sensitive_details'>,
  'organization_id' | 'location_id' | 'incident_kind' | 'created_at' | 'updated_at'
>;
export type AccidentSummary = {
  incident_id: string;
  location_id: string;
  space_id: string | null;
  occurred_at: string;
  status: string;
  submitted_at: string;
};

const LIST_COLUMNS =
  'id, kind, location_id, space_id, occurred_at, incident_type_id, severity_id, activity_id, status, status_changed_at, reported_by_person_id, created_at';
const PARTY_COLUMNS = 'id, position, role, name, phone, email, is_minor';
const HISTORY_COLUMNS = 'id, kind, actor_person_id, from_status, to_status, body, created_at';
const LOOKUP_COLUMNS = 'id, kind, key, label, sort_order, archived_at';
const DETAIL_COLUMNS =
  'id, incident_id, injured_name, injured_age, is_minor, guardian_name, guardian_phone, body_parts, injury_types, treatment_level, ems_called, aed_used, care_refused, description, is_staff_injury, employee_person_id, reported_to_supervisor_at, lost_time';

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

/** The injury details of one accident. Only an accidents admin at the location gets a row. */
export async function getSensitiveDetails(
  orgId: string,
  incidentId: string,
): Promise<Result<SensitiveDetails | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('incident_sensitive_details')
    .select(DETAIL_COLUMNS)
    .eq('organization_id', orgId)
    .eq('incident_id', incidentId)
    .maybeSingle();
  if (error) return failure(error);
  return ok(data ?? null);
}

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
  return done(error, null, {
    nothingToChange: 'It is already in that status. Reload the page.',
    noteTooLong: 'That note is too long. Keep it under 2000 characters.',
  });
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
