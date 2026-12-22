import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { requireAdminArea } from '@/experiences/admin/access';
import { ErrorMessage } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { BILLING_PATH, BillingNav } from '@/experiences/billing/ui';
import {
  agingBucketLabel,
  AGING_BUCKETS,
  billingAging,
  formatCents,
  lastJobRuns,
  listPaymentsSince,
  localDate,
  type AgingRow,
} from '@/domains/billing';
import { formatInZone } from '@/lib/time';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Billing | Rec Reports' };
export const dynamic = 'force-dynamic';

const BUCKET_KEY: Record<(typeof AGING_BUCKETS)[number], keyof AgingRow> = {
  current: 'current_cents',
  days_1_30: 'days_1_30_cents',
  days_31_60: 'days_31_60_cents',
  days_61_90: 'days_61_90_cents',
  over_90: 'over_90_cents',
};

export default async function BillingHomePage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canBilling');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'billing', 'view', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not have billing access at any location.</p>;
  const { location, places, isAdmin } = choice;
  const today = localDate(currentTimeMs(), location.timezone);
  const monthStart = `${today.slice(0, 7)}-01`;
  const [aging, paid, runs] = await Promise.all([
    billingAging(location.id, today),
    listPaymentsSince(orgId, monthStart),
    lastJobRuns(orgId, 20),
  ]);
  const rows = aging.ok ? aging.data : [];
  // Display sums of figures the database already worked out; nothing is saved from them.
  const sum = (key: keyof AgingRow) => rows.reduce((t, r) => t + Number(r[key] ?? 0), 0);
  const owed = sum('total_cents');
  const late = owed - sum('current_cents');
  const collected = paid.ok ? paid.data.reduce((t, p) => t + p.amount_cents, 0) : null;
  const lastRun = runs.ok ? runs.data.find((r) => r.location_id === location.id) : undefined;
  return (
    <main>
      <ModuleConsole name="billing" />
      <LocationLinks places={places} currentId={location.id} path={BILLING_PATH} />
      <BillingNav locationId={location.id} isAdmin={isAdmin} />
      {!aging.ok ? <ErrorMessage message={aging.message} /> : null}
      <ul>
        <li>Owed to us: {formatCents(owed)}</li>
        <li>
          Late: {formatCents(late)} (
          <Link href={buildHref(`${BILLING_PATH}/aging`, { location: location.id })}>see who</Link>)
        </li>
        <li>
          Collected this month (all locations):{' '}
          {collected === null ? 'Not available' : formatCents(collected)}
        </li>
        <li>
          Last season contract run:{' '}
          {lastRun
            ? `${formatInZone(lastRun.created_at, location.timezone)} (${lastRun.status})`
            : 'Not run yet'}
        </li>
      </ul>
      <h2>Owed by how late</h2>
      <ul>
        {AGING_BUCKETS.map((b) => (
          <li key={b}>
            {agingBucketLabel(b)}: {formatCents(sum(BUCKET_KEY[b]))}
          </li>
        ))}
      </ul>
      <p>Times are in the time zone of this location ({location.timezone}).</p>
    </main>
  );
}
