// Document files in Supabase Storage (slice 7c), always with the signed-in person's own session
// (never the service-role key), so the storage.objects policies of migration 20261222000300 decide
// every upload and read. The bucket is private and has no update or delete policy: nothing here
// makes a public or signed URL, and nothing deletes a file (old versions are kept). Files reach
// the browser only through /app/documents/files/<id>, which asks the database each time.
import { createClient } from '@/lib/supabase/server';
import { ok, type Result } from '@/lib/db-errors';

const BUCKET = 'documents';

export const DOCUMENT_UPLOAD_FAILED = 'The file did not upload. Try again.';
export const DOCUMENT_READ_FAILED = 'That file could not be opened.';

/** Upload a checked file to the exact path the database reserved. Never overwrites. */
export async function putDocumentFile(
  path: string,
  bytes: Uint8Array,
  mimeType: string,
): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.storage.from(BUCKET).upload(path, bytes, {
    contentType: mimeType,
    cacheControl: '0',
    upsert: false,
  });
  if (error) {
    // A retry of an upload that already arrived: finishing can go on.
    const status = (error as { statusCode?: string | number }).statusCode;
    if (String(status) === '409' || /already exists/i.test(error.message)) return ok(null);
    return { ok: false, message: DOCUMENT_UPLOAD_FAILED };
  }
  return ok(null);
}

/** The bytes of a version the database just let the caller open. */
export async function getDocumentFile(path: string): Promise<Result<Uint8Array>> {
  const supabase = await createClient();
  const { data, error } = await supabase.storage.from(BUCKET).download(path);
  if (error || !data) return { ok: false, message: DOCUMENT_READ_FAILED };
  return ok(new Uint8Array(await data.arrayBuffer()));
}
