// Maintenance services: asset categories, assets, problem reports, work orders and preventive
// plans. Reads go through the caller's session client, so RLS decides what is visible (assets:
// equipment view; requests and work orders: your own, or all for a maintenance admin). Every
// change is a database RPC (no table write exists for tenants). Free text (a summary, a reason, a
// note) is never logged here.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows } from '@/lib/paging';
import type {
  AssetSave,
  AssetStatusChange,
  CategorySave,
  PlanSave,
  ProblemReport,
  RequestAccept,
  RequestDecline,
  SpaceWarningsQuery,
  WorkOrderCancel,
  WorkOrderCreate,
  WorkOrderNote,
  WorkOrderUpdate,
} from './schemas';

export type CategoryRow = Pick<
  Tables<'asset_categories'>,
  'id' | 'organization_id' | 'key' | 'label' | 'sort_order' | 'archived_at'
>;
export type AssetRow = Pick<
  Tables<'assets'>,
  | 'id'
  | 'location_id'
  | 'space_id'
  | 'category_id'
  | 'name'
  | 'tag'
  | 'make'
  | 'model'
  | 'serial'
  | 'installed_on'
  | 'status'
  | 'out_of_service_reason'
  | 'status_changed_at'
  | 'archived_at'
>;
export type RequestRow = Pick<
  Tables<'maintenance_requests'>,
  | 'id'
  | 'location_id'
  | 'space_id'
  | 'asset_id'
  | 'summary'
  | 'urgency'
  | 'status'
  | 'decline_reason'
  | 'work_order_id'
  | 'reported_by_person_id'
  | 'created_at'
>;
export type WorkOrderRow = Pick<
  Tables<'work_orders'>,
  | 'id'
  | 'location_id'
  | 'asset_id'
  | 'space_id'
  | 'source'
  | 'source_request_id'
  | 'title'
  | 'description'
  | 'priority'
  | 'due_on'
  | 'assigned_person_id'
  | 'status'
  | 'completed_at'
  | 'cancelled_at'
  | 'created_at'
>;
export type WorkOrderUpdateRow = Pick<
  Tables<'work_order_updates'>,
  | 'id'
  | 'work_order_id'
  | 'kind'
  | 'author_person_id'
  | 'note'
  | 'from_status'
  | 'to_status'
  | 'parts_used'
  | 'assigned_person_id'
  | 'created_at'
>;
export type PlanRow = Pick<
  Tables<'maintenance_plans'>,
  | 'id'
  | 'location_id'
  | 'asset_id'
  | 'title'
  | 'interval_count'
  | 'interval_unit'
  | 'next_due_on'
  | 'priority'
  | 'default_assignee_person_id'
  | 'archived_at'
>;
export type SpaceWarning = {
  asset_id: string;
  asset_name: string;
  space_id: string;
  space_name: string;
  /** Null unless the caller has equipment view at the location (20261212000200). */
  out_of_service_reason: string | null;
  out_of_service_since: string | null;
};

const CATEGORY_COLUMNS = 'id, organization_id, key, label, sort_order, archived_at';
const ASSET_COLUMNS =
  'id, location_id, space_id, category_id, name, tag, make, model, serial, installed_on, status, out_of_service_reason, status_changed_at, archived_at';
const REQUEST_COLUMNS =
  'id, location_id, space_id, asset_id, summary, urgency, status, decline_reason, work_order_id, reported_by_person_id, created_at';
const WORK_ORDER_COLUMNS =
  'id, location_id, asset_id, space_id, source, source_request_id, title, description, priority, due_on, assigned_person_id, status, completed_at, cancelled_at, created_at';
const UPDATE_COLUMNS =
  'id, work_order_id, kind, author_person_id, note, from_status, to_status, parts_used, assigned_person_id, created_at';
const PLAN_COLUMNS =
  'id, location_id, asset_id, title, interval_count, interval_unit, next_due_on, priority, default_assignee_person_id, archived_at';

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

/** Text a person typed, trimmed; blank means none. */
function clean(value: string | null | undefined): string | null {
  const t = (value ?? '').trim();
  return t === '' ? null : t;
}

// ---- categories ----

export async function listCategories(
  orgId: string,
  includeArchived = false,
): Promise<Result<CategoryRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<CategoryRow>((from, to) => {
    let q = supabase.from('asset_categories').select(CATEGORY_COLUMNS).eq('organization_id', orgId);
    if (!includeArchived) q = q.is('archived_at', null);
    return q.order('sort_order').order('label').order('id').range(from, to);
  });
}

/** Organization admins only (equipment = admin at organization scope). Without an id: adds one. */
export async function saveCategory(input: CategorySave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_asset_category', {
    p_organization_id: input.organization_id,
    p_label: input.label.trim(),
    p_sort_order: input.sort_order ?? undefined,
    p_category_id: input.category_id ?? undefined,
  });
  return done(error, data as string);
}

export async function archiveCategory(id: string, archived: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_asset_category', {
    p_category_id: id,
    p_archived: archived,
  });
  return done(error, null);
}

