// Billing services: customers, rate cards, invoices, payments, aging and season contracts. Reads go
// through the caller's session client, so RLS decides what is visible (billing view at the
// location). Every change is a database RPC: no table write exists for tenants, and the database
// works out every total. Free text (a customer's details, a note, a reason) is never logged here.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows } from '@/lib/paging';
import { localDate } from './logic';
import type {
  BillingSettingsSave,
  BookingCustomerInput,
  BookingPriceInput,
  ContractSave,
  CustomerSave,
  InvoiceFromBookings,
  InvoiceLineAdd,
  InvoiceLineUpdate,
  ManualInvoice,
  PaymentRecord,
  PaymentReverse,
  RateCardSave,
  SeriesCustomerInput,
  VoidInvoice,
} from './schemas';

export type SettingsRow = Pick<
  Tables<'billing_settings'>,
  | 'organization_id'
  | 'invoice_prefix'
  | 'payment_terms_days'
  | 'tax_rate_bp'
  | 'tax_label'
  | 'remit_to'
  | 'footer_note'
>;
export type CustomerRow = Pick<
  Tables<'customers'>,
  'id' | 'name' | 'contact_name' | 'email' | 'phone' | 'billing_address' | 'notes' | 'archived_at'
>;
export type RateCardRow = Pick<
  Tables<'rate_cards'>,
  | 'id'
  | 'location_id'
  | 'name'
  | 'space_id'
  | 'booking_kind'
  | 'hourly_cents'
  | 'prime_days'
  | 'prime_start'
  | 'prime_end'
  | 'prime_hourly_cents'
  | 'flat_cents'
  | 'active_from'
  | 'active_to'
  | 'archived_at'
>;
export type InvoiceRow = Pick<
  Tables<'invoices'>,
  | 'id'
  | 'location_id'
  | 'customer_id'
  | 'contract_id'
  | 'period_month'
  | 'number'
  | 'status'
  | 'issued_on'
  | 'due_on'
  | 'subtotal_cents'
  | 'tax_cents'
  | 'total_cents'
  | 'amount_paid_cents'
  | 'balance_cents'
  | 'notes'
  | 'out_of_sync'
  | 'voided_at'
  | 'void_reason'
  | 'created_at'
>;
export type InvoiceLineRow = Pick<
  Tables<'invoice_lines'>,
  | 'id'
  | 'invoice_id'
  | 'line_type'
  | 'booking_id'
  | 'description'
  | 'quantity_milli'
  | 'unit_cents'
  | 'amount_cents'
>;
export type PaymentRow = Pick<
  Tables<'payments'>,
  | 'id'
  | 'invoice_id'
  | 'amount_cents'
  | 'paid_on'
  | 'method'
  | 'reference'
  | 'reverses_payment_id'
  | 'reversal_reason'
  | 'created_at'
>;
export type ContractRow = Pick<
  Tables<'season_contracts'>,
  | 'id'
  | 'location_id'
  | 'customer_id'
  | 'name'
  | 'starts_on'
  | 'ends_on'
  | 'hourly_cents'
  | 'bill_day'
  | 'status'
  | 'last_invoiced_month'
>;
export type BookingChargeRow = Pick<
  Tables<'booking_charges'>,
  | 'id'
  | 'booking_id'
  | 'location_id'
  | 'customer_id'
  | 'contract_id'
  | 'rate_card_id'
  | 'amount_cents'
  | 'price_source'
  | 'priced_at'
>;
export type JobRunRow = Pick<
  Tables<'billing_job_runs'>,
  'id' | 'location_id' | 'status' | 'created_at'
>;

const SETTINGS_COLUMNS =
  'organization_id, invoice_prefix, payment_terms_days, tax_rate_bp, tax_label, remit_to, footer_note';
const CUSTOMER_COLUMNS =
  'id, name, contact_name, email, phone, billing_address, notes, archived_at';
const RATE_COLUMNS =
  'id, location_id, name, space_id, booking_kind, hourly_cents, prime_days, prime_start, prime_end, prime_hourly_cents, flat_cents, active_from, active_to, archived_at';
const INVOICE_COLUMNS =
  'id, location_id, customer_id, contract_id, period_month, number, status, issued_on, due_on, subtotal_cents, tax_cents, total_cents, amount_paid_cents, balance_cents, out_of_sync, notes, voided_at, void_reason, created_at';
const LINE_COLUMNS =
  'id, invoice_id, line_type, booking_id, description, quantity_milli, unit_cents, amount_cents';
