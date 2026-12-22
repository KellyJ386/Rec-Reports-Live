import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { requireAdminArea } from '@/experiences/admin/access';
import { ErrorMessage } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { BILLING_PATH, BillingNav } from '@/experiences/billing/ui';
import {
  AGING_BUCKETS,
  agingBucketLabel,
  billingAging,
  formatCents,
  localDate,
} from '@/domains/billing';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Who owes us | Rec Reports' };
export const dynamic = 'force-dynamic';

const KEYS = {
  current: 'current_cents',
  days_1_30: 'days_1_30_cents',
  days_31_60: 'days_31_60_cents',
  days_61_90: 'days_61_90_cents',
  over_90: 'over_90_cents',
} as const;

export default async function AgingPage({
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
  const res = await billingAging(location.id, today);
  if (!res.ok) return <ErrorMessage message={res.message} />;
  const path = `${BILLING_PATH}/aging`;
  return (
    <main>
      <ModuleConsole name="billing" />
      <LocationLinks places={places} currentId={location.id} path={path} />
      <BillingNav locationId={location.id} isAdmin={isAdmin} />
      <p>
        As of {today}, counted from each due date.{' '}
        <a href={buildHref(`${path}/csv`, { location: location.id })}>
          Download as a spreadsheet (CSV)
        </a>
      </p>
      {res.data.length === 0 ? <p>Nobody owes anything.</p> : null}
      {res.data.map((r) => (
        <section key={r.customer_id}>
          <h2>
            <Link href={`${BILLING_PATH}/customers/${r.customer_id}`}>{r.customer_name}</Link>:{' '}
            {formatCents(r.total_cents)}
          </h2>
          <ul>
            {AGING_BUCKETS.map((b) => (
              <li key={b}>
                {agingBucketLabel(b)}: {formatCents(r[KEYS[b]])}
              </li>
            ))}
          </ul>
        </section>
      ))}
    </main>
  );
}
