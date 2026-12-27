'use server';

// Recording a reading. The location comes from a hidden field that the server checks against the
// caller's readings level; the reading type must be one in use at that location (read with the
// caller's session, so RLS applies). The person and the time come from the database. A
// server-rendered submission id makes a double press write one reading; the page is reloaded after
// a save so the next reading gets a new one. The form is read by
// readingInputFromForm, which the offline sync uses too. "What was done" is never logged.
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import {
  BAD_ID,
  activeOrgId,
  bad,
  guid,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { readingInputFromForm } from '@/experiences/employee/reading-input';
import { getLocation } from '@/domains/organizations';
import { listReadingTypes, recordReading } from '@/domains/readings';

export async function recordReadingAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'readings', 'edit');
  const location = await getLocation(orgId, locationId);
  if (!location.ok || !location.data) return bad(formData, BAD_ID);
  const parsed = await readingInputFromForm(formData, {
    timeZone: location.data.timezone,
    nowMs: Date.now(),
    savedAt: null,
    loadTypes: () => listReadingTypes(orgId, locationId, { activeOnly: true }),
  });
  if (!parsed.ok) return bad(formData, parsed.message);
  const result = await recordReading(parsed.value);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath('/app/readings');
  redirect(`/app/readings?location=${locationId}&saved=${parsed.outOfRange ? 'out' : '1'}`);
}
