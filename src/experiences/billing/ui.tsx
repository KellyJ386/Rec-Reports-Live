// Plain shared pieces of the billing screens. Server components with no state.
import Link from 'next/link';
import { PAYMENT_METHOD_OPTIONS, centsToInput, type CustomerRow } from '@/domains/billing';
import { buildHref } from '@/lib/paging';

export const BILLING_PATH = '/app/admin/billing';

/** The billing sections as a row of links. Rates and settings are for billing admins. */
export function BillingNav({ locationId, isAdmin }: { locationId?: string; isAdmin: boolean }) {
  const link = (path: string, label: string) => (
    <Link href={buildHref(`${BILLING_PATH}${path}`, { location: locationId })}>{label}</Link>
  );
  return (
    <p>
      {link('', 'Billing home')} | {link('/customers', 'Customers')} |{' '}
      {link('/invoices', 'Invoices')} | {link('/aging', 'Who owes us')} |{' '}
      {link('/contracts', 'Season contracts')}
      {isAdmin ? (
        <>
          {' '}
          | {link('/rates', 'Rates')} | {link('/settings', 'Settings')}
        </>
      ) : null}
    </p>
  );
}

export function CustomerSelect({
  customers,
  name = 'customer_id',
  value,
  required = true,
  blankLabel = 'Choose a customer',
}: {
  customers: readonly Pick<CustomerRow, 'id' | 'name' | 'archived_at'>[];
  name?: string;
  value?: string | null;
  required?: boolean;
  blankLabel?: string;
}) {
  return (
    <select name={name} required={required} defaultValue={value ?? ''}>
      <option value="" disabled={required}>
        {blankLabel}
      </option>
      {customers.map((c) => (
        <option key={c.id} value={c.id}>
          {c.name}
          {c.archived_at ? ' (archived)' : ''}
        </option>
      ))}
    </select>
  );
}

/** A dollars box: the person types 125.50, the server turns it into cents. */
export function MoneyField({
  name,
  label,
  cents,
  required = true,
}: {
  name: string;
  label: string;
  cents?: number | null;
  required?: boolean;
}) {
  return (
    <p>
      <label>
        {label} ($){' '}
        <input
          name={name}
          inputMode="decimal"
          size={10}
          maxLength={14}
          required={required}
          defaultValue={cents === null || cents === undefined ? '' : centsToInput(cents)}
        />
      </label>
    </p>
  );
}

export function MethodSelect({ name = 'method' }: { name?: string }) {
  return (
    <select name={name} defaultValue="check">
      {PAYMENT_METHOD_OPTIONS.map((o) => (
        <option key={o.value} value={o.value}>
          {o.label}
        </option>
      ))}
    </select>
  );
}
