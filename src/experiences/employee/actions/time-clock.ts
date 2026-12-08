'use server';

// Clocking in and out. The location comes from a hidden field or a choice that the server checks
// against the caller's time_clock level; the person is always the caller (the database takes it
// from the session). A server-rendered submission id makes a double press write one punch.
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission, requireOrgMember } from '@/lib/auth';
import { firstIssue } from '@/lib/auth/schemas';
import {
  BAD_ID,
  activeOrgId,
  bad,
  guid,
  str,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { backPath } from '@/experiences/time-clock/paths';
import {
  clockIn,
  clockInSchema,
  clockOut,
  clockOutSchema,
  getOpenPunch,
  parseBreakMinutes,
} from '@/domains/time-clock';

function refresh() {
  revalidatePath('/app');
  revalidatePath('/app/time');
  revalidatePath('/app/schedule');
}

export async function clockInAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, 'Choose where you are working.');
  await requireModulePermission(orgId, locationId, 'time_clock', 'edit');
  const parsed = clockInSchema.safeParse({
    location_id: locationId,
    client_submission_id: str(formData, 'client_submission_id').trim(),
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await clockIn(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`${backPath(str(formData, 'back'))}?clock=in`);
}

export async function clockOutAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const membership = await requireOrgMember(orgId);
  if (!membership.personId) return bad(formData, BAD_ID);
  const open = await getOpenPunch(orgId, membership.personId);
  if (!open.ok) return bad(formData, open.message);
  if (!open.data) return bad(formData, 'You are not clocked in. Reload the page.');
  await requireModulePermission(orgId, open.data.location_id, 'time_clock', 'edit');
  const parsed = clockOutSchema.safeParse({
    break_minutes: parseBreakMinutes(str(formData, 'break_minutes')),
    client_submission_id: str(formData, 'client_submission_id').trim(),
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await clockOut(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`${backPath(str(formData, 'back'))}?clock=out`);
}
