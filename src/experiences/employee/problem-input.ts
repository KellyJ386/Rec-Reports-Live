// Reading a maintenance problem report out of its form. Shared by the Server Action (typed now)
// and the offline sync (typed earlier, sent from the phone's queue, Phase 14), so both build
// exactly the same report_maintenance_problem input. Not a 'use server' file. The location is
// checked by the caller (permission) before this runs. A summary is free text: it is never logged
// and never repeated in a message.
import { firstIssue } from '@/lib/auth/schemas';
import { BAD_ID, optionalGuid, str } from '@/experiences/admin/actions/helpers';
import { problemReportSchema, type ProblemReport } from '@/domains/maintenance';

export function problemFromForm(
  formData: FormData,
  place: { locationId: string },
): { ok: true; value: ProblemReport } | { ok: false; message: string } {
  const spaceId = optionalGuid(formData, 'space_id');
  const assetId = optionalGuid(formData, 'asset_id');
  if (spaceId === undefined || assetId === undefined) return { ok: false, message: BAD_ID };
  const parsed = problemReportSchema.safeParse({
    location_id: place.locationId,
    summary: str(formData, 'summary'),
    urgency: str(formData, 'urgency') || 'normal',
    space_id: spaceId,
    asset_id: assetId,
    client_submission_id: str(formData, 'client_submission_id').trim(),
  });
  return parsed.success
    ? { ok: true, value: parsed.data }
    : { ok: false, message: firstIssue(parsed.error) };
}
