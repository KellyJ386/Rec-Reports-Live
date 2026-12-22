import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { requireAdminArea } from '@/experiences/admin/access';
import { ErrorMessage } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { BILLING_PATH, BillingNav } from '@/experiences/billing/ui';
import {
  INVOICE_STATUSES,
  formatCents,
  formatDateOnly,
  invoiceLabel,
  invoiceStatusLabel,
  isOverdue,
  listCustomers,
  listInvoices,
  localDate,
} from '@/domains/billing';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Invoices | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function InvoicesPage({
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
  const statusParam = firstParam(sp.status);
  const status = (INVOICE_STATUSES as readonly string[]).includes(statusParam ?? '')
    ? statusParam
    : undefined;
  const customerParam = firstParam(sp.customer);
  const [res, customers] = await Promise.all([
    listInvoices(orgId, {
      locationId: location.id,
      status,
      customerId:
        customerParam && /^[0-9a-f-]{36}$/i.test(customerParam) ? customerParam : undefined,
    }),
    listCustomers(orgId, true),
  ]);
  if (!res.ok) return <ErrorMessage message={res.message} />;
  const names = new Map((customers.ok ? customers.data : []).map((c) => [c.id, c.name]));
  const today = localDate(currentTimeMs(), location.timezone);
  const filterLink = (label: string, value?: string) => (
    <Link
      href={buildHref(`${BILLING_PATH}/invoices`, {
        location: location.id,
        status: value,
        customer: customerParam,
      })}
    >
      {value === status ? <strong>{label}</strong> : label}
    </Link>
  );
  return (
    <main>
      <ModuleConsole name="billing" />
      <LocationLinks
        places={places}
        currentId={location.id}
        path={`${BILLING_PATH}/invoices`}
        params={{ status }}
      />
      <BillingNav locationId={location.id} isAdmin={isAdmin} />
      <p>
        <Link href={buildHref(`${BILLING_PATH}/invoices/new`, { location: location.id })}>
          Make an invoice
        </Link>
      </p>
      <p>
        {filterLink('All')} |{' '}
        {INVOICE_STATUSES.map((s, i) => (
          <span key={s}>
            {i > 0 ? ' | ' : ''}
            {filterLink(invoiceStatusLabel(s), s)}
          </span>
        ))}
      </p>
      {res.data.length === 0 ? <p>No invoices.</p> : null}
      <ul>
        {res.data.map((i) => (
          <li key={i.id}>
            <Link href={`${BILLING_PATH}/invoices/${i.id}`}>{invoiceLabel(i)}</Link>{' '}
            {names.get(i.customer_id) ?? 'A customer'}: {invoiceStatusLabel(i.status)}
            {isOverdue(i, today) ? ' (late)' : ''}, {formatCents(i.total_cents)}
            {i.due_on ? `, due ${formatDateOnly(i.due_on)}` : ''}, owing{' '}
            {formatCents(i.balance_cents)}
          </li>
        ))}
      </ul>
    </main>
  );
}
