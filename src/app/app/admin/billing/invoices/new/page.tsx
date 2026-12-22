import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import {
  createInvoiceFromBookingsAction,
  createManualInvoiceAction,
} from '@/experiences/admin/actions/billing';
import { ErrorMessage } from '@/experiences/admin/ui';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { BILLING_PATH, BillingNav, CustomerSelect } from '@/experiences/billing/ui';
import { lineAmountText, listCustomers, uninvoicedBookings } from '@/domains/billing';
import { listSpaces } from '@/domains/resources';
import { formatInZone } from '@/lib/time';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Make an invoice | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function NewInvoicePage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canBilling');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'billing', 'edit', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You cannot make invoices at any location.</p>;
  const { location, places, isAdmin } = choice;
  const [customers, spacesRes] = await Promise.all([
    listCustomers(orgId),
    listSpaces(orgId, location.id),
  ]);
  const spaceName = new Map((spacesRes.ok ? spacesRes.data : []).map((x) => [x.id, x.name]));
  if (!customers.ok) return <ErrorMessage message={customers.message} />;
  const customerId = firstParam(sp.customer);
  const picked = customers.data.find((c) => c.id === customerId);
  const bookings = picked ? await uninvoicedBookings(location.id, picked.id) : null;
  const path = `${BILLING_PATH}/invoices/new`;
  return (
    <main>
      <h1>Make an invoice</h1>
      <LocationLinks places={places} currentId={location.id} path={path} />
      <BillingNav locationId={location.id} isAdmin={isAdmin} />
      <form method="get" action={path}>
        <input type="hidden" name="location" value={location.id} />
        <p>
          <label>
            Customer{' '}
            <CustomerSelect name="customer" customers={customers.data} value={picked?.id} />
          </label>{' '}
          <button type="submit">Show their bookings</button>
        </p>
      </form>
      {picked ? (
        <>
          <h2>Bookings not invoiced yet</h2>
          {bookings && !bookings.ok ? <ErrorMessage message={bookings.message} /> : null}
          {bookings && bookings.ok && bookings.data.length === 0 ? (
            <p>Nothing to invoice for {picked.name}.</p>
          ) : null}
          {bookings && bookings.ok && bookings.data.length > 0 ? (
            <ActionForm action={createInvoiceFromBookingsAction} submitLabel="Make the invoice">
              <input type="hidden" name="location_id" value={location.id} />
              <input type="hidden" name="customer_id" value={picked.id} />
              <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
              <p>Bookings with no price cannot be invoiced. Set a price on the booking first.</p>
              <ul>
                {bookings.data.map((b) => (
                  <li key={b.booking_id}>
                    <label>
                      <input
                        type="checkbox"
                        name="booking_ids"
                        value={b.booking_id}
                        disabled={b.amount_cents === null}
                      />{' '}
                      {b.title ?? 'Booking'}
                      {b.space_id && spaceName.get(b.space_id)
                        ? `, ${spaceName.get(b.space_id)}`
                        : ''}
                      , {formatInZone(b.start_at, location.timezone)}:{' '}
                      {lineAmountText(b.amount_cents)}
                    </label>{' '}
                    <Link href={`/app/facility/bookings/${b.booking_id}`}>Open</Link>
                  </li>
                ))}
              </ul>
            </ActionForm>
          ) : null}
          <h2>Or start an invoice with no bookings</h2>
          <ActionForm action={createManualInvoiceAction} submitLabel="Start a manual invoice">
            <input type="hidden" name="location_id" value={location.id} />
            <input type="hidden" name="customer_id" value={picked.id} />
            <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
            <p>You add the lines on the next page.</p>
          </ActionForm>
        </>
      ) : null}
      <p>Times are in the time zone of this location ({location.timezone}).</p>
      <p>
        <Link href={buildHref(`${BILLING_PATH}/invoices`, { location: location.id })}>
          Back to invoices
        </Link>
      </p>
    </main>
  );
}