const PAYMENT_COLUMNS =
  'id, invoice_id, amount_cents, paid_on, method, reference, reverses_payment_id, reversal_reason, created_at';
const CONTRACT_COLUMNS =
  'id, location_id, customer_id, name, starts_on, ends_on, hourly_cents, bill_day, status, last_invoiced_month';
const CHARGE_COLUMNS =
  'id, booking_id, location_id, customer_id, contract_id, rate_card_id, amount_cents, price_source, priced_at';

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}
function clean(value: string | null | undefined): string | null {
  const t = (value ?? '').trim();
  return t === '' ? null : t;
}

// ---- settings ----

export async function getSettings(orgId: string): Promise<Result<SettingsRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('billing_settings')
    .select(SETTINGS_COLUMNS)
    .eq('organization_id', orgId)
    .maybeSingle();
  return done(error, (data as SettingsRow | null) ?? null);
}

/** Billing admins (organization scope). */
export async function saveSettings(input: BillingSettingsSave): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('save_billing_settings', {
    p_organization_id: input.organization_id,
    p_invoice_prefix: input.invoice_prefix.trim(),
    p_payment_terms_days: input.payment_terms_days,
    p_tax_rate_bp: input.tax_rate_bp,
    p_tax_label: clean(input.tax_label) ?? undefined,
    p_remit_to: clean(input.remit_to) ?? undefined,
    p_footer_note: clean(input.footer_note) ?? undefined,
  });
  return done(error, null);
}

// ---- customers ----

export async function listCustomers(
  orgId: string,
  includeArchived = false,
): Promise<Result<CustomerRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<CustomerRow>((from, to) => {
    let q = supabase.from('customers').select(CUSTOMER_COLUMNS).eq('organization_id', orgId);
    if (!includeArchived) q = q.is('archived_at', null);
    return q.order('name').order('id').range(from, to);
  });
}

export async function getCustomer(orgId: string, id: string): Promise<Result<CustomerRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('customers')
    .select(CUSTOMER_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, (data as CustomerRow | null) ?? null);
}

export async function saveCustomer(input: CustomerSave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_customer', {
    p_organization_id: input.organization_id,
    p_name: input.name.trim(),
    p_contact_name: clean(input.contact_name) ?? undefined,
    p_email: clean(input.email) ?? undefined,
    p_phone: clean(input.phone) ?? undefined,
    p_billing_address: clean(input.billing_address) ?? undefined,
    p_notes: clean(input.notes) ?? undefined,
    p_customer_id: input.customer_id ?? undefined,
  });
  return done(error, data as string);
}

export async function archiveCustomer(id: string, archived: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_customer', {
    p_customer_id: id,
    p_archived: archived,
  });
  return done(error, null);
}

// ---- rate cards ----

export async function listRateCards(
  orgId: string,
  locationId: string,
  includeArchived = false,
): Promise<Result<RateCardRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<RateCardRow>((from, to) => {
    let q = supabase
      .from('rate_cards')
      .select(RATE_COLUMNS)
      .eq('organization_id', orgId)
      .eq('location_id', locationId);
    if (!includeArchived) q = q.is('archived_at', null);
    return q.order('name').order('id').range(from, to);
  });
}

export async function saveRateCard(input: RateCardSave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_rate_card', {
    p_location_id: input.location_id,
    p_name: input.name.trim(),
    p_hourly_cents: input.hourly_cents,
    p_space_id: input.space_id ?? undefined,
    p_booking_kind: input.booking_kind ?? undefined,
    p_flat_cents: input.flat_cents ?? 0,
    p_prime_days: input.prime_days && input.prime_days.length > 0 ? input.prime_days : undefined,
    p_prime_start: input.prime_start ?? undefined,
    p_prime_end: input.prime_end ?? undefined,
    p_prime_hourly_cents: input.prime_hourly_cents ?? undefined,
    p_active_from: input.active_from ?? undefined,
    p_active_to: input.active_to ?? undefined,
    p_rate_card_id: input.rate_card_id ?? undefined,
  });
  return done(error, data as string);
}

export async function archiveRateCard(id: string, archived: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_rate_card', {
    p_rate_card_id: id,
    p_archived: archived,
  });
  return done(error, null);
}

export type Quote = {
  amount_cents: number | null;
  rate_card_id: string | null;
  rate_card_name: string | null;
  price_source: string | null;
  minutes: number;
  prime_minutes: number;
  reason: string | null;
};

