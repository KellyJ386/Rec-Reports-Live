// The checks of the document upload route (slice 7c), pure so vitest tests them. A file of up
// to 25 MB is too big for a Server Action (their limit stays 3 MB for every other form), so a
// plain HTML form posts it to a route handler, which makes its own cross-site and size checks:
// the Origin must be this site's (expectedOrigin, from SITE_URL in production), Sec-Fetch-Site
// same-origin where sent, Content-Length at most the file limit plus room for the form, and the
// body is read with a hard stop at that size whatever the header said.
import { MAX_DOCUMENT_BYTES } from '@/domains/documents';

/** The file plus the form's other fields and the multipart boundaries. */
export const MAX_UPLOAD_BODY_BYTES = MAX_DOCUMENT_BYTES + 64 * 1024;

/** Reads a body as bytes, stopping as soon as it passes `max`. */
export async function readBytesLimited(
  body: ReadableStream<Uint8Array> | null,
  max: number,
): Promise<{ ok: true; bytes: Uint8Array } | { ok: false }> {
  if (!body) return { ok: true, bytes: new Uint8Array() };
  const reader = body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > max) {
      await reader.cancel().catch(() => undefined);
      return { ok: false };
    }
    chunks.push(value);
  }
  const all = new Uint8Array(size);
  let at = 0;
  for (const c of chunks) {
    all.set(c, at);
    at += c.byteLength;
  }
  return { ok: true, bytes: all };
}

/** multipart/form-data only (what an HTML form with a file sends). */
export function isMultipart(contentType: string | null): boolean {
  return (contentType ?? '').split(';')[0]?.trim().toLowerCase() === 'multipart/form-data';
}

/**
 * The answers the upload route may put in the address (?upload=<key>). Only these fixed sentences
 * are ever shown, never text from the address.
 */
export const UPLOAD_RESULTS = {
  added: 'File added.',
  missing: 'Choose a file.',
  too_big: 'A file is at most 25 MB.',
  type: 'That file type is not allowed. Use PDF, Word, Excel, PowerPoint, text, CSV, PNG or JPEG.',
  mismatch: 'That file is not what its name says. Check it and try again.',
  name: 'Rename the file (1 to 200 characters) and try again.',
  archived: 'This document is archived. Restore it first.',
  busy: 'Another file for this document is still uploading. Wait a minute and try again.',
  full: 'This document has 200 versions already.',
  slow: 'That took too long. Add the file again.',
  denied: 'You are not allowed to do that.',
  too_fast: "You're doing that too fast. Wait a minute and try again.",
  failed: 'The file was not added. Try again.',
} as const;
export type UploadResult = keyof typeof UPLOAD_RESULTS;

/** The key for a plain-language refusal (from logic.ts or mapDbError), or "failed". */
export function uploadResultKey(message: string): UploadResult {
  for (const [key, text] of Object.entries(UPLOAD_RESULTS)) {
    if (text === message) return key as UploadResult;
  }
  return 'failed';
}

export function uploadResultText(key: string | undefined): { ok: boolean; text: string } | null {
  if (!key || !(key in UPLOAD_RESULTS)) return null;
  return { ok: key === 'added', text: UPLOAD_RESULTS[key as UploadResult] };
}
