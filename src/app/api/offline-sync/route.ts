// /api/offline-sync (slice 5d). Signed in with the person's own session cookie; same-origin only
// (the Origin must be SITE_URL's origin in production); never logs a body.
//
// GET: who is signed in, `{ owner }` (the auth user id). The phone asks before it trusts a page
// (src/lib/offline/owners.ts): no session is a redirect to /sign-in, a pending second step 401.
// POST: the phone sends what it queued while offline. The size is checked from Content-Length,
// then the session, then the body is read (at most 512 kB, counted in bytes), zod-checked and
// each item replayed with its client_submission_id (src/experiences/employee/offline-sync/core.ts).
import { NextResponse, type NextRequest } from 'next/server';
import { getSessionContext } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import { runOfflineSync, syncRequestSchema } from '@/experiences/employee/offline-sync/core';
import { realSyncDeps } from '@/experiences/employee/offline-sync/deps';
import {
  MAX_BODY_BYTES,
  declaredTooLarge,
  expectedOrigin,
  readBodyLimited,
  sameOrigin,
  sameOriginJson,
} from '@/experiences/employee/offline-sync/request-checks';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const NO_STORE = { 'Cache-Control': 'no-store' };

function answer(status: number, body: unknown) {
  return NextResponse.json(body, { status, headers: NO_STORE });
}

function siteOrigin(request: NextRequest): string | null {
  return expectedOrigin({
    production: process.env.NODE_ENV === 'production',
    siteUrl: process.env.SITE_URL,
    requestOrigin: request.nextUrl.origin,
  });
}

export async function GET(request: NextRequest) {
  // A same-origin GET from fetch() carries Origin only in some browsers; Sec-Fetch-Site is what
  // keeps another site out (and CORS keeps it from reading the answer anyway).
  const site = request.headers.get('sec-fetch-site');
  if (site && site !== 'same-origin') return answer(403, { error: 'cross_site' });
  const origin = request.headers.get('origin');
  if (origin) {
    const check = sameOrigin({ origin, fetchSite: site }, siteOrigin(request));
    if (!check.ok) return answer(check.status, { error: check.error });
  }
  // Redirects to /sign-in when there is no session.
  const ctx = await getSessionContext();
  if (mfaStepPath(ctx.mfaStep)) return answer(401, { error: 'second_step' });
  return answer(200, { owner: ctx.userId });
}

export async function POST(request: NextRequest) {
  const check = sameOriginJson(
    {
      origin: request.headers.get('origin'),
      contentType: request.headers.get('content-type'),
      fetchSite: request.headers.get('sec-fetch-site'),
    },
    siteOrigin(request),
  );
  if (!check.ok) return answer(check.status, { error: check.error });
  if (declaredTooLarge(request.headers.get('content-length'), MAX_BODY_BYTES))
    return answer(413, { error: 'too_large' });

  // Redirects to /sign-in when there is no session; the phone keeps the queue and tries later.
  // Checked before the body is read, so nobody without a session makes the server parse JSON.
  const ctx = await getSessionContext();
  if (mfaStepPath(ctx.mfaStep)) return answer(401, { error: 'second_step' });

  const body = await readBodyLimited(request.body, MAX_BODY_BYTES);
  if (!body.ok) return answer(413, { error: 'too_large' });
  let json: unknown;
  try {
    json = JSON.parse(body.text);
  } catch {
    return answer(400, { error: 'invalid' });
  }
  const parsed = syncRequestSchema.safeParse(json);
  if (!parsed.success) return answer(400, { error: 'invalid' });

  // Someone else is signed in on this phone: send nothing, keep the queue for its owner.
  if (parsed.data.owner !== ctx.userId) return answer(403, { error: 'owner' });

  const results = await runOfflineSync(parsed.data, await realSyncDeps());
  return answer(200, { results });
}
