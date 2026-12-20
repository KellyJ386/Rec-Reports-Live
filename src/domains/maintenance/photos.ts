// Photos of work orders (migration 20261214000100): the owner of a work order or a maintenance
// admin adds them (a "before" and an "after" shot, a broken part, a model plate); whoever reads the
// work order sees them; a maintenance admin may remove one. Every step goes through the caller's
// own session: the database reserves a photo and its exact path, Storage takes the file only at
// that path (its policies), and the database checks the file before the photo is shown.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type Result } from '@/lib/db-errors';
import { deletePhotoFile, getPhotoFile, putPhotoFile } from '@/lib/photos/storage';
import { MAX_PHOTOS_PER_ITEM, preparePhoto } from '@/lib/photos/jpeg';

const BUCKET = 'work-order-photos' as const;

export type WorkOrderPhoto = Pick<
  Tables<'work_order_photos'>,
  'id' | 'status' | 'byte_size' | 'uploaded_by_person_id' | 'created_at' | 'ready_at'
>;

const PHOTO_COLUMNS = 'id, status, byte_size, uploaded_by_person_id, created_at, ready_at';

/** The finished photos of a work order the caller may see, oldest first. */
export async function listWorkOrderPhotos(
  orgId: string,
  workOrderId: string,
): Promise<Result<WorkOrderPhoto[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('work_order_photos')
    .select(PHOTO_COLUMNS)
    .eq('organization_id', orgId)
    .eq('work_order_id', workOrderId)
    .eq('status', 'ready')
    .order('ready_at')
    .order('id')
    .limit(MAX_PHOTOS_PER_ITEM); // row-cap: at most 10 photos per work order
  if (error) return failure(error);
  return ok(data ?? []);
}

/** Add a photo to a work order: reserve, upload, finish. Safe to retry with the same id. */
export async function addWorkOrderPhoto(
  workOrderId: string,
  clientSubmissionId: string,
  file: Uint8Array,
): Promise<Result<string>> {
  const prepared = preparePhoto(file);
  if (!prepared.ok) return prepared;
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('begin_work_order_photo', {
    p_work_order_id: workOrderId,
    p_client_submission_id: clientSubmissionId,
  });
  if (error) return failure(error);
  const reserved = data?.[0];
  if (!reserved) return failure({ message: 'not allowed', code: '42501' });
  // A replay of a photo that is already finished (or whose file already arrived) needs no upload.
  const early = await supabase.rpc('finish_work_order_photo', { p_photo_id: reserved.photo_id });
  if (!early.error) return ok(reserved.photo_id);
  if (!/did not arrive/i.test(early.error.message ?? '')) return failure(early.error);
  const put = await putPhotoFile(BUCKET, reserved.storage_path, prepared.bytes);
  if (!put.ok) return put;
  const finished = await supabase.rpc('finish_work_order_photo', { p_photo_id: reserved.photo_id });
  if (finished.error) return failure(finished.error);
  return ok(reserved.photo_id);
}

/** The bytes of one photo, if the caller may read its work order. */
export async function openWorkOrderPhoto(photoId: string): Promise<Result<Uint8Array>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('open_work_order_photo', { p_photo_id: photoId });
  if (error) return failure(error);
  if (!data) return failure({ message: 'not allowed', code: '42501' });
  return getPhotoFile(BUCKET, data);
}

/** Remove a photo (a maintenance admin) and delete its file. */
export async function removeWorkOrderPhoto(photoId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('remove_work_order_photo', { p_photo_id: photoId });
  if (error) return failure(error);
  if (data) await deletePhotoFile(BUCKET, data);
  return ok(null);
}
