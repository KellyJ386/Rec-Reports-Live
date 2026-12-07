'use server';

import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import { locationModuleSchema, setLocationModule } from '@/domains/organizations';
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

export async function setLocationModuleAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  // The database allows an organization admin or a locations_spaces admin at this location, and
  // only the organization admin may turn a module off.
  await requireModulePermission(orgId, locationId, 'locations_spaces', 'admin');
  const choice = str(formData, 'enabled');
  const parsed = locationModuleSchema.safeParse({
    location_id: locationId,
    module_key: str(formData, 'module_key'),
    enabled: choice === 'on' ? true : choice === 'off' ? false : null,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await setLocationModule(parsed.data);
  if (result.ok) revalidatePath('/app', 'layout');
  return fromResult(
    formData,
    result,
    parsed.data.enabled
      ? 'Turned on.'
      : 'Turned off here. Its data is hidden, not deleted, and it comes back when you turn it on.',
  );
}
