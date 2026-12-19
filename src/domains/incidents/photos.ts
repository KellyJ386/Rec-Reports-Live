// Photos of incident and accident reports (migration 20261214000100). Every step goes through the
// caller's own session: the database reserves a photo and its exact path, Storage takes the file
// only at that path (its policies), and the database checks the file before the photo is shown.
//
// Accident photos are Restricted, like injury details: only an accidents admin opens one, every
// open writes a "viewed" row to the audit log, and nothing here logs a photo or its path. The
// person who reported an accident may add photos but only ever learns how many they sent.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type Result } from '@/lib/db-errors';
import { deletePhotoFile, getPhotoFile, putPhotoFile } from '@/lib/photos/storage';
import { MAX_PHOTOS_PER_ITEM, preparePhoto } from '@/lib/photos/jpeg';

const BUCKET = 'incident-photos' as const;

export type ReportPhoto = Pick<
  Tables<'incident_photos'>,
  | 'id'
  | 'incident_kind'
  | 'status'
  | 'byte_size'
  | 'uploaded_by_person_id'
  | 'created_at'
  | 'ready_at'
>;

const PHOTO_COLUMNS =
  'id, incident_kind, status, byte_size, uploaded_by_person_id, created_at, ready_at';

/** The finished photos of a report the caller may see (row-level security decides), oldest first. */
export async function listReportPhotos(
  orgId: string,
  incidentId: string,
): Promise<Result<ReportPhoto[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('incident_photos')
    .select(PHOTO_COLUMNS)
    .eq('organization_id', orgId)
    .eq('incident_id', incidentId)
    .eq('status', 'ready')
    .order('ready_at')
    .order('id')
    .limit(MAX_PHOTOS_PER_ITEM); // row-cap: at most 10 photos per report
  if (error) return failure(error);
  return ok(data ?? []);
}

/**
 * Add a photo to a report: reserve, upload, finish. The submission id makes a retry safe (the
 * same reservation comes back and a file that already arrived is kept). Returns the photo id.
 */
export async function addReportPhoto(
  incidentId: string,
  clientSubmissionId: string,
  file: Uint8Array,
): Promise<Result<string>> {
  const prepared = preparePhoto(file);
  if (!prepared.ok) return prepared;
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('begin_incident_photo', {
    p_incident_id: incidentId,
    p_client_submission_id: clientSubmissionId,
  });
  if (error) return failure(error);
  const reserved = data?.[0];
  if (!reserved) return failure({ message: 'not allowed', code: '42501' });
  // A replay of a photo that is already finished (or whose file already arrived) needs no upload.
  const early = await supabase.rpc('finish_incident_photo', { p_photo_id: reserved.photo_id });
  if (!early.error) return ok(reserved.photo_id);
  if (!/did not arrive/i.test(early.error.message ?? '')) return failure(early.error);
  const put = await putPhotoFile(BUCKET, reserved.storage_path, prepared.bytes);
  if (!put.ok) return put;
  const finished = await supabase.rpc('finish_incident_photo', { p_photo_id: reserved.photo_id });
  if (finished.error) return failure(finished.error);
  return ok(reserved.photo_id);
}

/** The bytes of one photo, if the caller may open it (an accident photo: audited). */
export async function openReportPhoto(photoId: string): Promise<Result<Uint8Array>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('open_incident_photo', { p_photo_id: photoId });
  if (error) return failure(error);
  if (!data) return failure({ message: 'not allowed', code: '42501' });
  return getPhotoFile(BUCKET, data);
}

/** Remove a photo (the module's admin) and delete its file. */
export async function removeReportPhoto(photoId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('remove_incident_photo', { p_photo_id: photoId });
  if (error) return failure(error);
  if (data) {
    // The photo is removed and shown to nobody even if this fails; the file is then left hidden.
    await deletePhotoFile(BUCKET, data);
  }
  return ok(null);
}

/** Record a PDF export of a report in the audit log. Call before building the PDF. */
export async function recordReportExport(incidentId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('record_incident_export', { p_incident_id: incidentId });
  if (error) return failure(error);
  return ok(null);
}
