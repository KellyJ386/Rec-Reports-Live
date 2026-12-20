'use server';

// Adding and removing photos of incident and accident reports. The database decides who may do
// either (and refuses an archived report); these actions only read the form, check the file and
// pass it on. Nothing here logs a photo, its path or anything about the report.
import { revalidatePath } from 'next/cache';
import {
  BAD_ID,
  activeOrgId,
  guid,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { addReportPhoto, removeReportPhoto } from '@/domains/incidents';
import { MAX_PHOTO_BYTES, PHOTO_MISSING, PHOTO_TOO_BIG } from '@/lib/photos/jpeg';

function refresh(incidentId: string) {
  revalidatePath(`/app/incidents/${incidentId}`);
  revalidatePath(`/app/admin/incidents/${incidentId}`);
  revalidatePath(`/app/admin/accidents/${incidentId}`);
}

/** Add one photo to a report (the reporter, or the module's admin). */
export async function addReportPhotoAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await activeOrgId();
  const incidentId = guid(formData, 'incident_id');
  const submissionId = guid(formData, 'client_submission_id');
  if (!incidentId || !submissionId) return { ok: false, message: BAD_ID };
  const file = formData.get('photo');
  if (!(file instanceof File) || file.size === 0) return { ok: false, message: PHOTO_MISSING };
  if (file.size > MAX_PHOTO_BYTES) return { ok: false, message: PHOTO_TOO_BIG };
  const result = await addReportPhoto(
    incidentId,
    submissionId,
    new Uint8Array(await file.arrayBuffer()),
  );
  if (!result.ok) return { ok: false, message: result.message };
  refresh(incidentId);
  return { ok: true, message: 'Photo added.' };
}

/** Remove a photo (the module's admin). The incident id is only used to refresh the pages. */
export async function removeReportPhotoAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await activeOrgId();
  const photoId = guid(formData, 'photo_id');
  const incidentId = guid(formData, 'incident_id');
  if (!photoId) return { ok: false, message: BAD_ID };
  const result = await removeReportPhoto(photoId);
  if (!result.ok) return { ok: false, message: result.message };
  if (incidentId) refresh(incidentId);
  return { ok: true, message: 'Photo removed.' };
}
