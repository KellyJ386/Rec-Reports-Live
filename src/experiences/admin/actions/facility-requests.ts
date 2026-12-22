'use server';

// The request queue on /app/admin/facility (Phase 8): approve a request (it is booked through
// create_booking, so every booking rule applies) or decline it with a reason the requester reads.
// The request is read first with the caller's session (RLS shows it only to its requester and to
// facility_schedule editors at its location) and the caller is checked for edit there; the
// database checks both again. A decline reason is never logged.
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
} from './helpers';
import {
  approveBookingRequest,
  bookingRequestApproveSchema,
  bookingRequestDeclineSchema,
  declineBookingRequest,
  getBookingRequest,
} from '@/domains/scheduling';

const PATH = '/app/admin/facility';

async function requestScope(orgId: string, formData: FormData) {
  const requestId = guid(formData, 'request_id');
  if (!requestId) return null;
  const found = await getBookingRequest(orgId, requestId);
  if (!found.ok || !found.data) return null;
  await requireModulePermission(orgId, found.data.location_id, 'facility_schedule', 'edit');
  return found.data;
}

function refresh() {
  revalidatePath(PATH);
  revalidatePath('/app/facility');
}

/** Approve: books the space. A clash or a closed time is refused in plain words; it keeps waiting. */
export async function approveBookingRequestAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const req = await requestScope(orgId, formData);
  if (!req) return bad(formData, BAD_ID);
  const parsed = bookingRequestApproveSchema.safeParse({
    request_id: req.id,
    override: str(formData, 'override') === 'yes',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  if (parsed.data.override) {
    await requireModulePermission(orgId, req.location_id, 'facility_schedule', 'admin');
  }
  const result = await approveBookingRequest(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Approved and booked.');
}

/** Decline with a reason (1 to 500 characters). The requester reads it on their requests page. */
export async function declineBookingRequestAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const req = await requestScope(orgId, formData);
  if (!req) return bad(formData, BAD_ID);
  const parsed = bookingRequestDeclineSchema.safeParse({
    request_id: req.id,
    reason: str(formData, 'reason'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await declineBookingRequest(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Declined.');
}
