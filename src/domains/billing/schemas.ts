// Input validation for the billing domain. Mirrors the limits of the billing migration
// (docs/plans/billing.md): the database stays the authority; these schemas reject bad input before
// it reaches an RPC. Strict objects. Money is whole cents (integers): a form turns dollars into
// cents with parseDollarsToCents, never with floating point. Messages are plain sentences that
// never repeat what was typed (a customer, a note and a reason are free text).
import { z } from 'zod';
import { btrim, charLength } from '@/domains/forms';
import { BOOKING_KINDS } from '@/domains/scheduling';
import { MAX_CENTS, PAYMENT_METHODS } from './logic';

export const MAX_CUSTOMER_NAME = 200;
export const MAX_CONTACT = 200;
export const MAX_ADDRESS = 500;
export const MAX_CUSTOMER_NOTES = 1000;
export const MAX_RATE_NAME = 200;
export const MAX_HOURLY_CENTS = 10_000_000;
export const MAX_LINE_DESCRIPTION = 300;
export const MAX_INVOICE_NOTES = 1000;
export const MAX_REFERENCE = 100;
export const MAX_REASON = 500;
export const MAX_TAX_BP = 2500;
export const MAX_TERMS_DAYS = 120;
export const MAX_INVOICE_BOOKINGS = 400;
export const MAX_CONTRACT_DAYS = 366;
export const MAX_PREFIX = 10;

const ID = z.guid('Reload the page and try again');
const optionalId = z.guid('Reload the page and try again').nullable().optional();

const dateOnly = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}$/, 'That date is not valid')
  .refine((v) => {
    const ms = Date.parse(`${v}T00:00:00Z`);
    return !Number.isNaN(ms) && new Date(ms).toISOString().slice(0, 10) === v;
  }, 'That date is not valid');
const optionalDate = dateOnly.nullable().optional();

function text(min: number, max: number, message: string) {
  return z.string().refine((v) => {
    const n = charLength(btrim(v));
    return n >= min && n <= max;
  }, message);
}
function optionalText(max: number, message: string) {
  return z
    .string()
    .nullable()
    .optional()
    .refine((v) => v == null || charLength(btrim(v)) <= max, message);
}

function cents(max: number, message: string) {
  return z.number(message).int(message).min(0, message).max(Math.min(max, MAX_CENTS), message);
}

/** A card number (13 to 19 digits, spaces or dashes allowed) must never be stored. */
export function looksLikeCardNumber(value: string): boolean {
  return /(?:\d[ -]?){13,19}/.test(value) && value.replace(/\D/g, '').length >= 13;
}
const noCard = (v: string | null | undefined) => v == null || !looksLikeCardNumber(v);

// ---- settings ----

export const billingSettingsSchema = z.strictObject({
  organization_id: ID,
  invoice_prefix: z
    .string()
    .regex(/^[A-Z0-9]{1,10}$/, 'The invoice prefix is 1 to 10 capital letters or numbers'),
  payment_terms_days: z
    .number('Payment terms are not valid')
    .int('Payment terms are not valid')
    .min(0, 'Payment terms are 0 to 120 days')
    .max(MAX_TERMS_DAYS, 'Payment terms are 0 to 120 days'),
  tax_rate_bp: z
    .number('The tax rate is not valid')
    .int('The tax rate is not valid')
    .min(0, 'The tax rate is 0 to 25 percent')
    .max(MAX_TAX_BP, 'The tax rate is 0 to 25 percent'),
  tax_label: optionalText(40, 'The tax name has at most 40 characters'),
  remit_to: optionalText(500, 'Where to send payment has at most 500 characters'),
  footer_note: optionalText(500, 'The footer note has at most 500 characters'),
});
export type BillingSettingsSave = z.infer<typeof billingSettingsSchema>;

// ---- customers ----

export const customerSaveSchema = z.strictObject({
  organization_id: ID,
  customer_id: optionalId,
  name: text(1, MAX_CUSTOMER_NAME, 'A name needs 1 to 200 characters'),
  contact_name: optionalText(MAX_CONTACT, 'A contact name has at most 200 characters'),
  email: optionalText(320, 'An email has at most 320 characters'),
  phone: optionalText(40, 'A phone number has at most 40 characters'),
  billing_address: optionalText(MAX_ADDRESS, 'An address has at most 500 characters'),
  notes: optionalText(MAX_CUSTOMER_NOTES, 'Notes have at most 1000 characters'),
});
export type CustomerSave = z.infer<typeof customerSaveSchema>;

