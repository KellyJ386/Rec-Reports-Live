'use server';

import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import { toInt } from '@/lib/text';
import {
  assignmentArchiveSchema,
  assignmentSaveSchema,
  saveAssignment,
  archiveAssignment,
} from '@/domains/checklists';
import {
  BAD_ID,
  activeOrgId,
  bad,
  fromResult,
  guid,
  optionalGuid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';

const PATH = '/app/admin/checklists';

function refresh() {
  revalidatePath(PATH);
  revalidatePath('/app/checklists', 'layout');
}

export async function saveAssignmentAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const spaceId = optionalGuid(formData, 'space_id');
  const jobTitleId = optionalGuid(formData, 'job_title_id');
  if (!locationId || spaceId === undefined || jobTitleId === undefined)
    return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'checklists', 'admin');
  const days = formData
    .getAll('days')
    .map((d) => (typeof d === 'string' ? toInt(d) : null))
    .filter((d): d is number => d !== null);
  const parsed = assignmentSaveSchema.safeParse({
    organization_id: orgId,
    location_id: locationId,
    template_id: str(formData, 'template_id').trim(),
    days_of_week: days,
    due_time: str(formData, 'due_time').trim(),
    window_minutes: toInt(formData.get('window_minutes')) ?? Number.NaN,
    space_id: spaceId,
    job_title_id: jobTitleId,
    assignment_id: optionalGuid(formData, 'assignment_id') ?? null,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveAssignment(parsed.data);
  if (result.ok) refresh();
  return fromResult(
    formData,
    result,
    parsed.data.assignment_id
      ? 'Saved. Runs that have not opened yet were rebuilt.'
      : 'Added. The first runs appear within 15 minutes.',
  );
}

export async function archiveAssignmentAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const id = guid(formData, 'assignment_id');
  if (!locationId || !id) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'checklists', 'admin');
  const archived = str(formData, 'archived') !== 'no';
  const parsed = assignmentArchiveSchema.safeParse({ assignment_id: id, archived });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await archiveAssignment(parsed.data.assignment_id, parsed.data.archived);
  if (result.ok) refresh();
  return fromResult(formData, result, archived ? 'Archived.' : 'Restored.');
}
