// RinkReports' server swaps a one-time pass here (ADR-0010): POST JSON with the link secret in
// `Authorization: Bearer`. No cookies (the proxy skips /api/rink-link/). Every refusal answers the
// same 404 so a caller cannot tell a wrong secret from a used pass. Nothing is logged but codes.
import { bearerToken, swapRequestSchema, swapRinkPass } from '@/domains/rink-link';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const MAX_BODY = 2048;
const HEADERS = {
  'Cache-Control': 'no-store',
  'Content-Type': 'application/json',
  'X-Content-Type-Options': 'nosniff',
} as const;

function answer(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status, headers: HEADERS });
}
const notFound = () => answer(404, { error: 'not_found' });

export async function POST(request: Request): Promise<Response> {
  const secret = bearerToken(request.headers.get('authorization'));
  if (!secret) return notFound();
  if (!(request.headers.get('content-type') ?? '').toLowerCase().startsWith('application/json')) {
    return answer(415, { error: 'json_only' });
  }
  const declared = Number(request.headers.get('content-length') ?? '0');
  if (!Number.isFinite(declared) || declared > MAX_BODY) return answer(413, { error: 'too_large' });
  let text: string;
  try {
    text = await request.text();
  } catch {
    return answer(400, { error: 'bad_request' });
  }
  if (text.length > MAX_BODY) return answer(413, { error: 'too_large' });
  let json: unknown;
  try {
    json = JSON.parse(text);
  } catch {
    return answer(400, { error: 'bad_request' });
  }
  const parsed = swapRequestSchema.safeParse(json);
  if (!parsed.success) return answer(400, { error: 'bad_request' });
  const result = await swapRinkPass(secret, parsed.data);
  switch (result.status) {
    case 'ok':
      return answer(200, result.data);
    case 'refused':
      return notFound();
    case 'slow_down':
      return answer(429, { error: 'slow_down' });
    default:
      return answer(503, { error: 'try_again' });
  }
}

export function GET(): Response {
  return answer(405, { error: 'post_only' });
}