export const archiveSchema = z.strictObject({ id: ID, archived: z.boolean() });
export type ArchiveInput = z.infer<typeof archiveSchema>;

// ---- rate cards ----

const clockTime = z
  .string()
  .regex(/^(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d)?$|^24:00(?::00)?$/, 'That time is not valid');
const bookingKind = z.enum(BOOKING_KINDS, 'Choose a kind of booking');

export const rateCardSaveSchema = z
  .strictObject({
    location_id: ID,
    rate_card_id: optionalId,
    name: text(1, MAX_RATE_NAME, 'A name needs 1 to 200 characters'),
    space_id: optionalId,
    booking_kind: bookingKind.nullable().optional(),
    hourly_cents: cents(MAX_HOURLY_CENTS, 'The hourly rate is not valid'),
    flat_cents: cents(MAX_HOURLY_CENTS, 'The flat amount is not valid').optional(),
    prime_days: z
      .array(z.number().int().min(1).max(7), 'Choose the prime time days')
      .max(7)
      .nullable()
      .optional(),
    prime_start: clockTime.nullable().optional(),
    prime_end: clockTime.nullable().optional(),
    prime_hourly_cents: cents(MAX_HOURLY_CENTS, 'The prime time rate is not valid')
      .nullable()
      .optional(),
    active_from: optionalDate,
    active_to: optionalDate,
  })
  .superRefine((v, ctx) => {
    const prime = [
      v.prime_days && v.prime_days.length > 0 ? 1 : 0,
      v.prime_start ? 1 : 0,
      v.prime_end ? 1 : 0,
      v.prime_hourly_cents != null ? 1 : 0,
    ];
    const count = prime.reduce((a, b) => a + b, 0);
    if (count !== 0 && count !== 4) {
      ctx.addIssue({
        code: 'custom',
        message: 'For prime time, give the days, the start, the end and the rate',
      });
    } else if (count === 4 && v.prime_start && v.prime_end) {
      if (v.prime_end.slice(0, 5) <= v.prime_start.slice(0, 5)) {
        ctx.addIssue({
          code: 'custom',
          message: 'Prime time must end after it starts, on the same day',
        });
      }
    }
    if (v.active_from && v.active_to && v.active_to < v.active_from) {
      ctx.addIssue({ code: 'custom', message: 'The last day is before the first day' });
    }
  });
export type RateCardSave = z.infer<typeof rateCardSaveSchema>;

// ---- bookings and customers ----

export const bookingCustomerSchema = z.strictObject({
  booking_id: ID,
  customer_id: ID.nullable(),
});
export type BookingCustomerInput = z.infer<typeof bookingCustomerSchema>;

export const seriesCustomerSchema = z.strictObject({
  series_id: ID,
  customer_id: ID.nullable(),
});
export type SeriesCustomerInput = z.infer<typeof seriesCustomerSchema>;

export const bookingPriceSchema = z.strictObject({
  booking_id: ID,
  // null: go back to the automatic price (the contract or the rate cards).
  amount_cents: cents(MAX_CENTS, 'The price is not valid').nullable(),
});
export type BookingPriceInput = z.infer<typeof bookingPriceSchema>;

// ---- invoices ----

export const invoiceFromBookingsSchema = z.strictObject({
  location_id: ID,
  customer_id: ID,
  booking_ids: z
    .array(ID)
    .min(1, 'Tick at least one booking')
    .max(MAX_INVOICE_BOOKINGS, 'An invoice takes at most 400 bookings')
    .refine((ids) => new Set(ids.map((i) => i.toLowerCase())).size === ids.length, {
      message: 'A booking is listed twice',
    }),
  client_submission_id: ID,
});
export type InvoiceFromBookings = z.infer<typeof invoiceFromBookingsSchema>;

export const manualInvoiceSchema = z.strictObject({
  location_id: ID,
  customer_id: ID,
  notes: optionalText(MAX_INVOICE_NOTES, 'Notes have at most 1000 characters'),
  client_submission_id: ID,
});
export type ManualInvoice = z.infer<typeof manualInvoiceSchema>;

