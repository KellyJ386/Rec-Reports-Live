import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ActionForm } from '@/experiences/admin/action-form';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { hasPermission, requireAdminArea } from '@/experiences/admin/access';
import {
  addInvoiceLineAction,
  deleteDraftInvoiceAction,
  issueInvoiceAction,
  recordPaymentAction,
  removeInvoiceLineAction,
  reversePaymentAction,
  updateInvoiceLineAction,
  updateInvoiceNotesAction,
  voidInvoiceAction,
} from '@/experiences/admin/actions/billing';
import { guidParam } from '@/experiences/admin/page-params';
import { ErrorMessage } from '@/experiences/admin/ui';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { currentTimeMs } from '@/experiences/employee/clock';
import { getLocationMap } from '@/experiences/employee/access';
import { BILLING_PATH, BillingNav, MethodSelect, MoneyField } from '@/experiences/billing/ui';
import {
  formatCents,
  formatDateOnly,
  formatMonth,
  formatQuantity,
  getCustomer,
  getInvoice,
  getSettings,
  invoiceLabel,
  invoiceStatusLabel,
  isOverdue,
  lineAmountText,
  listInvoiceLines,
  listPayments,
  localDate,
  paymentMethodLabel,
} from '@/domains/billing';
import { formatInZone } from '@/lib/time';

