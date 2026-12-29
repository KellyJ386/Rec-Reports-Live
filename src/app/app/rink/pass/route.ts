// /app/rink/pass?link=&tile=&nonce= (ADR-0010): RinkReports' open page sends the signed-in person
// here with the phone's one-time value; Rec Reports issues a 60-second pass for that tile and sends
// the browser back to the fixed RinkReports return path. The pass is never logged or shown, the
// answer is never cached, and no Referer leaves with it.
import { NextResponse } from 'next/server';
import { getSessionContext } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import { getRinkReportsUrl } from '@/lib/env';
import { issueRinkPass, passRequestSchema, returnUrl } from '@/domains/rink-link';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const HEADERS = {
  'Cache-Control': 'private, no-store, max-age=0',
  'Referrer-Policy': 'no-referrer',
  'X-Content-Type-Options': 'nosniff',
} as const;

function plain(status: number, text: string): Response {
  return new Response(text, {
    status,
    headers: { ...HEADERS, 'Content-Type': 'text/plain; charset=utf-8' },
  });
}

export async function GET(request: Request): Promise<Response> {
  const base = getRinkReportsUrl();
  if (!base) return plain(404, 'RinkReports is not set up yet.');
  const params = new URL(request.url).searchParams;
  const parsed = passRequestSchema.safeParse({
    link: params.get('link') ?? '',
    tile: params.get('tile') ?? '',
    nonce: params.get('nonce') ?? '',
  });
  if (!parsed.success) return plain(400, 'That rink link is not valid. Open the tile again.');
  const ctx = await getSessionContext(); // redirects to /sign-in when there is no session
  const step = mfaStepPath(ctx.mfaStep);
  if (step)
    return NextResponse.redirect(new URL(step, request.url), { status: 303, headers: HEADERS });
  const pass = await issueRinkPass(parsed.data.link, parsed.data.tile, parsed.data.nonce);
  if (!pass.ok) return plain(403, pass.message);
  return NextResponse.redirect(returnUrl(base, parsed.data.link, pass.data), {
    status: 303,
    headers: HEADERS,
  });
}
