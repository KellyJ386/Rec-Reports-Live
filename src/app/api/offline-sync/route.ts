// POST /api/offline-sync: the phone sends what it queued while offline (slice 5d). Signed in with
// the person's own session cookie; same-origin JSON only; zod-checked; each item replayed with
// its client_submission_id (src/experiences/employee/offline-sync/core.ts). Never logs a body.
import { NextResponse, type NextRequest } from 'next/server';
import { getSessionContext } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import { runOfflineSync, syncRequestSchema } from '@/experiences/employee/offline-sync/core';
import { realSyncDeps } from '@/experiences/employee/offline-sync/deps';
import { sameOriginJson } from '@/experiences/employee/offline-sync/request-checks';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const MAX_BODY_BYTES = 512 * 1024;
const NO_STORE = { 'Cache-Control': 'no-store' };

function answer(status: number, body: unknown) {
  return NextResponse.json(body, { status, headers: NO_STORE });
}

export async function POST(request: NextRequest) {
  const check = sameOriginJson({
    origin: request.headers.get('origin'),
    host: request.headers.get('x-forwarded-host') ?? request.headers.get('host'),
    contentType: request.headers.get('content-type'),
    fetchSite: request.headers.get('sec-fetch-site'),
  });
  if (!check.ok) return answer(check.status, { error: check.error });

  const text = await request.text();
  if (text.length > MAX_BODY_BYTES) return answer(413, { error: 'too_large' });
  let json: unknown;
  try {
    json = JSON.parse(text);
  } catch {
    return answer(400, { error: 'invalid' });
  }
  const parsed = syncRequestSchema.safeParse(json);
  if (!parsed.success) return answer(400, { error: 'invalid' });

  // Redirects to /sign-in when there is no session; the phone keeps the queue and tries later.
  const ctx = await getSessionContext();
  if (mfaStepPath(ctx.mfaStep)) return answer(401, { error: 'second_step' });
  // Someone else is signed in on this phone: send nothing, keep the queue for its owner.
  if (parsed.data.owner !== ctx.userId) return answer(403, { error: 'owner' });

  const results = await runOfflineSync(parsed.data, await realSyncDeps());
  return answer(200, { results });
}