export const metadata = { title: 'Invoice | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function InvoicePage({ params }: { params: Promise<{ id: string }> }) {
  const id = guidParam((await params).id);
  const { orgId, access } = await requireAdminArea('canBilling');
  const found = await getInvoice(orgId, id);
  if (!found.ok) return <ErrorMessage message={found.message} />;
  if (!found.data) notFound();
  const inv = found.data;
  const [lines, payments, customer, settings, locations, canEdit, canAdmin] = await Promise.all([
    listInvoiceLines(orgId, id),
    listPayments(orgId, id),
    getCustomer(orgId, inv.customer_id),
    getSettings(orgId),
    getLocationMap(orgId),
    hasPermission(orgId, inv.location_id, 'billing', 'edit'),
    hasPermission(orgId, inv.location_id, 'billing', 'admin'),
  ]);
  const place = locations.get(inv.location_id);
  const zone = place?.timezone ?? 'UTC';
  const today = localDate(currentTimeMs(), zone);
  const draft = inv.status === 'draft';
  const live = inv.status === 'issued' || inv.status === 'partially_paid';
  const taxLabel = settings.ok && settings.data?.tax_label ? settings.data.tax_label : 'Tax';
  const paymentRows = payments.ok ? payments.data : [];
  const reversedIds = new Set(
    paymentRows.map((p) => p.reverses_payment_id).filter((v): v is string => !!v),
  );
  return (
    <main>
      <h1>Invoice {invoiceLabel(inv)}</h1>
      <BillingNav locationId={inv.location_id} isAdmin={access.canBillingAdmin} />
      <p>
        <Link href={`${BILLING_PATH}/invoices?location=${inv.location_id}`}>Back to invoices</Link>
        {' | '}
        <a href={`${BILLING_PATH}/invoices/${inv.id}/pdf`}>Download PDF</a>
      </p>
      <p>
        <strong>{invoiceStatusLabel(inv.status)}</strong>
        {isOverdue(inv, today) ? ' (late)' : ''}
        <br />
        Customer:{' '}
        {customer.ok && customer.data ? (
          <Link href={`${BILLING_PATH}/customers/${customer.data.id}`}>{customer.data.name}</Link>
        ) : (
          'A customer'
        )}
        <br />
        Location: {place?.name ?? 'A location'}
        {inv.period_month ? (
          <>
            <br />
            Season contract month: {formatMonth(inv.period_month)}
          </>
        ) : null}
        {inv.issued_on ? (
          <>
            <br />
            Issued {formatDateOnly(inv.issued_on)}
            {inv.due_on ? `, due ${formatDateOnly(inv.due_on)}` : ''}
          </>
        ) : null}
        {inv.voided_at ? (
          <>
            <br />
            Voided {formatInZone(inv.voided_at, zone)}: {inv.void_reason}
          </>
        ) : null}
      </p>

      {inv.out_of_sync ? (
        <p role="alert">
          A booking on this invoice moved or was cancelled after it was issued. The invoice keeps
          what it says. Check it, and void it and make a new one if it is wrong.
        </p>
      ) : null}
      <h2>Lines</h2>
      {!lines.ok ? <ErrorMessage message={lines.message} /> : null}
      {lines.ok && lines.data.length === 0 ? <p>No lines yet.</p> : null}
      <ul>
        {(lines.ok ? lines.data : []).map((l) => (
          <li key={l.id}>
            {l.description}: {formatQuantity(l.quantity_milli)} x {formatCents(l.unit_cents)} ={' '}
            <strong>{lineAmountText(l.amount_cents)}</strong>
            {draft && canEdit ? (
              <details>
                <summary>Change</summary>
                {l.line_type === 'manual' ? (
                  <ActionForm action={updateInvoiceLineAction} submitLabel="Save line">
                    <input type="hidden" name="invoice_id" value={inv.id} />
                    <input type="hidden" name="line_id" value={l.id} />
                    <p>
                      <label>
                        What for{' '}
                        <input
                          name="description"
                          required
                          maxLength={300}
                          defaultValue={l.description}
                        />
                      </label>
                    </p>
                    <p>
                      <label>
                        Quantity{' '}
                        <input
                          name="quantity"
                          size={6}
                          required
                          defaultValue={formatQuantity(l.quantity_milli)}
                        />
                      </label>
                    </p>
                    <MoneyField name="unit_price" label="Price each" cents={l.unit_cents} />
                  </ActionForm>
                ) : null}
                <ConfirmAction
                  action={removeInvoiceLineAction}
                  label="Remove this line"
                  question="Yes, remove this line"
                  fields={{ invoice_id: inv.id, line_id: l.id }}
                />
              </details>
            ) : null}
          </li>
        ))}
      </ul>
      <p>
        Subtotal {formatCents(inv.subtotal_cents)}
        <br />
        {taxLabel} {formatCents(inv.tax_cents)}
        <br />
        <strong>Total {formatCents(inv.total_cents)}</strong>
        <br />
        Paid {formatCents(inv.amount_paid_cents)}
        <br />
        <strong>Owing {formatCents(inv.balance_cents)}</strong>
      </p>
      {draft ? <p>Tax is worked out when you issue the invoice.</p> : null}

      {draft && canEdit ? (
        <>
          <h2>Add a line</h2>
          <ActionForm action={addInvoiceLineAction} submitLabel="Add line">
            <input type="hidden" name="invoice_id" value={inv.id} />
            <p>
              <label>
                What for <input name="description" required maxLength={300} size={40} />
              </label>
            </p>
            <p>
              <label>
                Quantity <input name="quantity" size={6} defaultValue="1" required />
              </label>
            </p>
            <MoneyField name="unit_price" label="Price each" />
          </ActionForm>
          <h2>Notes</h2>
          <ActionForm action={updateInvoiceNotesAction} submitLabel="Save notes">
            <input type="hidden" name="invoice_id" value={inv.id} />
            <p>
              <textarea name="notes" rows={3} maxLength={1000} defaultValue={inv.notes ?? ''} />
            </p>
          </ActionForm>
          <h2>Issue</h2>
          <p>Issuing gives it a number, sets the due date and locks the lines.</p>
          <ConfirmAction
            action={issueInvoiceAction}
            label="Issue this invoice"
            question="Yes, issue it"
            fields={{ invoice_id: inv.id }}
          />
          <ConfirmAction
            action={deleteDraftInvoiceAction}
            label="Delete this draft"
            question="Yes, delete this draft"
            fields={{ invoice_id: inv.id }}
          />
        </>
      ) : inv.notes ? (
        <p>Notes: {inv.notes}</p>
      ) : null}

      <h2>Payments</h2>
      {paymentRows.length === 0 ? <p>No payments yet.</p> : null}
      <ul>
        {paymentRows.map((p) => (
          <li key={p.id}>
            {formatDateOnly(p.paid_on)}: {formatCents(p.amount_cents)} (
            {paymentMethodLabel(p.method)}
            {p.reference ? `, ${p.reference}` : ''})
            {p.reverses_payment_id ? ` Reversal: ${p.reversal_reason ?? ''}` : ''}
            {reversedIds.has(p.id) ? ' (reversed)' : ''}
            {canEdit &&
            !p.reverses_payment_id &&
            !reversedIds.has(p.id) &&
            inv.status !== 'void' ? (
              <details>
                <summary>Reverse</summary>
                <ActionForm action={reversePaymentAction} submitLabel="Reverse payment">
                  <input type="hidden" name="invoice_id" value={inv.id} />
                  <input type="hidden" name="payment_id" value={p.id} />
                  <p>
                    <label>
                      Why <input name="reason" required maxLength={500} size={40} />
                    </label>
                  </p>
                  <p>
                    <label>
                      <input type="checkbox" name="confirm" value="yes" required /> Yes, reverse
                      this payment
                    </label>
                  </p>
                </ActionForm>
              </details>
            ) : null}
          </li>
        ))}
      </ul>
      {canEdit && live ? (
        <>
          <h2>Record a payment</h2>
          <p>This only writes down a payment you received. No money moves here.</p>
          <ActionForm action={recordPaymentAction} submitLabel="Record payment">
            <input type="hidden" name="invoice_id" value={inv.id} />
            <input type="hidden" name="client_payment_key" value={newSubmissionId()} />
            <MoneyField name="amount" label="Amount" cents={undefined} />
            <p>
              <label>
                Paid on{' '}
                <input type="date" name="paid_on" required defaultValue={today} max={today} />
              </label>
            </p>
            <p>
              <label>
                How <MethodSelect />
              </label>
            </p>
            <p>
              <label>
                Check or receipt number <input name="reference" maxLength={100} />
              </label>{' '}
              (never a card number)
            </p>
          </ActionForm>
        </>
      ) : null}

      {canAdmin && inv.status !== 'void' && inv.status !== 'draft' ? (
        <>
          <h2>Void</h2>
          <p>Voiding frees its bookings so they can go on a new invoice.</p>
          <ActionForm action={voidInvoiceAction} submitLabel="Void this invoice">
            <input type="hidden" name="invoice_id" value={inv.id} />
            <p>
              <label>
                Why <input name="reason" required maxLength={500} size={40} />
              </label>
            </p>
            <p>
              <label>
                <input type="checkbox" name="confirm" value="yes" required /> Yes, void this invoice
              </label>
            </p>
          </ActionForm>
        </>
      ) : null}
      <p>Times are in the time zone of this location ({zone}).</p>
    </main>
  );
}
