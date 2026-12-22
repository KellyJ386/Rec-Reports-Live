// Pure billing helpers: money text, cents parsing (no floating point), labels, aging buckets and
// the CSV guard. The database owns every total; nothing here adds up an invoice. Never logs.

/** The most a money input may hold, in cents (stays inside a 32-bit integer). */
export const MAX_CENTS = 2_000_000_000;

/** 12345 -> "$123.45"; -250 -> "-$2.50". Whole cents only. */
export function formatCents(cents: number | null | undefined): string {
  if (cents === null || cents === undefined || !Number.isInteger(cents)) return '';
  const abs = Math.abs(cents);
  const whole = Math.trunc(abs / 100)
    .toString()
    .replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  const frac = (abs % 100).toString().padStart(2, '0');
  return `${cents < 0 ? '-' : ''}$${whole}.${frac}`;
}

/** The same amount as plain digits for an input box: 12345 -> "123.45". */
export function centsToInput(cents: number | null | undefined): string {
  if (cents === null || cents === undefined || !Number.isInteger(cents)) return '';
  const abs = Math.abs(cents);
  return `${cents < 0 ? '-' : ''}${Math.trunc(abs / 100)}.${(abs % 100).toString().padStart(2, '0')}`;
}

const DOLLARS = /^\$?(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{1,2}))?$/;

/**
 * "12", "12.5", "$1,234.56" -> cents, by string arithmetic only. null for anything else
 * (blank, negative, more than two decimals, letters, above MAX_CENTS).
 */
export function parseDollarsToCents(text: string): number | null {
  const m = DOLLARS.exec(text.trim());
  if (!m) return null;
  const whole = (m[1] ?? '').replace(/,/g, '');
  if (whole.length > 10) return null;
  const frac = (m[2] ?? '').padEnd(2, '0');
  const cents = Number(whole) * 100 + Number(frac);
  return Number.isSafeInteger(cents) && cents <= MAX_CENTS ? cents : null;
}

/** 1500 -> "1.5"; 250 -> "0.25"; 2000 -> "2". Quantities are in thousandths. */
export function formatQuantity(milli: number): string {
  if (!Number.isInteger(milli)) return '';
  const whole = Math.trunc(milli / 1000);
  const frac = (milli % 1000).toString().padStart(3, '0').replace(/0+$/, '');
  return frac ? `${whole}.${frac}` : `${whole}`;
}

/** "1.5" -> 1500 (thousandths), up to three decimals; null for anything else. */
export function parseQuantityToMilli(text: string): number | null {
  const m = /^(\d{1,5})(?:\.(\d{1,3}))?$/.exec(text.trim());
  if (!m) return null;
  const n = Number(m[1]) * 1000 + Number((m[2] ?? '').padEnd(3, '0'));
  return n > 0 && n <= 10_000_000 ? n : null;
}

/** Basis points as a percent: 825 -> "8.25%". */
export function formatBasisPoints(bp: number): string {
  if (!Number.isInteger(bp)) return '';
  const whole = Math.trunc(bp / 100);
  const frac = (bp % 100).toString().padStart(2, '0').replace(/0+$/, '');
  return `${whole}${frac ? `.${frac}` : ''}%`;
}

/** "8.25" -> 825; null when not a percent with up to two decimals. */
export function parsePercentToBasisPoints(text: string): number | null {
  const m = /^(\d{1,3})(?:\.(\d{1,2}))?%?$/.exec(text.trim());
  if (!m) return null;
  return Number(m[1]) * 100 + Number((m[2] ?? '').padEnd(2, '0'));
}

// ---- labels ----

export const INVOICE_STATUSES = ['draft', 'issued', 'partially_paid', 'paid', 'void'] as const;
export type InvoiceStatus = (typeof INVOICE_STATUSES)[number];
const INVOICE_STATUS_LABELS: Record<InvoiceStatus, string> = {
  draft: 'Draft',
  issued: 'Unpaid',
  partially_paid: 'Part paid',
  paid: 'Paid',
  void: 'Void',
};
export function invoiceStatusLabel(status: string): string {
  return INVOICE_STATUS_LABELS[status as InvoiceStatus] ?? 'Unknown';
}

/** The number, or "Draft" until one is issued. */
export function invoiceLabel(invoice: { number: string | null; status?: string }): string {
  if (invoice.number) return invoice.number;
  return invoice.status === 'void' ? 'Void (no number)' : 'Draft';
}

