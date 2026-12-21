import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ActionForm } from '@/experiences/admin/action-form';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { requireAdminArea, permissionAnywhere } from '@/experiences/admin/access';
import { archiveCustomerAction, saveCustomerAction } from '@/experiences/admin/actions/billing';
import { guidParam } from '@/experiences/admin/page-params';
import { ArchivedMark, ErrorMessage } from '@/experiences/admin/ui';
import { BillingNav } from '@/experiences/billing/ui';
import { CustomerFields } from '@/experiences/billing/customer-fields';
import {
  contractStatusLabel,
  formatCents,
  formatDateOnly,
  getCustomer,
  invoiceLabel,
  invoiceStatusLabel,
  listContracts,
  listInvoices,
} from '@/domains/billing';

export const metadata = { title: 'Customer | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function CustomerPage({ params }: { params: Promise<{ id: string }> }) {
  const id = guidParam((await params).id);
  const { orgId, access } = await requireAdminArea('canBilling');
  const found = await getCustomer(orgId, id);
  if (!found.ok) return <ErrorMessage message={found.message} />;
  if (!found.data) notFound();
  const customer = found.data;
  const [invoices, contracts, canEdit] = await Promise.all([
    listInvoices(orgId, { customerId: id }),
    listContracts(orgId, { customerId: id }),
    permissionAnywhere(orgId, 'billing', 'edit'),
  ]);
  return (
    <main>
      <h1>
        {customer.name}
        <ArchivedMark archivedAt={customer.archived_at} />
      </h1>
      <BillingNav isAdmin={access.canBillingAdmin} />
      <p>
        <Link href="/app/admin/billing/customers">Back to customers</Link>
      </p>
      <h2>Invoices</h2>
      {invoices.ok && invoices.data.length === 0 ? <p>No invoices yet.</p> : null}
      {!invoices.ok ? <ErrorMessage message={invoices.message} /> : null}
      <ul>
        {(invoices.ok ? invoices.data : []).map((i) => (
          <li key={i.id}>
            <Link href={`/app/admin/billing/invoices/${i.id}`}>{invoiceLabel(i)}</Link>:{' '}
            {invoiceStatusLabel(i.status)}, {formatCents(i.total_cents)}, owing{' '}
            {formatCents(i.balance_cents)}
          </li>
        ))}
      </ul>
      <h2>Season contracts</h2>
      {contracts.ok && contracts.data.length === 0 ? <p>None.</p> : null}
      <ul>
        {(contracts.ok ? contracts.data : []).map((c) => (
          <li key={c.id}>
            <Link href={`/app/admin/billing/contracts/${c.id}`}>{c.name}</Link>:{' '}
            {contractStatusLabel(c.status)}, {formatDateOnly(c.starts_on)} to{' '}
            {formatDateOnly(c.ends_on)}
          </li>
        ))}
      </ul>
      {canEdit ? (
        <>
          <h2>Details</h2>
          <ActionForm action={saveCustomerAction} submitLabel="Save">
            <CustomerFields customer={customer} />
          </ActionForm>
          <h2>{customer.archived_at ? 'Bring back' : 'Archive'}</h2>
          <ConfirmAction
            action={archiveCustomerAction}
            label={customer.archived_at ? 'Bring back this customer' : 'Archive this customer'}
            question={customer.archived_at ? 'Yes, bring them back' : 'Yes, archive this customer'}
            fields={{ customer_id: customer.id, archived: customer.archived_at ? 'no' : 'yes' }}
          />
        </>
      ) : null}
    </main>
  );
}