// ---- assets ----

export type AssetFilter = {
  categoryId?: string;
  status?: string;
  spaceId?: string;
  includeArchived?: boolean;
};

/** The assets of a location (equipment view). Archived ones only when asked. Paged, never truncated. */
export async function listAssets(
  orgId: string,
  locationId: string,
  filter: AssetFilter = {},
): Promise<Result<AssetRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<AssetRow>((from, to) => {
    let q = supabase
      .from('assets')
      .select(ASSET_COLUMNS)
      .eq('organization_id', orgId)
      .eq('location_id', locationId);
    if (!filter.includeArchived) q = q.is('archived_at', null);
    if (filter.categoryId) q = q.eq('category_id', filter.categoryId);
    if (filter.status) q = q.eq('status', filter.status);
    if (filter.spaceId) q = q.eq('space_id', filter.spaceId);
    return q.order('name').order('id').range(from, to);
  });
}

export async function getAsset(orgId: string, id: string): Promise<Result<AssetRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('assets')
    .select(ASSET_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, (data as AssetRow | null) ?? null);
}

export async function saveAsset(input: AssetSave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_asset', {
    p_location_id: input.location_id,
    p_category_id: input.category_id,
    p_name: input.name.trim(),
    p_space_id: input.space_id ?? undefined,
    p_tag: clean(input.tag) ?? undefined,
    p_make: clean(input.make) ?? undefined,
    p_model: clean(input.model) ?? undefined,
    p_serial: clean(input.serial) ?? undefined,
    p_installed_on: input.installed_on ?? undefined,
    p_asset_id: input.asset_id ?? undefined,
  });
  return done(error, data as string);
}

/** In service, out of service (with a reason) or retired. */
export async function setAssetStatus(input: AssetStatusChange): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_asset_status', {
    p_asset_id: input.asset_id,
    p_status: input.status,
    p_reason: clean(input.reason) ?? undefined,
  });
  return done(error, null);
}

export async function archiveAsset(id: string, archived: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_asset', { p_asset_id: id, p_archived: archived });
  return done(error, null);
}

// ---- problem reports ----

/**
 * The problem report this person already sent with this submission id, if any: an offline replay
 * that already arrived (slice 5d pattern, Phase 14). RLS applies (a reporter reads their own).
 */
export async function findProblemBySubmission(
  orgId: string,
  personId: string,
  clientSubmissionId: string,
): Promise<Result<string | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('maintenance_requests')
    .select('id')
    .eq('organization_id', orgId)
    .eq('reported_by_person_id', personId)
    .eq('client_submission_id', clientSubmissionId)
    .maybeSingle();
  return done(error, data ? data.id : null);
}

/** Report a problem. A repeat with the same submission id returns the first report's id. */
export async function reportProblem(input: ProblemReport): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('report_maintenance_problem', {
    p_location_id: input.location_id,
    p_summary: input.summary.trim(),
    p_client_submission_id: input.client_submission_id,
    p_urgency: input.urgency,
    p_space_id: input.space_id ?? undefined,
    p_asset_id: input.asset_id ?? undefined,
  });
  return done(error, data as string);
}

/**
 * Problem reports the caller may read: their own, or every one at a location they administer.
 * Newest first, paged in chunks.
 */
export async function listRequests(
  orgId: string,
  filter: { locationId?: string; status?: string; reportedByPersonId?: string } = {},
): Promise<Result<RequestRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<RequestRow>((from, to) => {
    let q = supabase
      .from('maintenance_requests')
      .select(REQUEST_COLUMNS)
      .eq('organization_id', orgId);
    if (filter.locationId) q = q.eq('location_id', filter.locationId);
    if (filter.status) q = q.eq('status', filter.status);
    if (filter.reportedByPersonId) q = q.eq('reported_by_person_id', filter.reportedByPersonId);
    return q.order('created_at', { ascending: false }).order('id').range(from, to);
  });
}

export async function getRequest(orgId: string, id: string): Promise<Result<RequestRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('maintenance_requests')
    .select(REQUEST_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, (data as RequestRow | null) ?? null);
}

export async function declineRequest(input: RequestDecline): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('decline_maintenance_request', {
    p_request_id: input.request_id,
    p_reason: input.reason.trim(),
  });
  return done(error, null);
}

/** Accept a request into a work order. Returns the work order's id. */
export async function acceptRequest(input: RequestAccept): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('create_work_order_from_request', {
    p_request_id: input.request_id,
    p_title: input.title.trim(),
    p_priority: input.priority ?? undefined,
    p_due_on: input.due_on ?? undefined,
    p_assigned_person_id: input.assigned_person_id ?? undefined,
    p_description: clean(input.description) ?? undefined,
  });
  return done(error, data as string);
}

// ---- work orders ----

export type WorkOrderFilter = {
  locationId?: string;
  status?: string;
  /** Only work orders still being worked on (open, in progress, on hold). */
  working?: boolean;
  assignedPersonId?: string;
  assetId?: string;
  /** Due before this date (YYYY-MM-DD): the caller passes the location's today. */
  dueBefore?: string;
};

