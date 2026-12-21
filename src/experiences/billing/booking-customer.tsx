import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { hasPermission } from '@/experiences/admin/access';
import {
  setBookingCustomerAction,
  setBookingPriceAction,
  setSeriesCustomerAction,
  automaticBookingPriceAction,
} from '@/experiences/admin/actions/billing';
import { ErrorMessage } from '@/experiences/admin/ui';
import { BILLING_PATH, CustomerSelect, MoneyField } from './ui';
import {
  formatCents,
  getBookingCharge,
  getBookingInvoice,
  invoiceLabel,
  listCustomers,
  priceSourceLabel,
} from '@/domains/billing';

/**
 * The "Customer" box on a booking page, for billing editors only (billing = edit at the booking's
 * location). It reads only through the billing domain; the scheduling domain knows nothing about
 * money. Nothing is shown to anyone else, not even that billing exists.
 */
export async function BookingCustomerBox({
  orgId,
  bookingId,
  locationId,
  seriesId,
  cancelled,
  imported = false,
}: {
  orgId: string;
  bookingId: string;
  locationId: string;
  seriesId: string | null;
  cancelled: boolean;
  /** An imported booking is billed by the system it came from (the database refuses: not_billable). */
  imported?: boolean;
}) {
  if (!(await hasPermission(orgId, locationId, 'billing', 'edit'))) return null;
  if (imported) {
    return (
      <section>
        <h2>Customer</h2>
        <p>Billed elsewhere. This booking comes from an outside schedule, so bill it there.</p>
      </section>
    );
  }
  const [charge, customers, invoice] = await Promise.all([
    getBookingCharge(orgId, bookingId),
    listCustomers(orgId),
    getBookingInvoice(orgId, bookingId),
  ]);
  if (!charge.ok) return <ErrorMessage message={charge.message} />;
  const list = customers.ok ? customers.data : [];
  const current = charge.data ? list.find((c) => c.id === charge.data?.customer_id) : undefined;
  const onInvoice = invoice.ok ? invoice.data : null;
  const price = charge.data ? charge.data.amount_cents : null;
  return (
    <section>
      <h2>Customer</h2>
      {charge.data ? (
        <p>
          {current ? (
            <Link href={`${BILLING_PATH}/customers/${current.id}`}>{current.name}</Link>
          ) : (
            'A customer'
          )}
          .{' '}
          {price === null
            ? 'No price yet. Add a rate for this space, or set the price below.'
            : `Price ${formatCents(price)} (${priceSourceLabel(charge.data.price_source)}).`}
          {onInvoice ? (
            <>
              {' '}
              On invoice{' '}
              <Link href={`${BILLING_PATH}/invoices/${onInvoice.id}`}>
                {invoiceLabel(onInvoice)}
              </Link>
              .
            </>
          ) : null}
        </p>
      ) : (
        <p>No customer yet.</p>
      )}
      {cancelled ? null : (
        <>
          <ActionForm action={setBookingCustomerAction} submitLabel="Save customer">
            <input type="hidden" name="booking_id" value={bookingId} />
            <p>
              <label>
                Customer{' '}
                <CustomerSelect
                  customers={list}
                  value={charge.data?.customer_id}
                  required={false}
                  blankLabel="No customer"
                />
              </label>
            </p>
          </ActionForm>
          {seriesId && charge.data ? (
            <ActionForm
              action={setSeriesCustomerAction}
              submitLabel="Use this customer for the whole weekly booking"
            >
              <input type="hidden" name="booking_id" value={bookingId} />
              <input type="hidden" name="customer_id" value={charge.data.customer_id} />
            </ActionForm>
          ) : null}
          {charge.data ? (
            <ActionForm action={setBookingPriceAction} submitLabel="Set the price">
              <input type="hidden" name="booking_id" value={bookingId} />
              <MoneyField name="amount" label="Price" cents={price} />
              {onInvoice ? (
                <p>This booking is on an invoice. Issued invoices keep their price.</p>
              ) : null}
            </ActionForm>
          ) : null}
          {charge.data?.price_source === 'manual' ? (
            <ActionForm action={automaticBookingPriceAction} submitLabel="Use the automatic price">
              <input type="hidden" name="booking_id" value={bookingId} />
            </ActionForm>
          ) : null}
        </>
      )}
    </section>
  );
}
