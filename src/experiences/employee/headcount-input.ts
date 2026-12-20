// Reading a headcount out of its form. Shared by the Server Action (typed now) and the offline
// sync (typed earlier, sent from the phone's queue, Phase 14), so both build exactly the same
// record_headcount input. Not a 'use server' file. The location is checked by the caller
// (permission) before this runs. The "where" choice is a space or a counting point; a point is
// looked up on the server, so the space always comes from the database, never from the form.
import { firstIssue } from '@/lib/auth/schemas';
import { BAD_ID, str } from '@/experiences/admin/actions/helpers';
import { parseCount, parseWhere } from '@/experiences/employee/headcount-form';
import { countRecordSchema, type CountRecord } from '@/domains/headcounts';
import type { Result } from '@/lib/db-errors';

export const CHOOSE_WHERE = 'Choose where you counted.';

export async function headcountFromForm(
  formData: FormData,
  place: {
    locationId: string;
    /** When the count was taken (UTC ISO), or null for now (the online form). */
    countedAt: string | null;
    /** The location's active counting points (listPoints). */
    loadPoints: () => Promise<Result<readonly { id: string; space_id: string }[]>>;
  },
): Promise<{ ok: true; value: CountRecord } | { ok: false; message: string }> {
  const where = parseWhere(str(formData, 'where'));
  if (!where) return { ok: false, message: CHOOSE_WHERE };
  let spaceId = where.kind === 'space' ? where.id : '';
  let pointId: string | null = null;
  if (where.kind === 'point') {
    const points = await place.loadPoints();
    // A failed lookup keeps its own message (the offline sync tries it again later).
    if (!points.ok) return { ok: false, message: points.message };
    const point = points.data.find((p) => p.id === where.id);
    if (!point) return { ok: false, message: BAD_ID };
    spaceId = point.space_id;
    pointId = point.id;
  }
  const note = str(formData, 'note').trim();
  const parsed = countRecordSchema.safeParse({
    location_id: place.locationId,
    space_id: spaceId,
    count: parseCount(str(formData, 'count')),
    client_submission_id: str(formData, 'client_submission_id').trim(),
    point_id: pointId,
    note: note === '' ? null : note,
    ...(place.countedAt ? { counted_at: place.countedAt } : {}),
  });
  return parsed.success
    ? { ok: true, value: parsed.data }
    : { ok: false, message: firstIssue(parsed.error) };
}