/** What a booking would cost now, and the card used. Read only. */
export async function quoteBooking(bookingId: string): Promise<Result<Quote | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('quote_booking', { p_booking_id: bookingId });
  if (error) return failure(error);
  const row = (Array.isArray(data) ? data[0] : data) as Quote | null | undefined;
  return ok(row ?? null);
}

// ---- booking customers and prices ----

export async function setBookingCustomer(input: BookingCustomerInput): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_booking_customer', {
    p_booking_id: input.booking_id,
    p_customer_id: input.customer_id as string,
  });
  return done(error, null);
}

export async function setSeriesCustomer(input: SeriesCustomerInput): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_series_customer', {
    p_series_id: input.series_id,
    p_customer_id: input.customer_id as string,
  });
  return done(error, null);
}

export async function setBookingPrice(input: BookingPriceInput): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_booking_price', {
    p_booking_id: input.booking_id,
    p_amount_cents: input.amount_cents,
  });
  return done(error, null);
}

/** The charge on one booking (billing view), or null. */
export async function getBookingCharge(
  orgId: string,
  bookingId: string,
): Promise<Result<BookingChargeRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('booking_charges')
    .select(CHARGE_COLUMNS)
    .eq('organization_id', orgId)
    .eq('booking_id', bookingId)
    .maybeSingle();
  return done(error, (data as BookingChargeRow | null) ?? null);
}

/** The live invoice a booking is on, if any (invoice number or "Draft"). */
export async function getBookingInvoice(
  orgId: string,
  bookingId: string,
): Promise<Result<{ id: string; number: string | null; status: string } | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('invoice_lines')
    .select('invoice_id, invoices!inner(id, number, status)')
    .eq('organization_id', orgId)
    .eq('booking_id', bookingId)
    .neq('invoices.status', 'void')
    .limit(1);
  if (error) return failure(error);
  const row = (data ?? [])[0] as unknown as
    { invoices: { id: string; number: string | null; status: string } } | undefined;
  return ok(row ? row.invoices : null);
}

export type UninvoicedBooking = {
  booking_id: string;
  customer_id: string;
  contract_id: string | null;
  series_id: string | null;
  space_id: string | null;
  title: string | null;
  start_at: string;
  end_at: string;
  amount_cents: number | null;
  price_source: string | null;
};

/** Confirmed bookings of the customer not yet on a live invoice (unpriced ones are listed with no price). */
export async function uninvoicedBookings(
  locationId: string,
  customerId: string,
): Promise<Result<UninvoicedBooking[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('uninvoiced_bookings', {
    p_location_id: locationId,
    p_customer_id: customerId,
  });
  return done(error, (data ?? []) as unknown as UninvoicedBooking[]);
}

// ---- invoices ----

export type InvoiceFilter = {
  locationId?: string;
  customerId?: string;
  status?: string;
  contractId?: string;
};

export async function listInvoices(
  orgId: string,
  filter: InvoiceFilter = {},
): Promise<Result<InvoiceRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<InvoiceRow>((from, to) => {
    let q = supabase.from('invoices').select(INVOICE_COLUMNS).eq('organization_id', orgId);
    if (filter.locationId) q = q.eq('location_id', filter.locationId);
    if (filter.customerId) q = q.eq('customer_id', filter.customerId);
    if (filter.contractId) q = q.eq('contract_id', filter.contractId);
    if (filter.status) q = q.eq('status', filter.status);
    return q.order('created_at', { ascending: false }).order('id').range(from, to);
  });
}

export async function getInvoice(orgId: string, id: string): Promise<Result<InvoiceRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('invoices')
    .select(INVOICE_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, (data as InvoiceRow | null) ?? null);
}

export async function listInvoiceLines(
  orgId: string,
  invoiceId: string,
): Promise<Result<InvoiceLineRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<InvoiceLineRow>((from, to) =>
    supabase
      .from('invoice_lines')
      .select(LINE_COLUMNS)
      .eq('organization_id', orgId)
      .eq('invoice_id', invoiceId)
      .order('created_at')
      .order('id')
      .range(from, to),
  );
}

export async function listPayments(
  orgId: string,
  invoiceId: string,
): Promise<Result<PaymentRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<PaymentRow>((from, to) =>
    supabase
      .from('payments')
      .select(PAYMENT_COLUMNS)
      .eq('organization_id', orgId)
      .eq('invoice_id', invoiceId)
      .order('created_at')
      .order('id')
      .range(from, to),
  );
}

