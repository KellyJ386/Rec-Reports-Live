// Checklists domain services: assignments and runs. Reads go through the caller's session
// client, so RLS decides what is visible. Every change is a database RPC. Form structure comes
// from the forms domain's service functions, never from its tables. Answers are only returned
// for one run at a time and are never logged.
import { createClient } from '@/lib/supabase/server';
import type { Json, Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows, fetchClampedPage, type Paged } from '@/lib/paging';
import type { AssignmentSave } from './schemas';

export type AssignmentRow = Pick<
  Tables<'checklist_assignments'>,
  | 'id'
  | 'location_id'
  | 'template_id'
  | 'space_id'
  | 'days_of_week'
  | 'due_time'
  | 'window_minutes'
  | 'job_title_id'
  | 'archived_at'
>;
export type RunRow = Pick<
  Tables<'checklist_runs'>,
  | 'id'
  | 'location_id'
  | 'assignment_id'
  | 'template_version_id'
  | 'space_id'
  | 'due_at'
  | 'opens_at'
  | 'status'
  | 'failed_keys'
  | 'completed_by_person_id'
  | 'completed_at'
  | 'missed_at'
  | 'completed_late'
>;
export type RunDetail = RunRow & { answers: Record<string, unknown> | null };

const ASSIGNMENT_COLUMNS =
  'id, location_id, template_id, space_id, days_of_week, due_time, window_minutes, job_title_id, archived_at';
const RUN_COLUMNS =
  'id, location_id, assignment_id, template_version_id, space_id, due_at, opens_at, status, failed_keys, completed_by_person_id, completed_at, missed_at, completed_late';

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

export async function listAssignments(
  orgId: string,
  locationId: string,
  includeArchived = false,
): Promise<Result<AssignmentRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<AssignmentRow>((from, to) => {
    let q = supabase
      .from('checklist_assignments')
      .select(ASSIGNMENT_COLUMNS)
      .eq('organization_id', orgId)
      .eq('location_id', locationId);
    if (!includeArchived) q = q.is('archived_at', null);
    return q.order('due_time').order('id').range(from, to);
  });
}

export async function saveAssignment(input: AssignmentSave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_checklist_assignment', {
    p_organization_id: input.organization_id,
    p_location_id: input.location_id,
    p_template_id: input.template_id,
    p_days_of_week: input.days_of_week,
    p_due_time: input.due_time,
    p_window_minutes: input.window_minutes,
    p_space_id: input.space_id,
    p_job_title_id: input.job_title_id,
    p_assignment_id: input.assignment_id ?? null,
  });
  return done(error, data as string);
}

export async function archiveAssignment(id: string, archived: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_checklist_assignment', {
    p_assignment_id: id,
    p_archived: archived,
  });
  return done(error, null);
}

/**
 * Runs that are not finished: open ones (including any past due that the sweep has not marked
 * missed yet), soonest due first. Generated runs reach at most 24 hours ahead, so the list is
 * short; it is read in chunks all the same.
 */
export async function listOpenRuns(orgId: string): Promise<Result<RunRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<RunRow>((from, to) =>
    supabase
      .from('checklist_runs')
      .select(RUN_COLUMNS)
      .eq('organization_id', orgId)
      .eq('status', 'open')
      .order('due_at')
      .order('id')
      .range(from, to),
  );
}

/** Finished runs (done or missed) in the last `withinHours`, newest first, one page at a time. */
export async function listFinishedRuns(
  orgId: string,
  withinHours: number,
  page: number,
): Promise<Result<Paged<RunRow>>> {
  const supabase = await createClient();
  const sinceIso = new Date(Date.now() - withinHours * 60 * 60 * 1000).toISOString();
  return fetchClampedPage(page, (from, to) =>
    supabase
      .from('checklist_runs')
      .select(RUN_COLUMNS, { count: 'exact' })
      .eq('organization_id', orgId)
      .in('status', ['completed', 'missed'])
      .gte('updated_at', sinceIso)
      .order('updated_at', { ascending: false })
      .order('id')
      .range(from, to),
  );
}

export async function getRun(orgId: string, id: string): Promise<Result<RunDetail | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('checklist_runs')
    .select(`${RUN_COLUMNS}, answers`)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  if (error) return failure(error);
  if (!data) return ok(null);
  const answers = data.answers;
  return ok({
    ...data,
    answers:
      answers !== null && typeof answers === 'object' && !Array.isArray(answers)
        ? (answers as Record<string, unknown>)
        : null,
  });
}

/**
 * The run this person completed with this submission id, if any (an offline replay that already
 * arrived). RLS applies: a run the caller can no longer read is not found.
 */
export async function findRunBySubmission(
  orgId: string,
  personId: string,
  clientSubmissionId: string,
): Promise<Result<string | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('checklist_runs')
    .select('id')
    .eq('organization_id', orgId)
    .eq('completed_by_person_id', personId)
    .eq('client_submission_id', clientSubmissionId)
    .maybeSingle();
  if (error) return failure(error);
  return ok(data ? data.id : null);
}

/** Fills in a scheduled run. A repeat with the same submission id returns the first run id. */
export async function submitRun(
  runId: string,
  answers: Record<string, unknown>,
  clientSubmissionId: string,
): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('submit_checklist_run', {
    p_answers: answers as Json,
    p_run_id: runId,
    p_client_submission_id: clientSubmissionId,
  });
  return done(error, data as string);
}

/** Fills in a checklist on the spot (the newest published version of the form). */
export async function submitAdHocRun(
  input: { template_id: string; location_id: string; space_id: string | null },
  answers: Record<string, unknown>,
  clientSubmissionId: string,
): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('submit_checklist_run', {
    p_answers: answers as Json,
    p_template_id: input.template_id,
    p_location_id: input.location_id,
    p_space_id: input.space_id,
    p_client_submission_id: clientSubmissionId,
  });
  return done(error, data as string);
}