export async function listWorkOrders(
  orgId: string,
  filter: WorkOrderFilter = {},
): Promise<Result<WorkOrderRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<WorkOrderRow>((from, to) => {
    let q = supabase.from('work_orders').select(WORK_ORDER_COLUMNS).eq('organization_id', orgId);
    if (filter.locationId) q = q.eq('location_id', filter.locationId);
    if (filter.status) q = q.eq('status', filter.status);
    if (filter.working) q = q.in('status', ['open', 'in_progress', 'on_hold']);
    if (filter.assignedPersonId) q = q.eq('assigned_person_id', filter.assignedPersonId);
    if (filter.assetId) q = q.eq('asset_id', filter.assetId);
    if (filter.dueBefore) q = q.lt('due_on', filter.dueBefore);
    return q.order('created_at', { ascending: false }).order('id').range(from, to);
  });
}

export async function getWorkOrder(
  orgId: string,
  id: string,
): Promise<Result<WorkOrderRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('work_orders')
    .select(WORK_ORDER_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, (data as WorkOrderRow | null) ?? null);
}

/** The history of a work order, oldest first. */
export async function listWorkOrderUpdates(
  orgId: string,
  workOrderId: string,
): Promise<Result<WorkOrderUpdateRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<WorkOrderUpdateRow>((from, to) =>
    supabase
      .from('work_order_updates')
      .select(UPDATE_COLUMNS)
      .eq('organization_id', orgId)
      .eq('work_order_id', workOrderId)
      .order('created_at')
      .order('id')
      .range(from, to),
  );
}

export async function createWorkOrder(input: WorkOrderCreate): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('create_work_order', {
    p_location_id: input.location_id,
    p_title: input.title.trim(),
    p_priority: input.priority,
    p_description: clean(input.description) ?? undefined,
    p_asset_id: input.asset_id ?? undefined,
    p_space_id: input.space_id ?? undefined,
    p_due_on: input.due_on ?? undefined,
    p_assigned_person_id: input.assigned_person_id ?? undefined,
  });
  return done(error, data as string);
}

/** A full replace of title, description, priority, due date, owner and status (not cancelled). */
export async function updateWorkOrder(input: WorkOrderUpdate): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('update_work_order', {
    p_work_order_id: input.work_order_id,
    p_title: input.title.trim(),
    p_description: clean(input.description),
    p_priority: input.priority,
    p_due_on: input.due_on ?? null,
    p_assigned_person_id: input.assigned_person_id ?? null,
    p_status: input.status,
  });
  return done(error, null);
}

/**
 * A note, a status change and / or the parts used. The owner may do this; so may an admin. A repeat
 * with the same submission id returns the first history row's id and writes nothing.
 */
export async function addWorkOrderUpdate(input: WorkOrderNote): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('add_work_order_update', {
    p_work_order_id: input.work_order_id,
    p_note: clean(input.note) ?? undefined,
    p_status: input.status ?? undefined,
    p_parts_used: clean(input.parts_used) ?? undefined,
    p_client_submission_id: input.client_submission_id,
  });
  return done(error, data as string);
}

export async function cancelWorkOrder(input: WorkOrderCancel): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('cancel_work_order', {
    p_work_order_id: input.work_order_id,
    p_note: clean(input.note) ?? undefined,
  });
  return done(error, null);
}

// ---- preventive plans (maintenance = admin) ----

export async function listPlans(
  orgId: string,
  locationId: string,
  includeArchived = false,
): Promise<Result<PlanRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<PlanRow>((from, to) => {
    let q = supabase
      .from('maintenance_plans')
      .select(PLAN_COLUMNS)
      .eq('organization_id', orgId)
      .eq('location_id', locationId);
    if (!includeArchived) q = q.is('archived_at', null);
    return q.order('next_due_on').order('id').range(from, to);
  });
}

export async function savePlan(input: PlanSave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_maintenance_plan', {
    p_asset_id: input.asset_id,
    p_title: input.title.trim(),
    p_interval_count: input.interval_count,
    p_interval_unit: input.interval_unit,
    p_next_due_on: input.next_due_on,
    p_default_assignee_person_id: input.default_assignee_person_id ?? undefined,
    p_priority: input.priority,
    p_plan_id: input.plan_id ?? undefined,
  });
  return done(error, data as string);
}

export async function archivePlan(id: string, archived: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_maintenance_plan', {
    p_plan_id: id,
    p_archived: archived,
  });
  return done(error, null);
}

// ---- booking warnings ----

/** Out-of-service assets in (or around) a space for a booking time. A warning only. */
export async function bookingSpaceWarnings(
  input: SpaceWarningsQuery,
): Promise<Result<SpaceWarning[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('booking_space_warnings', {
    p_location_id: input.location_id,
    p_space_id: input.space_id,
    p_start: input.start_at,
    p_end: input.end_at,
  });
  return done(error, (data ?? []) as SpaceWarning[]);
}
