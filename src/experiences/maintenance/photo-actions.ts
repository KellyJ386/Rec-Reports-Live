'use server';

// Adding and removing photos of work orders. The database decides who may do
// either (and refuses a cancelled work order); these actions only read the form, check the file and
// pass it on. Nothing here logs a photo or its path.
import { revalidatePath } from 'next/cache';
import {
  BAD_ID,
  activeOrgId,
  guid,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { addWorkOrderPhoto, removeWorkOrderPhoto } from '@/domains/maintenance';
import { MAX_PHOTO_BYTES, PHOTO_MISSING, PHOTO_TOO_BIG } from '@/lib/photos/jpeg';

function refresh(workOrderId: string) {
  revalidatePath(`/app/maintenance/orders/${workOrderId}`);
  revalidatePath(`/app/admin/maintenance/orders/${workOrderId}`);
}

/** Add one photo to a work order (its owner, or a maintenance admin). */
export async function addWorkOrderPhotoAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await activeOrgId();
  const workOrderId = guid(formData, 'work_order_id');
  const submissionId = guid(formData, 'client_submission_id');
  if (!workOrderId || !submissionId) return { ok: false, message: BAD_ID };
  const file = formData.get('photo');
  if (!(file instanceof File) || file.size === 0) return { ok: false, message: PHOTO_MISSING };
  if (file.size > MAX_PHOTO_BYTES) return { ok: false, message: PHOTO_TOO_BIG };
  const result = await addWorkOrderPhoto(
    workOrderId,
    submissionId,
    new Uint8Array(await file.arrayBuffer()),
  );
  if (!result.ok) return { ok: false, message: result.message };
  refresh(workOrderId);
  return { ok: true, message: 'Photo added.' };
}

/** Remove a photo (a maintenance admin). The work order id is only used to refresh the pages. */
export async function removeWorkOrderPhotoAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await activeOrgId();
  const photoId = guid(formData, 'photo_id');
  const workOrderId = guid(formData, 'work_order_id');
  if (!photoId) return { ok: false, message: BAD_ID };
  const result = await removeWorkOrderPhoto(photoId);
  if (!result.ok) return { ok: false, message: result.message };
  if (workOrderId) refresh(workOrderId);
  return { ok: true, message: 'Photo removed.' };
}
