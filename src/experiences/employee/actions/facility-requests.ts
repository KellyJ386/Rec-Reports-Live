'use server';

// Asking for a space, withdrawing a request, joining and leaving a waitlist (Phase 8). The
// location is a hidden field the server checks against the caller's facility_schedule level
// (view); the database checks it again on the row's own location. A contact name and note are
// never logged and never put back in a message.
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import { firstIssue } from '@/lib/auth/schemas';
import {
  BAD_ID,
  activeOrgId,
  bad,
  good,
  guid,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { getLocationMap } from '@/experiences/employee/access';
import { buildHref } from '@/lib/paging';
import {
  bookingRequestCreateSchema,
  bookingRequestWithdrawSchema,
  joinWaitlist,
  leaveWaitlist,
  requestBooking,
  waitlistJoinSchema,
  waitlistLeaveSchema,
  withdrawBookingRequest,
} from '@/domains/scheduling';
import { blankToNull, fieldsOf, readOneOff } from '../facility-form';

const REQUESTS = '/app/facility/requests';

async function locationZone(orgId: string, locationId: string): Promise<string | null> {
  return (await getLocationMap(orgId)).get(locationId)?.timezone ?? null;
}

/** Ask for a space at one time. An editor approves or declines it. */
export async function requestBookingAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'view');
  const zone = await locationZone(orgId, locationId);
  if (!zone) return bad(formData, BAD_ID);
  const f = fieldsOf(formData);
  const range = readOneOff(f, zone);
  if (!range.ok) return bad(formData, range.message);
  const parsed = bookingRequestCreateSchema.safeParse({
    location_id: locationId,
    space_id: f.get('space_id').trim(),
    title: f.get('title'),
    kind: f.get('kind'),
    ...range.value,
    client_submission_id: f.get('client_submission_id').trim(),
    contact_name: blankToNull(f.get('contact_name')),
    contact_note: blankToNull(f.get('contact_note')),
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await requestBooking(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(REQUESTS);
  redirect(buildHref(REQUESTS, { sent: 1 }));
}

/** Withdraw your own request while it waits. */
export async function withdrawBookingRequestAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  // Only the requester can withdraw: the database checks the row's owner (42501 for anyone else).
  await activeOrgId();
  const parsed = bookingRequestWithdrawSchema.safeParse({
    request_id: guid(formData, 'request_id') ?? '',
  });
  if (!parsed.success) return bad(formData, BAD_ID);
  const result = await withdrawBookingRequest(parsed.data.request_id);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(REQUESTS);
  return good('Withdrawn.');
}

/** Wait for a space at a time that is taken. Nothing is booked: you are told if it frees up. */
export async function joinWaitlistAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'view');
  const zone = await locationZone(orgId, locationId);
  if (!zone) return bad(formData, BAD_ID);
  const f = fieldsOf(formData);
  const range = readOneOff(f, zone);
  if (!range.ok) return bad(formData, range.message);
  const parsed = waitlistJoinSchema.safeParse({
    location_id: locationId,
    space_id: f.get('space_id').trim(),
    window_start: range.value.start_at,
    window_end: range.value.end_at,
    client_submission_id: f.get('client_submission_id').trim(),
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await joinWaitlist(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(REQUESTS);
  redirect(buildHref(REQUESTS, { waiting: 1 }));
}

/** Leave a waitlist (your own entry). */
export async function leaveWaitlistAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await activeOrgId();
  const parsed = waitlistLeaveSchema.safeParse({ entry_id: guid(formData, 'entry_id') ?? '' });
  if (!parsed.success) return bad(formData, BAD_ID);
  const result = await leaveWaitlist(parsed.data.entry_id);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(REQUESTS);
  return good('You left the waitlist.');
}
