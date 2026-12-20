// The aging table as a CSV file, for a billing viewer at the location. Every cell is guarded
// against spreadsheet formulas (csvCell). Never cached.
import { z } from 'zod';
import { getActiveOrganization, getSessionContext, requireModulePermission } from '@/lib/auth';
import { mfaStepPath } from '@/lib/auth/mfa';
import { sameSiteDownload } from '@/lib/photos/fetch-site';
import { AGING_BUCKETS, agingBucketLabel, billingAging, localDate, toCsv } from '@/domains/billing';
import { getLocation } from '@/domains/organizations';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

const KEYS = {
  current: 'current_cents',
  days_1_30: 'days_1_30_cents',
  days_31_60: 'days_31_60_cents',
  days_61_90: 'days_61_90_cents',
  over_90: 'over_90_cents',
} as const;

function plain(status: number, text: string): Response {
  return new Response(text, {
    status,
    headers: { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'private, no-store' },
  });
}

/** Whole cents as dollars, e.g. 12345 -> "123.45", from integers only. */
function dollars(cents: number): string {
  return `${Math.trunc(cents / 100)}.${String(cents % 100).padStart(2, '0')}`;
}

export async function GET(request: Request) {
  if (!sameSiteDownload(request.headers.get('sec-fetch-site'))) return plain(403, 'Not allowed.');
  const ctx = await getSessionContext();
  if (mfaStepPath(ctx.mfaStep)) return plain(401, 'Finish signing in first.');
  const active = await getActiveOrganization();
  if (!active) return plain(404, 'Not found.');
  const locationId = z.guid().safeParse(new URL(request.url).searchParams.get('location'));
  if (!locationId.success) return plain(404, 'Not found.');
  await requireModulePermission(active.organizationId, locationId.data, 'billing', 'view');
  const place = await getLocation(active.organizationId, locationId.data);
  const zone = place.ok && place.data ? place.data.timezone : 'UTC';
  const today = localDate(Date.now(), zone);
  const res = await billingAging(locationId.data, today);
  if (!res.ok) return plain(500, 'Could not make the file.');
  const csv = toCsv([
    ['Customer', ...AGING_BUCKETS.map(agingBucketLabel), 'Total owed'],
    ...res.data.map((r) => [
      r.customer_name,
      ...AGING_BUCKETS.map((b) => dollars(r[KEYS[b]])),
      dollars(r.total_cents),
    ]),
  ]);
  return new Response(csv, {
    status: 200,
    headers: {
      'Content-Type': 'text/csv; charset=utf-8',
      'Content-Disposition': `attachment; filename="who-owes-us-${today}.csv"`,
      'Cache-Control': 'private, no-store, max-age=0',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}