/** Payments paid on or after a date, for "collected this month" (billing view). */
export async function listPaymentsSince(
  orgId: string,
  since: string,
  locationId?: string,
): Promise<Result<Pick<PaymentRow, 'id' | 'amount_cents' | 'paid_on'>[]>> {
  const supabase = await createClient();
  return fetchAllRows((from, to) => {
    let q = supabase
      .from('payments')
      .select('id, amount_cents, paid_on')
      .eq('organization_id', orgId)
      .gte('paid_on', since);
    if (locationId) q = q.eq('location_id', locationId);
    return q.order('paid_on').order('id').range(from, to);
  });
}

/** The invoice with its lines, totals and payments in one call (the database's own answer). */
export async function invoiceDetail(invoiceId: string): Promise<Result<unknown>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('invoice_detail', { p_invoice_id: invoiceId });
  return done(error, data);
}

export async function createInvoiceFromBookings(
  input: InvoiceFromBookings,
): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('create_invoice_from_bookings', {
    p_location_id: input.location_id,
    p_customer_id: input.customer_id,
    p_booking_ids: input.booking_ids,
    p_client_submission_id: input.client_submission_id,
  });
  return done(error, data as string);
}

export async function createManualInvoice(input: ManualInvoice): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('create_manual_invoice', {
    p_location_id: input.location_id,
    p_customer_id: input.customer_id,
    p_client_submission_id: input.client_submission_id,
    p_notes: clean(input.notes) ?? undefined,
  });
  return done(error, data as string);
}

export async function addInvoiceLine(input: InvoiceLineAdd): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('add_invoice_line', {
    p_invoice_id: input.invoice_id,
    p_description: input.description.trim(),
    p_quantity_milli: input.quantity_milli,
    p_unit_cents: input.unit_cents,
  });
  return done(error, data as string);
}

export async function updateInvoiceLine(input: InvoiceLineUpdate): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('update_invoice_line', {
    p_line_id: input.line_id,
    p_description: input.description.trim(),
    p_quantity_milli: input.quantity_milli,
    p_unit_cents: input.unit_cents,
  });
  return done(error, null);
}

export async function removeInvoiceLine(lineId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('remove_invoice_line', { p_line_id: lineId });
  return done(error, null);
}

export async function updateInvoiceNotes(
  invoiceId: string,
  notes: string | null | undefined,
): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('update_invoice_notes', {
    p_invoice_id: invoiceId,
    p_notes: clean(notes) ?? null,
  });
  return done(error, null);
}

/** Gives the invoice its number, due date and tax. Returns the number. */
export async function issueInvoice(invoiceId: string): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('issue_invoice', { p_invoice_id: invoiceId });
  return done(error, data as string);
}

export async function voidInvoice(input: VoidInvoice): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('void_invoice', {
    p_invoice_id: input.invoice_id,
    p_reason: input.reason.trim(),
  });
  return done(error, null);
}

export async function deleteDraftInvoice(invoiceId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('delete_draft_invoice', { p_invoice_id: invoiceId });
  return done(error, null);
}

// ---- payments ----

/** An exact retry (same key) returns the first payment's id; a different one is refused. */
export async function recordPayment(input: PaymentRecord): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('record_payment', {
    p_invoice_id: input.invoice_id,
    p_amount_cents: input.amount_cents,
    p_paid_on: input.paid_on,
    p_method: input.method,
    p_reference: clean(input.reference) ?? null,
    p_client_payment_key: input.client_payment_key,
  });
  return done(error, data as string);
}

export async function reversePayment(input: PaymentReverse): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('reverse_payment', {
    p_payment_id: input.payment_id,
    p_reason: input.reason.trim(),
  });
  return done(error, null);
}

// ---- aging ----

export type AgingRow = {
  customer_id: string;
  customer_name: string;
  current_cents: number;
  days_1_30_cents: number;
  days_31_60_cents: number;
  days_61_90_cents: number;
  over_90_cents: number;
  total_cents: number;
  invoice_count: number;
};

/** What each customer owes by how late it is, from the due date in the location's local time. */
export async function billingAging(
  locationId: string | null,
  asOf: string,
): Promise<Result<AgingRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('billing_aging', {
    p_location_id: locationId ?? undefined,
    p_as_of: asOf,
  });
  return done(error, (data ?? []) as unknown as AgingRow[]);
}

// ---- contracts ----

export async function listContracts(
  orgId: string,
  filter: { locationId?: string; customerId?: string; status?: string } = {},
): Promise<Result<ContractRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<ContractRow>((from, to) => {
    let q = supabase.from('season_contracts').select(CONTRACT_COLUMNS).eq('organization_id', orgId);
    if (filter.locationId) q = q.eq('location_id', filter.locationId);
    if (filter.customerId) q = q.eq('customer_id', filter.customerId);
    if (filter.status) q = q.eq('status', filter.status);
    return q.order('starts_on', { ascending: false }).order('id').range(from, to);
  });
}

