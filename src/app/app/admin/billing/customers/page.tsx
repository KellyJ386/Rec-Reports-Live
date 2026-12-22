import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea, permissionAnywhere } from '@/experiences/admin/access';
import { saveCustomerAction } from '@/experiences/admin/actions/billing';
import { ArchivedMark, ErrorMessage } from '@/experiences/admin/ui';
import { BillingNav } from '@/experiences/billing/ui';
import { CustomerFields } from '@/experiences/billing/customer-fields';
import { listCustomers } from '@/domains/billing';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Customers | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function CustomersPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireAdminArea('canBilling');
  const sp = await searchParams;
  const all = firstParam(sp.show) === 'all';
  const [res, canEdit] = await Promise.all([
    listCustomers(orgId, all),
    permissionAnywhere(orgId, 'billing', 'edit'),
  ]);
  if (!res.ok) return <ErrorMessage message={res.message} />;
  return (
    <main>
      <ModuleConsole name="billing" />
      <BillingNav isAdmin={access.canBillingAdmin} />
      <p>
        {all ? (
          <Link href="/app/admin/billing/customers">Hide archived</Link>
        ) : (
          <Link href="/app/admin/billing/customers?show=all">Show archived too</Link>
        )}
      </p>
      {res.data.length === 0 ? <p>No customers yet.</p> : null}
      <ul>
        {res.data.map((c) => (
          <li key={c.id}>
            <Link href={`/app/admin/billing/customers/${c.id}`}>{c.name}</Link>
            <ArchivedMark archivedAt={c.archived_at} />
          </li>
        ))}
      </ul>
      {canEdit ? (
        <>
          <h2>Add a customer</h2>
          <ActionForm action={saveCustomerAction} submitLabel="Add customer">
            <CustomerFields />
          </ActionForm>
        </>
      ) : null}
    </main>
  );
}
