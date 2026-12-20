'use server';

// Billing actions (customers, rate cards, invoices, payments, contracts, a booking's customer).
// Each action reads the record with the caller's own session (RLS shows it only to a billing
// viewer of its location) and checks the level at that location; the database checks again and
// works out every total. A customer's details, a note and a reason are never logged or echoed.
import { revalidatePath } from 'next/cache';
import { redirect } from 'next/navigation';
import { requireModulePermission, requireOrgMember } from '@/lib/auth';
import {
  BAD_ID,
  activeOrgId,
  bad,
  confirmed,
  fromResult,
  guid,
  NOT_CONFIRMED,
  optionalGuid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';
import { permissionAnywhere } from '@/experiences/admin/access';
import { getLocationMap } from '@/experiences/employee/access';
import {
  BAD_MONEY,
  BAD_QUANTITY,
  basisPointsOrNaN,
  blankToNull,
  centsOrNull,
  quantityOrNull,
  weekdays,
  wholeNumber,
} from '@/experiences/billing/form';
import {
  activateContract,
  addInvoiceLine,
  archiveCustomer,
  archiveRateCard,
  attachContractBookings,
  billingSettingsSchema,
  bookingCustomerSchema,
  bookingPriceSchema,
  cancelContract,
  contractSaveSchema,
  createInvoiceFromBookings,
  createManualInvoice,
  customerSaveSchema,
  deleteDraftInvoice,
  generateContractInvoiceNow,
  getBookingCharge,
  getContract,
  getInvoice,
  invoiceFromBookingsSchema,
  invoiceLineAddSchema,
  invoiceLineUpdateSchema,
  invoiceNotesSchema,
  issueInvoice,
  listInvoiceLines,
  manualInvoiceSchema,
  paymentRecordSchema,
  paymentReverseSchema,
  rateCardSaveSchema,
  recordPayment,
  removeInvoiceLine,
  reversePayment,
  saveContract,
  saveCustomer,
  saveRateCard,
  saveSettings,
  seriesCustomerSchema,
  setBookingCustomer,
  setBookingPrice,
  setSeriesCustomer,
  updateInvoiceLine,
  updateInvoiceNotes,
  voidInvoice,
  voidInvoiceSchema,
} from '@/domains/billing';
import { getBooking, getSeries } from '@/domains/scheduling';
import { notFound } from 'next/navigation';

const PATH = '/app/admin/billing';

function refresh() {
  revalidatePath(PATH, 'layout');
  revalidatePath('/app/admin');
}

/** Customers belong to the organization: billing edit (or admin) at the organization or any location. */
async function requireCustomerEditor(orgId: string, level: 'edit' | 'admin' = 'edit') {
  await requireOrgMember(orgId);
  if (!(await permissionAnywhere(orgId, 'billing', level))) notFound();
}

// ---- settings and customers ----

export async function saveSettingsAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireModulePermission(orgId, null, 'billing', 'admin');
  const parsed = billingSettingsSchema.safeParse({
    organization_id: orgId,
    invoice_prefix: str(formData, 'invoice_prefix').trim().toUpperCase(),
    payment_terms_days: wholeNumber(str(formData, 'payment_terms_days')),
    tax_rate_bp: basisPointsOrNaN(str(formData, 'tax_rate') || '0'),
    tax_label: blankToNull(str(formData, 'tax_label')),
    remit_to: blankToNull(str(formData, 'remit_to')),
    footer_note: blankToNull(str(formData, 'footer_note')),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveSettings(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Saved.');
}

export async function saveCustomerAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireCustomerEditor(orgId);
  const customerId = optionalGuid(formData, 'customer_id');
  if (customerId === undefined) return bad(formData, BAD_ID);
  const parsed = customerSaveSchema.safeParse({
    organization_id: orgId,
    customer_id: customerId,
    name: str(formData, 'name'),
    contact_name: blankToNull(str(formData, 'contact_name')),
    email: blankToNull(str(formData, 'email')),
    phone: blankToNull(str(formData, 'phone')),
    billing_address: blankToNull(str(formData, 'billing_address')),
    notes: blankToNull(str(formData, 'notes')),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveCustomer(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, customerId ? 'Saved.' : 'Customer added.');
}

export async function archiveCustomerAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireCustomerEditor(orgId);
  const id = guid(formData, 'customer_id');
  if (!id) return bad(formData, BAD_ID);
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const result = await archiveCustomer(id, str(formData, 'archived') !== 'no');
  if (result.ok) refresh();
  return fromResult(formData, result, 'Done.');
}

// ---- rate cards ----

export async function saveRateCardAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'billing', 'admin');
  const cardId = optionalGuid(formData, 'rate_card_id');
  const space = optionalGuid(formData, 'space_id');
  if (cardId === undefined || space === undefined) return bad(formData, BAD_ID);
  const hourly = centsOrNull(str(formData, 'hourly'));
  if (hourly === null) return bad(formData, BAD_MONEY);
  const flatText = str(formData, 'flat').trim();
  const flat = flatText === '' ? 0 : centsOrNull(flatText);
  if (flat === null) return bad(formData, BAD_MONEY);
  const primeText = str(formData, 'prime_hourly').trim();
  const prime = primeText === '' ? null : centsOrNull(primeText);
  if (primeText !== '' && prime === null) return bad(formData, BAD_MONEY);
  const days = weekdays(formData.getAll('prime_days'));
  const parsed = rateCardSaveSchema.safeParse({
    location_id: locationId,
    rate_card_id: cardId,
    name: str(formData, 'name'),
    space_id: space,
    booking_kind: blankToNull(str(formData, 'booking_kind')),
    hourly_cents: hourly,
    flat_cents: flat,
    prime_days: days.length > 0 ? days : null,
    prime_start: blankToNull(str(formData, 'prime_start')),
    prime_end: blankToNull(str(formData, 'prime_end')),
    prime_hourly_cents: prime,
    active_from: blankToNull(str(formData, 'active_from')),
    active_to: blankToNull(str(formData, 'active_to')),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveRateCard(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, cardId ? 'Saved.' : 'Rate card added.');
}

export async function archiveRateCardAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const id = guid(formData, 'rate_card_id');
  if (!locationId || !id) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'billing', 'admin');
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const result = await archiveRateCard(id, str(formData, 'archived') !== 'no');
  if (result.ok) refresh();
  return fromResult(formData, result, 'Done.');
}

// ---- invoices ----

/** The invoice the form names, read with the caller's session, and the level checked at its location. */
async function invoiceScope(
  orgId: string,
  formData: FormData,
  level: 'edit' | 'admin',
  field = 'invoice_id',
) {
  const id = guid(formData, field);
  if (!id) return null;
  const found = await getInvoice(orgId, id);
  if (!found.ok || !found.data) return null;
  await requireModulePermission(orgId, found.data.location_id, 'billing', level);
  return found.data;
}

export async function createInvoiceFromBookingsAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const customerId = guid(formData, 'customer_id');
  if (!locationId || !customerId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'billing', 'edit');
  const parsed = invoiceFromBookingsSchema.safeParse({
    location_id: locationId,
    customer_id: customerId,
    booking_ids: formData.getAll('booking_ids').filter((v) => typeof v === 'string'),
    client_submission_id: str(formData, 'client_submission_id'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await createInvoiceFromBookings(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`${PATH}/invoices/${result.data}`);
}

export async function createManualInvoiceAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const customerId = guid(formData, 'customer_id');
  if (!locationId || !customerId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'billing', 'edit');
  const parsed = manualInvoiceSchema.safeParse({
    location_id: locationId,
    customer_id: customerId,
    notes: blankToNull(str(formData, 'notes')),
    client_submission_id: str(formData, 'client_submission_id'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await createManualInvoice(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`${PATH}/invoices/${result.data}`);
}

function lineFields(formData: FormData) {
  const qty = quantityOrNull(str(formData, 'quantity') || '1');
  const unit = centsOrNull(str(formData, 'unit_price'));
  return { qty, unit };
}

export async function addInvoiceLineAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const invoice = await invoiceScope(orgId, formData, 'edit');
  if (!invoice) return bad(formData, BAD_ID);
  const { qty, unit } = lineFields(formData);
  if (qty === null) return bad(formData, BAD_QUANTITY);
  if (unit === null) return bad(formData, BAD_MONEY);
  const parsed = invoiceLineAddSchema.safeParse({
    invoice_id: invoice.id,
    description: str(formData, 'description'),
    quantity_milli: qty,
    unit_cents: unit,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await addInvoiceLine(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Line added.');
}

export async function updateInvoiceLineAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const invoice = await invoiceScope(orgId, formData, 'edit');
  const lineId = guid(formData, 'line_id');
  if (!invoice || !lineId) return bad(formData, BAD_ID);
  const lines = await listInvoiceLines(orgId, invoice.id);
  if (!lines.ok || !lines.data.some((l) => l.id === lineId)) return bad(formData, BAD_ID);
  const { qty, unit } = lineFields(formData);
  if (qty === null) return bad(formData, BAD_QUANTITY);
  if (unit === null) return bad(formData, BAD_MONEY);
  const parsed = invoiceLineUpdateSchema.safeParse({
    line_id: lineId,
    description: str(formData, 'description'),
    quantity_milli: qty,
    unit_cents: unit,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await updateInvoiceLine(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Saved.');
}

export async function removeInvoiceLineAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const invoice = await invoiceScope(orgId, formData, 'edit');
  const lineId = guid(formData, 'line_id');
  if (!invoice || !lineId) return bad(formData, BAD_ID);
  const lines = await listInvoiceLines(orgId, invoice.id);
  if (!lines.ok || !lines.data.some((l) => l.id === lineId)) return bad(formData, BAD_ID);
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const result = await removeInvoiceLine(lineId);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Line removed.');
}

export async function updateInvoiceNotesAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const invoice = await invoiceScope(orgId, formData, 'edit');
  if (!invoice) return bad(formData, BAD_ID);
  const parsed = invoiceNotesSchema.safeParse({
    invoice_id: invoice.id,
    notes: blankToNull(str(formData, 'notes')),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await updateInvoiceNotes(parsed.data.invoice_id, parsed.data.notes);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Saved.');
}

export async function issueInvoiceAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const invoice = await invoiceScope(orgId, formData, 'edit');
  if (!invoice) return bad(formData, BAD_ID);
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const result = await issueInvoice(invoice.id);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Issued. The lines are now locked.');
}

export async function voidInvoiceAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const invoice = await invoiceScope(orgId, formData, 'admin');
  if (!invoice) return bad(formData, BAD_ID);
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const parsed = voidInvoiceSchema.safeParse({
    invoice_id: invoice.id,
    reason: str(formData, 'reason'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await voidInvoice(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Voided. Its bookings can be invoiced again.');
}

export async function deleteDraftInvoiceAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const invoice = await invoiceScope(orgId, formData, 'edit');
  if (!invoice) return bad(formData, BAD_ID);
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const result = await deleteDraftInvoice(invoice.id);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`${PATH}/invoices`);
}

// ---- payments ----

export async function recordPaymentAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const invoice = await invoiceScope(orgId, formData, 'edit');
  if (!invoice) return bad(formData, BAD_ID);
  const amount = centsOrNull(str(formData, 'amount'));
  if (amount === null) return bad(formData, BAD_MONEY);
  const parsed = paymentRecordSchema.safeParse({
    invoice_id: invoice.id,
    amount_cents: amount,
    paid_on: str(formData, 'paid_on'),
    method: str(formData, 'method'),
    reference: blankToNull(str(formData, 'reference')),
    client_payment_key: str(formData, 'client_payment_key'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await recordPayment(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Payment recorded.');
}

export async function reversePaymentAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const invoice = await invoiceScope(orgId, formData, 'edit');
  const paymentId = guid(formData, 'payment_id');
  if (!invoice || !paymentId) return bad(formData, BAD_ID);
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const parsed = paymentReverseSchema.safeParse({
    payment_id: paymentId,
    reason: str(formData, 'reason'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await reversePayment(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Payment reversed.');
}

// ---- contracts ----

async function contractScope(orgId: string, formData: FormData, level: 'edit' | 'admin') {
  const id = guid(formData, 'contract_id');
  if (!id) return null;
  const found = await getContract(orgId, id);
  if (!found.ok || !found.data) return null;
  await requireModulePermission(orgId, found.data.location_id, 'billing', level);
  return found.data;
}

export async function saveContractAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const customerId = guid(formData, 'customer_id');
  const contractId = optionalGuid(formData, 'contract_id');
  if (!locationId || !customerId || contractId === undefined) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'billing', 'edit');
  const hourly = centsOrNull(str(formData, 'hourly'));
  if (hourly === null) return bad(formData, BAD_MONEY);
  const parsed = contractSaveSchema.safeParse({
    location_id: locationId,
    contract_id: contractId,
    customer_id: customerId,
    name: str(formData, 'name'),
    starts_on: str(formData, 'starts_on'),
    ends_on: str(formData, 'ends_on'),
    hourly_cents: hourly,
    bill_day: wholeNumber(str(formData, 'bill_day')),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveContract(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  if (!contractId) redirect(`${PATH}/contracts/${result.data}`);
  return { ok: true, message: 'Saved.' };
}

export async function activateContractAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const contract = await contractScope(orgId, formData, 'edit');
  if (!contract) return bad(formData, BAD_ID);
  const result = await activateContract(contract.id);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Contract started.');
}

export async function cancelContractAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const contract = await contractScope(orgId, formData, 'admin');
  if (!contract) return bad(formData, BAD_ID);
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const result = await cancelContract(contract.id);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Contract cancelled.');
}

export async function attachContractBookingsAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const contract = await contractScope(orgId, formData, 'edit');
  if (!contract) return bad(formData, BAD_ID);
  const place = (await getLocationMap(orgId)).get(contract.location_id);
  const result = await attachContractBookings(contract, place?.timezone ?? 'UTC');
  if (!result.ok) return bad(formData, result.message);
  refresh();
  const { attached, left } = result.data;
  return {
    ok: true,
    message:
      `${attached} booking${attached === 1 ? '' : 's'} attached.` +
      (left > 0 ? ` ${left} more are left. Press the button again.` : ''),
  };
}

export async function generateContractInvoiceAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const contract = await contractScope(orgId, formData, 'edit');
  if (!contract) return bad(formData, BAD_ID);
  const result = await generateContractInvoiceNow(contract.id);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  if (result.data) redirect(`${PATH}/invoices/${result.data}`);
  return { ok: true, message: 'Nothing to invoice yet.' };
}

// ---- a booking's customer and price (the "Customer" box on the booking page) ----

async function bookingScope(orgId: string, formData: FormData) {
  const id = guid(formData, 'booking_id');
  if (!id) return null;
  const found = await getBooking(orgId, id);
  if (!found.ok || !found.data) return null;
  await requireModulePermission(orgId, found.data.location_id, 'billing', 'edit');
  return found.data;
}

function refreshBooking(bookingId: string) {
  revalidatePath(`/app/facility/bookings/${bookingId}`);
  refresh();
}

export async function setBookingCustomerAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const booking = await bookingScope(orgId, formData);
  const customer = optionalGuid(formData, 'customer_id');
  if (!booking || customer === undefined) return bad(formData, BAD_ID);
  const parsed = bookingCustomerSchema.safeParse({ booking_id: booking.id, customer_id: customer });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await setBookingCustomer(parsed.data);
  if (result.ok) refreshBooking(booking.id);
  return fromResult(formData, result, 'Saved.');
}

export async function setSeriesCustomerAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const booking = await bookingScope(orgId, formData);
  const customer = optionalGuid(formData, 'customer_id');
  if (!booking || !booking.series_id || customer === undefined) return bad(formData, BAD_ID);
  const series = await getSeries(orgId, booking.series_id);
  if (!series.ok || !series.data) return bad(formData, BAD_ID);
  const parsed = seriesCustomerSchema.safeParse({
    series_id: series.data.id,
    customer_id: customer,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await setSeriesCustomer(parsed.data);
  if (result.ok) refreshBooking(booking.id);
  return fromResult(formData, result, 'Saved for every booking in the weekly booking.');
}

export async function setBookingPriceAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const booking = await bookingScope(orgId, formData);
  if (!booking) return bad(formData, BAD_ID);
  const amount = centsOrNull(str(formData, 'amount'));
  if (amount === null) return bad(formData, BAD_MONEY);
  const parsed = bookingPriceSchema.safeParse({ booking_id: booking.id, amount_cents: amount });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  // The field shows the price as it is, so saving it unchanged must not turn an automatic price
  // into one set by hand (20261223000100 L8): the database is called only for a new value.
  const charge = await getBookingCharge(orgId, booking.id);
  if (!charge.ok) return bad(formData, charge.message);
  if (charge.data && charge.data.amount_cents === parsed.data.amount_cents) {
    return { ok: true, message: 'The price did not change.' };
  }
  const result = await setBookingPrice(parsed.data);
  if (result.ok) refreshBooking(booking.id);
  return fromResult(formData, result, 'Price saved.');
}

/** "Use the automatic price": the price set by hand goes, the contract or rate cards price it. */
export async function automaticBookingPriceAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const booking = await bookingScope(orgId, formData);
  if (!booking) return bad(formData, BAD_ID);
  const parsed = bookingPriceSchema.safeParse({ booking_id: booking.id, amount_cents: null });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await setBookingPrice(parsed.data);
  if (result.ok) refreshBooking(booking.id);
  return fromResult(formData, result, 'The automatic price is used again.');
}