const lineFields = {
  description: text(1, MAX_LINE_DESCRIPTION, 'A description needs 1 to 300 characters'),
  quantity_milli: z
    .number('The quantity is not valid')
    .int('The quantity is not valid')
    .min(1, 'The quantity must be more than 0')
    .max(10_000_000, 'The quantity is not valid'),
  unit_cents: cents(MAX_CENTS, 'The price is not valid'),
};
export const invoiceLineAddSchema = z.strictObject({ invoice_id: ID, ...lineFields });
export type InvoiceLineAdd = z.infer<typeof invoiceLineAddSchema>;
export const invoiceLineUpdateSchema = z.strictObject({ line_id: ID, ...lineFields });
export type InvoiceLineUpdate = z.infer<typeof invoiceLineUpdateSchema>;
export const invoiceLineRemoveSchema = z.strictObject({ line_id: ID });
export type InvoiceLineRemove = z.infer<typeof invoiceLineRemoveSchema>;

export const invoiceNotesSchema = z.strictObject({
  invoice_id: ID,
  notes: optionalText(MAX_INVOICE_NOTES, 'Notes have at most 1000 characters'),
});
export type InvoiceNotes = z.infer<typeof invoiceNotesSchema>;

export const invoiceIdSchema = z.strictObject({ invoice_id: ID });
export type InvoiceIdInput = z.infer<typeof invoiceIdSchema>;

export const voidInvoiceSchema = z.strictObject({
  invoice_id: ID,
  reason: text(1, MAX_REASON, 'Give a reason of 1 to 500 characters'),
});
export type VoidInvoice = z.infer<typeof voidInvoiceSchema>;

// ---- payments ----

export const paymentRecordSchema = z.strictObject({
  invoice_id: ID,
  amount_cents: z
    .number('The amount is not valid')
    .int('The amount is not valid')
    .min(1, 'The amount must be more than $0.00')
    .max(MAX_CENTS, 'The amount is not valid'),
  paid_on: dateOnly,
  method: z.enum(PAYMENT_METHODS, 'Choose how it was paid'),
  reference: optionalText(MAX_REFERENCE, 'A reference has at most 100 characters').refine(noCard, {
    message: 'Do not enter a card number. Use a check number or a receipt number',
  }),
  client_payment_key: ID,
});
export type PaymentRecord = z.infer<typeof paymentRecordSchema>;

export const paymentReverseSchema = z.strictObject({
  payment_id: ID,
  reason: text(1, MAX_REASON, 'Give a reason of 1 to 500 characters'),
});
export type PaymentReverse = z.infer<typeof paymentReverseSchema>;

// ---- contracts ----

export const contractSaveSchema = z
  .strictObject({
    location_id: ID,
    contract_id: optionalId,
    customer_id: ID,
    name: text(1, MAX_RATE_NAME, 'A name needs 1 to 200 characters'),
    starts_on: dateOnly,
    ends_on: dateOnly,
    hourly_cents: cents(MAX_HOURLY_CENTS, 'The contract rate is not valid'),
    bill_day: z
      .number('The bill day is not valid')
      .int('The bill day is not valid')
      .min(1, 'The bill day is 1 to 28')
      .max(28, 'The bill day is 1 to 28'),
  })
  .superRefine((v, ctx) => {
    if (v.ends_on < v.starts_on) {
      ctx.addIssue({ code: 'custom', message: 'The contract ends before it starts' });
      return;
    }
    const days =
      (Date.parse(`${v.ends_on}T00:00:00Z`) - Date.parse(`${v.starts_on}T00:00:00Z`)) / 86_400_000;
    if (days + 1 > MAX_CONTRACT_DAYS) {
      ctx.addIssue({ code: 'custom', message: 'A contract can last at most 366 days' });
    }
  });
export type ContractSave = z.infer<typeof contractSaveSchema>;

export const contractIdSchema = z.strictObject({ contract_id: ID });
export type ContractIdInput = z.infer<typeof contractIdSchema>;

// ---- filters read from the address ----

export const agingQuerySchema = z.strictObject({
  location_id: ID.nullable(),
  as_of: dateOnly,
});
export type AgingQuery = z.infer<typeof agingQuerySchema>;
