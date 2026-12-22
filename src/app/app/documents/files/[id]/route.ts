// One version of a document (slice 7c), for whoever the database lets open it: the current
// version for the document's readers, an older one for documents admins only
// (open_document_version, asked on every request). Never cached or stored; another site cannot
// make a person's browser fetch it (Sec-Fetch-Site). Pictures open in the browser in a sandbox;
// every other type downloads (opensInline).
import { z } from 'zod';
import { getSessionContext } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import { sameSiteFetch } from '@/lib/photos/fetch-site';
import { contentDisposition, openDocumentVersion, opensInline } from '@/domains/documents';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const NO_STORE = 'private, no-store, max-age=0';

function plain(status: number, text: string): Response {
  return new Response(text, {
    status,
    headers: {
      'Cache-Control': NO_STORE,
      'Content-Type': 'text/plain; charset=utf-8',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}

export async function GET(request: Request, { params }: { params: Promise<{ id: string }> }) {
  if (!sameSiteFetch(request.headers.get('sec-fetch-site'))) return plain(403, 'Not allowed.');
  const id = z.guid().safeParse((await params).id);
  if (!id.success) return plain(404, 'Not found.');
  // Redirects to /sign-in when there is no session.
  const ctx = await getSessionContext();
  if (mfaStepPath(ctx.mfaStep)) return plain(401, 'Finish signing in first.');
  const opened = await openDocumentVersion(id.data);
  // A refusal and a missing file look the same.
  if (!opened.ok) return plain(404, 'Not found.');
  const { bytes, fileName, mimeType } = opened.data;
  const inline = opensInline(mimeType);
  return new Response(bytes as BodyInit, {
    status: 200,
    headers: {
      'Content-Type': mimeType,
      'Content-Length': String(bytes.length),
      'Cache-Control': NO_STORE,
      'Content-Disposition': contentDisposition(fileName, inline),
      'X-Content-Type-Options': 'nosniff',
      'Content-Security-Policy': "default-src 'none'; sandbox",
    },
  });
}
