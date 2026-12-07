'use server';

// Entering a headcount. The location comes from a hidden field that the server checks against the
// caller's access. The "where" choice is either a space or a counting point of a space; the
// server looks the point up, so the space always comes from the database, never from the form.
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import { firstIssue } from '@/lib/auth/schemas';
import {
  BAD_ID,
  activeOrgId,
  bad,
  guid,
  str,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { parseCount, parseWhere } from '@/experiences/employee/headcount-form';
import { countRecordSchema, listPoints, recordCount } from '@/domains/headcounts';

export async function recordCountAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const where = parseWhere(str(formData, 'where'));
  if (!locationId || !where) return bad(formData, 'Choose where you counted.');
  await requireModulePermission(orgId, locationId, 'headcounts', 'edit');
  let spaceId = where.kind === 'space' ? where.id : '';
  let pointId: string | null = null;
  if (where.kind === 'point') {
    const points = await listPoints(orgId, locationId);
    const point = points.ok ? points.data.find((p) => p.id === where.id) : undefined;
    if (!point) return bad(formData, BAD_ID);
    spaceId = point.space_id;
    pointId = point.id;
  }
  const note = str(formData, 'note').trim();
  const parsed = countRecordSchema.safeParse({
    location_id: locationId,
    space_id: spaceId,
    count: parseCount(str(formData, 'count')),
    client_submission_id: str(formData, 'client_submission_id').trim(),
    point_id: pointId,
    note: note === '' ? null : note,
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await recordCount(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath('/app/headcounts');
  revalidatePath('/app');
  redirect(`/app/headcounts?location=${locationId}&added=1`);
}
