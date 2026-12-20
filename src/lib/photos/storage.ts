// Photo files in Supabase Storage, always with the signed-in person's own session (never the
// service-role key), so the storage.objects policies of migration 20261214000100 decide every
// upload, read and delete. The buckets are private: nothing here makes a public or signed URL.
// Photos reach the browser only through the app's own photo routes, which check the person each
// time. Callers pass a bucket and an exact path that the database handed out.
import { createClient } from '@/lib/supabase/server';
import { failure, ok, type Result } from '@/lib/db-errors';

export type PhotoBucket = 'incident-photos' | 'work-order-photos';

export const PHOTO_UPLOAD_FAILED = 'The photo did not upload. Try again.';
export const PHOTO_READ_FAILED = 'That photo could not be shown.';

/** Upload a prepared JPEG to its reserved path. Never overwrites (upsert off). */
export async function putPhotoFile(
  bucket: PhotoBucket,
  path: string,
  bytes: Uint8Array,
): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.storage.from(bucket).upload(path, bytes, {
    contentType: 'image/jpeg',
    cacheControl: '0',
    upsert: false,
  });
  if (error) {
    // A retry of an upload that already arrived: the file is there, so finishing can go on.
    const status = (error as { statusCode?: string | number }).statusCode;
    if (String(status) === '409' || /already exists/i.test(error.message)) return ok(null);
    return { ok: false, message: PHOTO_UPLOAD_FAILED };
  }
  return ok(null);
}

/** The bytes of a photo the database just let the caller open. */
export async function getPhotoFile(bucket: PhotoBucket, path: string): Promise<Result<Uint8Array>> {
  const supabase = await createClient();
  const { data, error } = await supabase.storage.from(bucket).download(path);
  if (error || !data) return { ok: false, message: PHOTO_READ_FAILED };
  return ok(new Uint8Array(await data.arrayBuffer()));
}

/** Delete the file of a photo the caller just removed. A failure leaves the file hidden. */
export async function deletePhotoFile(bucket: PhotoBucket, path: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.storage.from(bucket).remove([path]);
  if (error) return failure({ message: error.message });
  return ok(null);
}

/** A response for a photo's bytes: never cached or stored, never sniffed as anything else. */
export function photoResponse(bytes: Uint8Array): Response {
  return new Response(bytes as BodyInit, {
    status: 200,
    headers: {
      'Content-Type': 'image/jpeg',
      'Content-Length': String(bytes.length),
      'Cache-Control': 'private, no-store, max-age=0',
      'Content-Disposition': 'inline',
      'X-Content-Type-Options': 'nosniff',
      'Content-Security-Policy': "default-src 'none'; sandbox",
    },
  });
}