export async function getContract(orgId: string, id: string): Promise<Result<ContractRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('season_contracts')
    .select(CONTRACT_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, (data as ContractRow | null) ?? null);
}

export async function saveContract(input: ContractSave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_season_contract', {
    p_location_id: input.location_id,
    p_customer_id: input.customer_id,
    p_name: input.name.trim(),
    p_starts_on: input.starts_on,
    p_ends_on: input.ends_on,
    p_hourly_cents: input.hourly_cents,
    p_bill_day: input.bill_day,
    p_contract_id: input.contract_id ?? undefined,
  });
  return done(error, data as string);
}

export async function activateContract(contractId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('activate_season_contract', { p_contract_id: contractId });
  return done(error, null);
}

export async function cancelContract(contractId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('cancel_season_contract', { p_contract_id: contractId });
  return done(error, null);
}

/** The most bookings and series one attach call takes (the database's own limit). */
export const MAX_ATTACH = 400;

/**
 * Attach the customer's bookings and weekly bookings in the season to the contract. The database
 * takes explicit lists, so this reads the customer's bookings that are not on an invoice
 * (uninvoiced_bookings) and their weekly bookings, keeps what falls in the season (by the
 * location's local date), and attaches them. Returns how many were attached and how many were
 * left for another press (over the 400-item limit here, or the database's 1,000 bookings a call).
 */
export async function attachContractBookings(
  contract: Pick<ContractRow, 'id' | 'location_id' | 'customer_id' | 'starts_on' | 'ends_on'>,
  timeZone: string,
): Promise<Result<{ attached: number; left: number }>> {
  const supabase = await createClient();
  const [bookings, series] = await Promise.all([
    uninvoicedBookings(contract.location_id, contract.customer_id),
    supabase
      .from('booking_series_customers')
      .select('series_id, contract_id')
      .eq('location_id', contract.location_id)
      .eq('customer_id', contract.customer_id),
  ]);
  if (!bookings.ok) return bookings;
  if (series.error) return failure(series.error);
  const seriesRows = (series.data ?? []) as { series_id: string; contract_id: string | null }[];
  const seriesIds = seriesRows.filter((r) => r.contract_id !== contract.id).map((r) => r.series_id);
  const inSeason = (startAt: string) => {
    const day = localDate(Date.parse(startAt), timeZone);
    return day >= contract.starts_on && day <= contract.ends_on;
  };
  const known = new Set(seriesRows.map((r) => r.series_id));
  const bookingIds = bookings.data
    .filter(
      (b) =>
        b.contract_id !== contract.id &&
        inSeason(b.start_at) &&
        // A booking of a weekly booking that has the customer is carried by the series.
        !(b.series_id && known.has(b.series_id)),
    )
    .map((b) => b.booking_id);
  const all = seriesIds.length + bookingIds.length;
  if (all === 0) return ok({ attached: 0, left: 0 });
  const takeSeries = seriesIds.slice(0, MAX_ATTACH);
  const takeBookings = bookingIds.slice(0, MAX_ATTACH - takeSeries.length);
  const { data, error } = await supabase.rpc('attach_contract_bookings', {
    p_contract_id: contract.id,
    p_booking_ids: takeBookings,
    p_series_ids: takeSeries,
  });
  if (error) return failure(error);
  // The database prices at most 1,000 bookings a call and says how many of the series' bookings
  // are left (20261223000100 L4); a further press carries on.
  const row = (Array.isArray(data) ? data[0] : data) as
    { attached: number | null; remaining: number | null } | null | undefined;
  return ok({
    attached: row?.attached ?? 0,
    left: all - takeSeries.length - takeBookings.length + (row?.remaining ?? 0),
  });
}

export async function generateContractInvoiceNow(
  contractId: string,
): Promise<Result<string | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('generate_contract_invoice_now', {
    p_contract_id: contractId,
  });
  return done(error, (data as string | null) ?? null);
}

/** The last contract run per location (billing view). */
export async function lastJobRuns(orgId: string, limit = 10): Promise<Result<JobRunRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('billing_job_runs')
    .select('id, location_id, status, created_at')
    .eq('organization_id', orgId)
    .order('created_at', { ascending: false })
    .limit(limit);
  return done(error, (data ?? []) as JobRunRow[]);
}
