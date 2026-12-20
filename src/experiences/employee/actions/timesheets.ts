'use server';

// "These hours are right" (confirm your own timesheet) and the kiosk PIN, from My time. The person
// is always the caller (the database takes it from the session). The PIN is a secret: it is never
// echoed back to the form, never logged, and the form state carries only a sentence.
import { revalidatePath } from 'next/cache';
import { requireModulePermission, requireOrgMember } from '@/lib/auth';
import { firstIssue } from '@/lib/auth/schemas';
import {
  BAD_ID,
  activeOrgId,
  bad,
  fromResult,
  guid,
  str,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import {
  confirmTimesheet,
  periodQuerySchema,
  setMyPin,
  setPinSchema,
} from '@/domains/time-clock';

export async function confirmTimesheetAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'time_clock', 'edit');
  const parsed = periodQuerySchema.safeParse({
    location_id: locationId,
    period_start: str(formData, 'period_start').trim(),
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await confirmTimesheet(parsed.data);
  if (result.ok) revalidatePath('/app/time');
  return fromResult(formData, result, 'Thanks. Your hours are confirmed.');
}

export async function setPinAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const membership = await requireOrgMember(orgId);
  if (!membership.personId) return { ok: false, message: BAD_ID };
  const parsed = setPinSchema.safeParse({
    pin: str(formData, 'pin'),
    again: str(formData, 'again'),
  });
  // No `values`: a PIN is never sent back to the page.
  if (!parsed.success) return { ok: false, message: firstIssue(parsed.error) };
  const result = await setMyPin(orgId, parsed.data.pin);
  if (!result.ok) return { ok: false, message: result.message };
  revalidatePath('/app/time');
  return { ok: true, message: 'Your PIN is saved. Use it at the kiosk.' };
}
