'use server';

// Maintenance triage and work orders (maintenance = admin at the location). A request, a work
// order or a plan is read back with the caller's own session (RLS shows it only to an admin of its
// location) and its location is what the guard checks; the database checks again. A request
// summary, a reason and a note are never logged or put back in a message.
import { revalidatePath } from 'next/cache';
import { redirect } from 'next/navigation';
import { requireModulePermission } from '@/lib/auth';
import {
  BAD_ID,
  NOT_CONFIRMED,
  activeOrgId,
  bad,
  confirmed,
  fromResult,
  guid,
  optionalGuid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';
import { blankToNull, dateOrNull, wholeNumber } from '@/experiences/maintenance/form';
import {
  acceptRequest,
  archivePlan,
  cancelWorkOrder,
  createWorkOrder,
  declineRequest,
  getAsset,
  getRequest,
  getWorkOrder,
  listPlans,
  planArchiveSchema,
  planSaveSchema,
  requestAcceptSchema,
  requestDeclineSchema,
  savePlan,
  updateWorkOrder,
  workOrderCancelSchema,
  workOrderCreateSchema,
  workOrderUpdateSchema,
} from '@/domains/maintenance';

const PATH = '/app/admin/maintenance';

function refresh() {
  revalidatePath(PATH);
  revalidatePath('/app/maintenance', 'layout');
  revalidatePath('/app/admin');
}

async function requestScope(orgId: string, formData: FormData) {
  const requestId = guid(formData, 'request_id');
  if (!requestId) return null;
  const req = await getRequest(orgId, requestId);
  if (!req.ok || !req.data) return null;
  await requireModulePermission(orgId, req.data.location_id, 'maintenance', 'admin');
  return req.data;
}

export async function declineRequestAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const req = await requestScope(orgId, formData);
  if (!req) return bad(formData, BAD_ID);
  const parsed = requestDeclineSchema.safeParse({
    request_id: req.id,
    reason: str(formData, 'reason'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await declineRequest(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Declined.');
}

/** Accept a request into a work order with an owner, a priority and a due date. */
export async function acceptRequestAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const req = await requestScope(orgId, formData);
  if (!req) return bad(formData, BAD_ID);
  const owner = optionalGuid(formData, 'assigned_person_id');
  if (owner === undefined) return bad(formData, BAD_ID);
  const parsed = requestAcceptSchema.safeParse({
    request_id: req.id,
    title: str(formData, 'title'),
    priority: blankToNull(str(formData, 'priority')),
    due_on: dateOrNull(str(formData, 'due_on')),
    assigned_person_id: owner,
    description: blankToNull(str(formData, 'description')),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await acceptRequest(parsed.data);
  if (!result.ok) return fromResult(formData, result, 'Work order made.');
  refresh();
  // The request leaves the queue once accepted, so its form (and its message) would vanish:
  // open the new work order instead, which says it was made.
  redirect(`${PATH}/orders/${result.data}?made=1`);
}

export async function createWorkOrderAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'maintenance', 'admin');
  const owner = optionalGuid(formData, 'assigned_person_id');
  const asset = optionalGuid(formData, 'asset_id');
  const space = optionalGuid(formData, 'space_id');
  if (owner === undefined || asset === undefined || space === undefined) {
    return bad(formData, BAD_ID);
  }
  const parsed = workOrderCreateSchema.safeParse({
    location_id: locationId,
    title: str(formData, 'title'),
    priority: str(formData, 'priority') || 'normal',
    description: blankToNull(str(formData, 'description')),
    asset_id: asset,
    space_id: space,
    due_on: dateOrNull(str(formData, 'due_on')),
    assigned_person_id: owner,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await createWorkOrder(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Work order made.');
}

async function workOrderScope(orgId: string, formData: FormData) {
  const id = guid(formData, 'work_order_id');
  if (!id) return null;
  const wo = await getWorkOrder(orgId, id);
  if (!wo.ok || !wo.data) return null;
  await requireModulePermission(orgId, wo.data.location_id, 'maintenance', 'admin');
  return wo.data;
}

/** A full replace of the editable fields (title, description, priority, due date, owner, status). */
export async function updateWorkOrderAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const wo = await workOrderScope(orgId, formData);
  if (!wo) return bad(formData, BAD_ID);
  const owner = optionalGuid(formData, 'assigned_person_id');
  if (owner === undefined) return bad(formData, BAD_ID);
  const parsed = workOrderUpdateSchema.safeParse({
    work_order_id: wo.id,
    title: str(formData, 'title'),
    description: blankToNull(str(formData, 'description')),
    priority: str(formData, 'priority'),
    due_on: dateOrNull(str(formData, 'due_on')),
    assigned_person_id: owner,
    status: str(formData, 'status'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await updateWorkOrder(parsed.data);
  if (result.ok) {
    refresh();
    revalidatePath(`${PATH}/orders/${wo.id}`);
  }
  return fromResult(formData, result, 'Saved.');
}

export async function cancelWorkOrderAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const wo = await workOrderScope(orgId, formData);
  if (!wo) return bad(formData, BAD_ID);
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const parsed = workOrderCancelSchema.safeParse({
    work_order_id: wo.id,
    note: blankToNull(str(formData, 'note')),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await cancelWorkOrder(parsed.data);
  if (result.ok) {
    refresh();
    revalidatePath(`${PATH}/orders/${wo.id}`);
  }
  return fromResult(formData, result, 'Cancelled.');
}

// ---- preventive plans ----

/** A plan names an asset; the asset's location is the one that is checked. */
export async function savePlanAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const assetId = guid(formData, 'asset_id');
  const owner = optionalGuid(formData, 'default_assignee_person_id');
  const planId = optionalGuid(formData, 'plan_id');
  if (!assetId || owner === undefined || planId === undefined) return bad(formData, BAD_ID);
  const asset = await getAsset(orgId, assetId);
  if (!asset.ok || !asset.data) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, asset.data.location_id, 'maintenance', 'admin');
  const parsed = planSaveSchema.safeParse({
    asset_id: assetId,
    title: str(formData, 'title'),
    interval_count: wholeNumber(str(formData, 'interval_count')),
    interval_unit: str(formData, 'interval_unit'),
    next_due_on: str(formData, 'next_due_on').trim(),
    default_assignee_person_id: owner,
    priority: str(formData, 'priority') || 'normal',
    plan_id: planId,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await savePlan(parsed.data);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, planId ? 'Saved.' : 'Added.');
}

export async function archivePlanAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'maintenance', 'admin');
  const parsed = planArchiveSchema.safeParse({
    plan_id: str(formData, 'plan_id').trim(),
    archived: str(formData, 'archived') !== 'no',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const rows = await listPlans(orgId, locationId, true);
  if (!rows.ok || !rows.data.some((r) => r.id === parsed.data.plan_id)) {
    return bad(formData, BAD_ID);
  }
  const result = await archivePlan(parsed.data.plan_id, parsed.data.archived);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, parsed.data.archived ? 'Archived.' : 'Restored.');
}
