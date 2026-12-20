// "Download CSV" of the compare table on /app/admin/attention: the same admin_attention counts
// for every location the person can list, read with their own session (never the service-role
// key), so the database decides each count. Counts and location names only; a count the person
// may not see is a blank cell, never 0. Never cached.
import { z } from 'zod';
import { getActiveOrganization, getSessionContext } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import { sameSiteDownload } from '@/lib/photos/fetch-site';
import { loadAllAttention } from '@/experiences/admin/attention-all';
import { compareCsv, compareTable } from '@/experiences/admin/attention-compare';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const NO_STORE = {
  'Cache-Control': 'private, no-store, max-age=0',
  'X-Content-Type-Options': 'nosniff',
};

function plain(status: number, text: string): Response {
  return new Response(text, {
    status,
    headers: { 'Content-Type': 'text/plain; charset=utf-8', ...NO_STORE },
  });
}

// The route takes no query parameters; anything else is refused.
const querySchema = z.object({}).strict();

export async function GET(request: Request) {
  if (!sameSiteDownload(request.headers.get('sec-fetch-site'))) return plain(403, 'Not allowed.');
  const query = querySchema.safeParse(Object.fromEntries(new URL(request.url).searchParams));
  if (!query.success) return plain(400, 'Not a valid address.');
  const ctx = await getSessionContext(); // redirects to /sign-in when there is no session
  if (mfaStepPath(ctx.mfaStep)) return plain(401, 'Finish signing in first.');
  const active = await getActiveOrganization();
  if (!active) return plain(404, 'Not found.');
  if (!ctx.memberships.some((m) => m.organizationId === active.organizationId)) {
    return plain(404, 'Not found.');
  }
  const all = await loadAllAttention(active.organizationId);
  if (!all.ok) return plain(500, all.message);
  const csv = compareCsv(compareTable(all.data));
  const day = new Date().toISOString().slice(0, 10);
  return new Response(csv, {
    status: 200,
    headers: {
      'Content-Type': 'text/csv; charset=utf-8',
      'Content-Disposition': `attachment; filename="needs-attention-${day}.csv"`,
      ...NO_STORE,
    },
  });
}
