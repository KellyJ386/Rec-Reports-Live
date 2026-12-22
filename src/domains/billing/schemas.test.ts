import { describe, expect, it, vi } from 'vitest';

// The scheduling index reaches the public schedule service, whose anon client is server-only.
vi.mock('server-only', () => ({}));
import {
  billingSettingsSchema,
  contractSaveSchema,
  customerSaveSchema,
  invoiceFromBookingsSchema,
  paymentRecordSchema,
  paymentReverseSchema,
  rateCardSaveSchema,
  voidInvoiceSchema,
} from './schemas';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';

describe('customer', () => {
  it('needs a name and rejects unknown keys', () => {
    expect(customerSaveSchema.safeParse({ organization_id: ID, name: 'Hawks' }).success).toBe(true);
    expect(customerSaveSchema.safeParse({ organization_id: ID, name: '  ' }).success).toBe(false);
    expect(customerSaveSchema.safeParse({ organization_id: ID, name: 'x', extra: 1 }).success).toBe(
      false,
    );
  });
});

describe('rate card', () => {
  const base = { location_id: ID, name: 'Rink A', hourly_cents: 15000 };
  it('accepts a plain card and a prime window ending at 24:00', () => {
    expect(rateCardSaveSchema.safeParse(base).success).toBe(true);
    expect(
      rateCardSaveSchema.safeParse({
        ...base,
        prime_days: [1, 2, 3],
        prime_start: '17:00',
        prime_end: '24:00',
        prime_hourly_cents: 20000,
      }).success,
    ).toBe(true);
  });
  it('refuses half a prime window and one that crosses midnight', () => {
    expect(rateCardSaveSchema.safeParse({ ...base, prime_start: '17:00' }).success).toBe(false);
    expect(
      rateCardSaveSchema.safeParse({
        ...base,
        prime_days: [1],
        prime_start: '22:00',
        prime_end: '02:00',
        prime_hourly_cents: 1,
      }).success,
    ).toBe(false);
  });
  it('limits the hourly rate and refuses non-integer cents', () => {
    expect(rateCardSaveSchema.safeParse({ ...base, hourly_cents: 10_000_001 }).success).toBe(false);
    expect(rateCardSaveSchema.safeParse({ ...base, hourly_cents: 10.5 }).success).toBe(false);
  });
});

describe('invoice from bookings', () => {
  const base = { location_id: ID, customer_id: ID, client_submission_id: ID };
  it('needs 1 to 200 distinct bookings', () => {
    expect(invoiceFromBookingsSchema.safeParse({ ...base, booking_ids: [ID] }).success).toBe(true);
    expect(invoiceFromBookingsSchema.safeParse({ ...base, booking_ids: [] }).success).toBe(false);
    expect(invoiceFromBookingsSchema.safeParse({ ...base, booking_ids: [ID, ID] }).success).toBe(
      false,
    );
  });
});

describe('payment', () => {
  const base = {
    invoice_id: ID,
    amount_cents: 5000,
    paid_on: '2027-01-05',
    method: 'check',
    client_payment_key: ID2,
  };
  it('takes a payment and refuses zero, bad methods and card numbers', () => {
    expect(paymentRecordSchema.safeParse({ ...base, reference: 'Check 1042' }).success).toBe(true);
    expect(paymentRecordSchema.safeParse({ ...base, amount_cents: 0 }).success).toBe(false);
    expect(paymentRecordSchema.safeParse({ ...base, method: 'bitcoin' }).success).toBe(false);
    expect(
      paymentRecordSchema.safeParse({ ...base, reference: '4111 1111 1111 1111' }).success,
    ).toBe(false);
    expect(paymentRecordSchema.safeParse({ ...base, paid_on: '2027-02-30' }).success).toBe(false);
  });
  it('needs a reason to reverse or void', () => {
    expect(paymentReverseSchema.safeParse({ payment_id: ID, reason: '' }).success).toBe(false);
    expect(paymentReverseSchema.safeParse({ payment_id: ID, reason: 'Bounced' }).success).toBe(
      true,
    );
    expect(voidInvoiceSchema.safeParse({ invoice_id: ID, reason: ' ' }).success).toBe(false);
  });
});

describe('contract', () => {
  const base = {
    location_id: ID,
    customer_id: ID,
    name: 'Winter',
    starts_on: '2027-01-01',
    ends_on: '2027-03-31',
    hourly_cents: 12000,
    bill_day: 1,
  };
  it('checks the season, the bill day and the length', () => {
    expect(contractSaveSchema.safeParse(base).success).toBe(true);
    expect(contractSaveSchema.safeParse({ ...base, bill_day: 29 }).success).toBe(false);
    expect(contractSaveSchema.safeParse({ ...base, ends_on: '2026-12-31' }).success).toBe(false);
    expect(contractSaveSchema.safeParse({ ...base, ends_on: '2028-01-02' }).success).toBe(false);
  });
});

describe('settings', () => {
  const base = {
    organization_id: ID,
    invoice_prefix: 'INV',
    payment_terms_days: 30,
    tax_rate_bp: 0,
  };
  it('limits terms, tax and prefix', () => {
    expect(billingSettingsSchema.safeParse(base).success).toBe(true);
    expect(billingSettingsSchema.safeParse({ ...base, payment_terms_days: 121 }).success).toBe(
      false,
    );
    expect(billingSettingsSchema.safeParse({ ...base, tax_rate_bp: 2501 }).success).toBe(false);
    expect(billingSettingsSchema.safeParse({ ...base, invoice_prefix: 'a b' }).success).toBe(false);
  });
});
