'use server';

// Who gets the weekly, monthly, quarterly and year-end report emails at a location (reports admin
// there). One form per person: the boxes as they are now (hidden) and as ticked; only a changed
// period is sent. The database stores a difference from the default only, and checks everything
// again (a person who cannot see reports there cannot be turned on).
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import {
  BAD_ID,
  activeOrgId,
  bad,
  good,
  guid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';
import { PERIODS, recipientSettingSchema, setPeriodReportRecipient } from '@/domains/reports';

const PATH = '/app/admin/report-emails';

export async function saveReportEmailsAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const personId = guid(formData, 'person_id');
  if (!locationId || !personId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'reports', 'admin');
  let changed = 0;
  for (const period of PERIODS) {
    const was = str(formData, `was_${period}`) === 'true';
    const now = formData.get(period) === 'on';
    if (was === now) continue;
    const parsed = recipientSettingSchema.safeParse({
      location_id: locationId,
      person_id: personId,
      period,
      enabled: now,
    });
    if (!parsed.success) return zodProblem(formData, parsed.error);
    const result = await setPeriodReportRecipient(parsed.data);
    if (!result.ok) {
      if (changed > 0) revalidatePath(PATH);
      return bad(formData, result.message);
    }
    changed += 1;
  }
  if (changed === 0) return good('Nothing changed.');
  revalidatePath(PATH);
  return good('Saved.');
}
