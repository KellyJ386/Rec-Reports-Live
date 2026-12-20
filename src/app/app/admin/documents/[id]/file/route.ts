// POST: add a file as the next version of a document (slice 7c). A plain HTML form posts here
// (multipart, no JavaScript needed), because a file of up to 25 MB is over the Server Action limit.
// Checks, in order: same origin (Origin and Sec-Fetch-Site), multipart, Content-Length, the
// session, documents admin somewhere in the active organization (403 otherwise, so a signed-in
// person without that access cannot make the server read 25 MB), then the body is read with a hard
// stop. The database decides who may add a file
// (begin_document_version, documents admin of the document's scope) and checks the stored file at
// finish. Answers with a redirect back to the document and a fixed result key; never logs a name.
import { NextResponse, type NextRequest } from 'next/server';
import { z } from 'zod';
import { getActiveOrganization, getSessionContext } from '@/lib/auth';
import { permissionAnywhere } from '@/experiences/admin/access';
import { mfaStepPath } from '@/lib/auth/mfa';
import { addDocumentVersion } from '@/domains/documents';
import {
  declaredTooLarge,
  expectedOrigin,
  sameOrigin,
} from '@/experiences/employee/offline-sync/request-checks';
import {
  MAX_UPLOAD_BODY_BYTES,
  isMultipart,
  readBytesLimited,
  uploadResultKey,
  type UploadResult,
} from '@/lib/documents/upload-request';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';
export const maxDuration = 60;

function plain(status: number, text: string): Response {
  return new Response(text, {
    status,
    headers: {
      'Cache-Control': 'no-store',
      'Content-Type': 'text/plain; charset=utf-8',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}

function back(request: NextRequest, documentId: string, result: UploadResult): Response {
  const url = new URL(`/app/admin/documents/${documentId}`, request.nextUrl.origin);
  url.searchParams.set('upload', result);
  return NextResponse.redirect(url, 303);
}

export async function POST(request: NextRequest, { params }: { params: Promise<{ id: string }> }) {
  const id = z.guid().safeParse((await params).id);
  if (!id.success) return plain(404, 'Not found.');
  const expected = expectedOrigin({
    production: process.env.NODE_ENV === 'production',
    siteUrl: process.env.SITE_URL,
    requestOrigin: request.nextUrl.origin,
  });
  const origin = sameOrigin(
    { origin: request.headers.get('origin'), fetchSite: request.headers.get('sec-fetch-site') },
    expected,
  );
  if (!origin.ok) return plain(403, 'Not allowed.');
  if (!isMultipart(request.headers.get('content-type'))) return plain(415, 'Send the form.');
  if (declaredTooLarge(request.headers.get('content-length'), MAX_UPLOAD_BODY_BYTES)) {
    return back(request, id.data, 'too_big');
  }
  // Redirects to /sign-in when there is no session; checked before the body is read.
  const ctx = await getSessionContext();
  if (mfaStepPath(ctx.mfaStep)) return plain(401, 'Finish signing in first.');
  // A cheap gate before the body (20261222000700 L5); the database still decides per document.
  const active = await getActiveOrganization();
  if (!active || !(await permissionAnywhere(active.organizationId, 'documents', 'admin'))) {
    return plain(403, 'Not allowed.');
  }

  const body = await readBytesLimited(request.body, MAX_UPLOAD_BODY_BYTES);
  if (!body.ok) return back(request, id.data, 'too_big');
  let form: FormData;
  try {
    form = await new Response(body.bytes as BodyInit, {
      headers: { 'content-type': request.headers.get('content-type') ?? '' },
    }).formData();
  } catch {
    return back(request, id.data, 'failed');
  }
  const submission = z.guid().safeParse(form.get('client_submission_id'));
  if (!submission.success) return back(request, id.data, 'failed');
  const file = form.get('file');
  if (!(file instanceof File) || file.size === 0) return back(request, id.data, 'missing');

  const result = await addDocumentVersion(
    id.data,
    submission.data,
    file.name,
    new Uint8Array(await file.arrayBuffer()),
  );
  return back(request, id.data, result.ok ? 'added' : uploadResultKey(result.message));
}