export const PAYMENT_METHODS = ['check', 'cash', 'bank_transfer', 'card_outside', 'other'] as const;
export type PaymentMethod = (typeof PAYMENT_METHODS)[number];
const METHOD_LABELS: Record<PaymentMethod, string> = {
  check: 'Check',
  cash: 'Cash',
  bank_transfer: 'Bank transfer',
  card_outside: 'Card (taken elsewhere)',
  other: 'Other',
};
export const PAYMENT_METHOD_OPTIONS = PAYMENT_METHODS.map((value) => ({
  value,
  label: METHOD_LABELS[value],
}));
export function paymentMethodLabel(method: string): string {
  return METHOD_LABELS[method as PaymentMethod] ?? 'Other';
}

export const CONTRACT_STATUSES = ['draft', 'active', 'completed', 'cancelled'] as const;
export type ContractStatus = (typeof CONTRACT_STATUSES)[number];
const CONTRACT_LABELS: Record<ContractStatus, string> = {
  draft: 'Not started',
  active: 'Active',
  completed: 'Finished',
  cancelled: 'Cancelled',
};
export function contractStatusLabel(status: string): string {
  return CONTRACT_LABELS[status as ContractStatus] ?? 'Unknown';
}

const PRICE_SOURCE_LABELS: Record<string, string> = {
  rate_card: 'Rate card',
  contract: 'Season contract',
  manual: 'Set by hand',
};
export function priceSourceLabel(source: string | null | undefined): string {
  return (source && PRICE_SOURCE_LABELS[source]) || 'Unknown';
}

/** A line's amount, or "No price" when none is set (an unpriced booking is never $0.00). */
export function lineAmountText(amountCents: number | null | undefined): string {
  return amountCents === null || amountCents === undefined ? 'No price' : formatCents(amountCents);
}

/** "Mon 12 Jan 2027" style is avoided: dates stay as typed, e.g. "Jan 5, 2027". */
export function formatDateOnly(date: string | null | undefined): string {
  if (!date || !/^\d{4}-\d{2}-\d{2}$/.test(date)) return '';
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  const [y, m, d] = date.split('-').map(Number) as [number, number, number];
  return `${months[m - 1] ?? '?'} ${d}, ${y}`;
}

/** "2027-02-01" -> "February 2027" (a contract invoice's month). */
export function formatMonth(date: string | null | undefined): string {
  if (!date || !/^\d{4}-\d{2}/.test(date)) return '';
  const months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  const [y, m] = date.split('-').map(Number) as [number, number];
  return `${months[m - 1] ?? '?'} ${y}`;
}

// ---- aging ----

export const AGING_BUCKETS = [
  'current',
  'days_1_30',
  'days_31_60',
  'days_61_90',
  'over_90',
] as const;
export type AgingBucket = (typeof AGING_BUCKETS)[number];
const AGING_LABELS: Record<AgingBucket, string> = {
  current: 'Not due yet',
  days_1_30: '1 to 30 days late',
  days_31_60: '31 to 60 days late',
  days_61_90: '61 to 90 days late',
  over_90: 'Over 90 days late',
};
export function agingBucketLabel(bucket: AgingBucket): string {
  return AGING_LABELS[bucket];
}

/** Whole days between two YYYY-MM-DD dates (later - earlier). */
export function daysBetween(earlier: string, later: string): number {
  const a = Date.parse(`${earlier}T00:00:00Z`);
  const b = Date.parse(`${later}T00:00:00Z`);
  return Math.round((b - a) / 86_400_000);
}

/** An issued invoice with a balance whose due date is before `today` (the location's date). */
export function isOverdue(
  invoice: { status: string; due_on: string | null; balance_cents: number | null },
  today: string,
): boolean {
  return (
    (invoice.status === 'issued' || invoice.status === 'partially_paid') &&
    invoice.due_on !== null &&
    (invoice.balance_cents ?? 0) > 0 &&
    invoice.due_on < today
  );
}

// ---- CSV ----

/**
 * One CSV cell. A cell starting with = + - @ tab or CR is prefixed with ' so a spreadsheet reads
 * it as text, never a formula. Quotes, commas and line breaks are quoted.
 */
export function csvCell(value: string | number | null | undefined): string {
  let text = value === null || value === undefined ? '' : String(value);
  if (/^[=+\-@\t\r]/.test(text)) text = `'${text}`;
  return /[",\r\n]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
}

export function toCsv(
  rows: ReadonlyArray<ReadonlyArray<string | number | null | undefined>>,
): string {
  return rows.map((r) => r.map(csvCell).join(',')).join('\r\n') + '\r\n';
}

/** The date (YYYY-MM-DD) in a time zone at an instant. Used for "today" at a location. */
export function localDate(ms: number, timeZone: string): string {
  try {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    }).formatToParts(new Date(ms));
    const get = (type: string) => parts.find((p) => p.type === type)?.value ?? '';
    return `${get('year')}-${get('month')}-${get('day')}`;
  } catch {
    return new Date(ms).toISOString().slice(0, 10);
  }
}
