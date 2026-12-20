'use server';

// Entering a headcount. The location comes from a hidden field that the server checks against the
// caller's access. The "where" choice is either a space or a counting point of a space; the
// server looks the point up, so the space always comes from the database, never from the form.
// The form is read by headcountFromForm, which the offline sync uses too.
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import { activeOrgId, bad, guid, type AdminFormState } from '@/experiences/admin/actions/helpers';
import { CHOOSE_WHERE, headcountFromForm } from '@/experiences/employee/headcount-input';
import { listPoints, recordCount } from '@/domains/headcounts';

export async function recordCountAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, CHOOSE_WHERE);
  await requireModulePermission(orgId, locationId, 'headcounts', 'edit');
  // Counted now: the online form has no time. The offline sync passes the time it was counted.
  const parsed = await headcountFromForm(formData, {
    locationId,
    countedAt: null,
    loadPoints: () => listPoints(orgId, locationId),
  });
  if (!parsed.ok) return bad(formData, parsed.message);
  const result = await recordCount(parsed.value);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath('/app/headcounts');
  revalidatePath('/app');
  redirect(`/app/headcounts?location=${locationId}&added=1`);
}
