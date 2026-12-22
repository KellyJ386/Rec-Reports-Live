import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import { saveContractAction } from '@/experiences/admin/actions/billing';
import { ErrorMessage } from '@/experiences/admin/ui';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { BILLING_PATH, BillingNav } from '@/experiences/billing/ui';
import { ContractFields } from '@/experiences/billing/contract-fields';
import {
  contractStatusLabel,
  formatDateOnly,
  listContracts,
  listCustomers,
} from '@/domains/billing';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Season contracts | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function ContractsPage({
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
  const canEdit = await choosePlace(orgId, 'billing', 'edit', location.id);
  const [res, customers] = await Promise.all([
    listContracts(orgId, { locationId: location.id }),
    listCustomers(orgId),
  ]);
  if (!res.ok) return <ErrorMessage message={res.message} />;
  const names = new Map((customers.ok ? customers.data : []).map((c) => [c.id, c.name]));
  const editable = canEdit.ok && !canEdit.none && canEdit.places.some((p) => p.id === location.id);
  const path = `${BILLING_PATH}/contracts`;
  return (
    <main>
      <ModuleConsole name="billing" />
      <LocationLinks places={places} currentId={location.id} path={path} />
      <BillingNav locationId={location.id} isAdmin={isAdmin} />
      {res.data.length === 0 ? <p>No season contracts here yet.</p> : null}
      <ul>
        {res.data.map((c) => (
          <li key={c.id}>
            <Link href={`${path}/${c.id}`}>{c.name}</Link>:{' '}
            {names.get(c.customer_id) ?? 'A customer'}, {contractStatusLabel(c.status)},{' '}
            {formatDateOnly(c.starts_on)} to {formatDateOnly(c.ends_on)}
          </li>
        ))}
      </ul>
      {editable && customers.ok ? (
        <>
          <h2>New season contract</h2>
          <ActionForm action={saveContractAction} submitLabel="Make the contract">
            <ContractFields locationId={location.id} customers={customers.data} />
          </ActionForm>
        </>
      ) : null}
    </main>
  );
}
