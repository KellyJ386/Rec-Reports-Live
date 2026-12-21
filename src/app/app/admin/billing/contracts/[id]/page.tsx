import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ActionForm } from '@/experiences/admin/action-form';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { hasPermission, requireAdminArea } from '@/experiences/admin/access';
import {
  activateContractAction,
  attachContractBookingsAction,
  cancelContractAction,
  generateContractInvoiceAction,
  saveContractAction,
} from '@/experiences/admin/actions/billing';
import { guidParam } from '@/experiences/admin/page-params';
import { ErrorMessage } from '@/experiences/admin/ui';
import { BILLING_PATH, BillingNav } from '@/experiences/billing/ui';
import { ContractFields } from '@/experiences/billing/contract-fields';
import {
  contractStatusLabel,
  formatCents,
  formatDateOnly,
  formatMonth,
  getContract,
  invoiceLabel,
  invoiceStatusLabel,
  listCustomers,
  listInvoices,
} from '@/domains/billing';

export const metadata = { title: 'Season contract | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function ContractPage({ params }: { params: Promise<{ id: string }> }) {
  const id = guidParam((await params).id);
  const { orgId, access } = await requireAdminArea('canBilling');
  const found = await getContract(orgId, id);
  if (!found.ok) return <ErrorMessage message={found.message} />;
  if (!found.data) notFound();
  const c = found.data;
  const [customers, invoices, canEdit, canAdmin] = await Promise.all([
    listCustomers(orgId, true),
    listInvoices(orgId, { contractId: id }),
    hasPermission(orgId, c.location_id, 'billing', 'edit'),
    hasPermission(orgId, c.location_id, 'billing', 'admin'),
  ]);
  const customer = (customers.ok ? customers.data : []).find((x) => x.id === c.customer_id);
  const fixed = { contract_id: c.id };
  return (
    <main>
      <h1>{c.name}</h1>
      <BillingNav locationId={c.location_id} isAdmin={access.canBillingAdmin} />
      <p>
        <Link href={`${BILLING_PATH}/contracts?location=${c.location_id}`}>Back to contracts</Link>
      </p>
      <p>
        {contractStatusLabel(c.status)}. {customer?.name ?? 'A customer'},{' '}
        {formatDateOnly(c.starts_on)} to {formatDateOnly(c.ends_on)}, {formatCents(c.hourly_cents)}{' '}
        an hour, invoiced on day {c.bill_day} of each month.
        {c.last_invoiced_month
          ? ` Last month invoiced: ${formatMonth(c.last_invoiced_month)}.`
          : ''}
      </p>
      <p>Each month the system makes a draft invoice. Nothing is issued or sent for you.</p>
      {canEdit && c.status === 'draft' ? (
        <>
          <ActionForm action={activateContractAction} submitLabel="Start the contract">
            <input type="hidden" name="contract_id" value={c.id} />
          </ActionForm>
          <h2>Change</h2>
          <ActionForm action={saveContractAction} submitLabel="Save">
            <ContractFields
              locationId={c.location_id}
              customers={customers.ok ? customers.data : []}
              contract={c}
            />
          </ActionForm>
        </>
      ) : null}
      {canEdit && c.status === 'active' ? (
        <>
          <h2>Bookings</h2>
          <ActionForm action={attachContractBookingsAction} submitLabel="Attach their bookings">
            <input type="hidden" name="contract_id" value={c.id} />
            <p>Attaches this customer&apos;s bookings in the season to the contract rate.</p>
          </ActionForm>
          <h2>Invoice now</h2>
          <ActionForm
            action={generateContractInvoiceAction}
            submitLabel="Make the draft invoice now"
          >
            <input type="hidden" name="contract_id" value={fixed.contract_id} />
          </ActionForm>
        </>
      ) : null}
      {canAdmin && (c.status === 'draft' || c.status === 'active') ? (
        <>
          <h2>Cancel</h2>
          <ConfirmAction
            action={cancelContractAction}
            label="Cancel this contract"
            question="Yes, cancel this contract"
            fields={{ contract_id: c.id }}
          />
        </>
      ) : null}
      <h2>Invoices</h2>
      {invoices.ok && invoices.data.length === 0 ? <p>None yet.</p> : null}
      <ul>
        {(invoices.ok ? invoices.data : []).map((i) => (
          <li key={i.id}>
            <Link href={`${BILLING_PATH}/invoices/${i.id}`}>{invoiceLabel(i)}</Link>
            {i.period_month ? ` ${formatMonth(i.period_month)}` : ''}:{' '}
            {invoiceStatusLabel(i.status)}, {formatCents(i.total_cents)}
          </li>
        ))}
      </ul>
    </main>
  );
}
