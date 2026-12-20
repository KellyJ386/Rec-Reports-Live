'use server';

// Reporting a problem and working a work order that is yours. The location of a report is a hidden
// field the server checks against the caller's maintenance level; a work order's location is read
// back from the work order (which only its owner or a maintenance admin can see). The database
// checks both again. A summary and a note are never logged or put back in a message.
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import {
  BAD_ID,
  activeOrgId,
  bad,
  fromResult,
  guid,
  str,
  zodProblem,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { blankToNull } from '@/experiences/maintenance/form';
import { problemFromForm } from '@/experiences/employee/problem-input';
import {
  addWorkOrderUpdate,
  getWorkOrder,
  reportProblem,
  workOrderNoteSchema,
} from '@/domains/maintenance';

const HOME = '/app/maintenance';

/**
 * Report a problem. A repeat with the same submission id is the same report. The form is read by
 * problemFromForm, which the offline sync uses too.
 */
export async function reportProblemAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'maintenance', 'edit');
  const parsed = problemFromForm(formData, { locationId });
  if (!parsed.ok) return bad(formData, parsed.message);
  const result = await reportProblem(parsed.value);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(HOME, 'layout');
  redirect(`${HOME}?reported=1`);
}

/**
 * A note, a status change and / or the parts used, on a work order the caller owns (or administers).
 * The form's submission id makes a double press or a retry one note. Both work order pages are
 * revalidated, so the one that sent it renders a fresh form (and a fresh id).
 */
export async function addWorkOrderUpdateAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const workOrderId = guid(formData, 'work_order_id');
  if (!workOrderId) return bad(formData, BAD_ID);
  const wo = await getWorkOrder(orgId, workOrderId);
  if (!wo.ok || !wo.data) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, wo.data.location_id, 'maintenance', 'edit');
  const parsed = workOrderNoteSchema.safeParse({
    work_order_id: workOrderId,
    note: blankToNull(str(formData, 'note')),
    status: blankToNull(str(formData, 'status')),
    parts_used: blankToNull(str(formData, 'parts_used')),
    client_submission_id: str(formData, 'client_submission_id').trim(),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await addWorkOrderUpdate(parsed.data);
  if (result.ok) {
    revalidatePath(`${HOME}/orders/${workOrderId}`);
    revalidatePath(`/app/admin/maintenance/orders/${workOrderId}`);
    revalidatePath(HOME);
  }
  return fromResult(formData, result, 'Saved.');
}
