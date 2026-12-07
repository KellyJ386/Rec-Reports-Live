'use server';

// Managing counting points at a location (headcounts = admin there). The location comes from a
// hidden field that the server checks against the caller's access; the database checks it again.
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
  archivePoint,
  listPoints,
  parseTimesText,
  pointArchiveSchema,
  pointSaveSchema,
  savePoint,
} from '@/domains/headcounts';

const PATH = '/app/admin/headcount-points';

export async function savePointAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const spaceId = guid(formData, 'space_id');
  if (!locationId || !spaceId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'headcounts', 'admin');
  const existing = str(formData, 'point_id').trim();
  const parsed = pointSaveSchema.safeParse({
    location_id: locationId,
    space_id: spaceId,
    label: str(formData, 'label'),
    times: parseTimesText(str(formData, 'times')),
    point_id: existing === '' ? null : existing,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await savePoint(parsed.data);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, parsed.data.point_id ? 'Saved.' : 'Added.');
}

export async function archivePointAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'headcounts', 'admin');
  const parsed = pointArchiveSchema.safeParse({
    point_id: str(formData, 'point_id').trim(),
    archived: str(formData, 'archived') !== 'no',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  // The point must belong to the location the caller was checked for.
  const points = await listPoints(orgId, locationId, true);
  if (!points.ok || !points.data.some((p) => p.id === parsed.data.point_id)) {
    return bad(formData, BAD_ID);
  }
  const result = await archivePoint(parsed.data.point_id, parsed.data.archived);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, parsed.data.archived ? 'Archived.' : 'Restored.');
}
