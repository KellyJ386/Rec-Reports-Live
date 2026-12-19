// The GET handler behind every photo route (/app/incidents/photos/<id>, /app/maintenance/photos/<id>).
// One photo per request, checked by the database each time; the answer is never cached or stored.
// Another site cannot embed a photo (Sec-Fetch-Site), so nobody can make a person's browser open,
// and for an accident photo audit, a photo behind their back.
import { z } from 'zod';
import { getSessionContext } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import type { Result } from '@/lib/db-errors';
import { sameSiteFetch } from './fetch-site';
import { isJpeg } from './jpeg';
import { photoResponse } from './storage';

const NO_STORE = { 'Cache-Control': 'private, no-store, max-age=0' };

function plain(status: number, text: string): Response {
  return new Response(text, {
    status,
    headers: {
      ...NO_STORE,
      'Content-Type': 'text/plain; charset=utf-8',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}

export async function servePhoto(
  request: Request,
  rawId: string,
  open: (photoId: string) => Promise<Result<Uint8Array>>,
): Promise<Response> {
  if (!sameSiteFetch(request.headers.get('sec-fetch-site'))) return plain(403, 'Not allowed.');
  const id = z.guid().safeParse(rawId);
  if (!id.success) return plain(404, 'Not found.');
  // Redirects to /sign-in when there is no session.
  const ctx = await getSessionContext();
  if (mfaStepPath(ctx.mfaStep)) return plain(401, 'Finish signing in first.');
  const photo = await open(id.data);
  // A refusal and a missing photo look the same.
  if (!photo.ok || !isJpeg(photo.data)) return plain(404, 'Not found.');
  return photoResponse(photo.data);
}
