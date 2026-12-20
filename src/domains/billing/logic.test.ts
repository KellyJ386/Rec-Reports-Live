import { describe, expect, it } from 'vitest';
import {
  agingBucketLabel,
  centsToInput,
  csvCell,
  daysBetween,
  formatBasisPoints,
  formatCents,
  formatQuantity,
  invoiceLabel,
  invoiceStatusLabel,
  isOverdue,
  lineAmountText,
  parseDollarsToCents,
  parsePercentToBasisPoints,
  parseQuantityToMilli,
  toCsv,
} from './logic';

describe('money text', () => {
  it('formats cents', () => {
    expect(formatCents(0)).toBe('$0.00');
    expect(formatCents(5)).toBe('$0.05');
    expect(formatCents(123456)).toBe('$1,234.56');
    expect(formatCents(-250)).toBe('-$2.50');
    expect(formatCents(null)).toBe('');
    expect(formatCents(1.5)).toBe('');
  });
  it('parses dollars with no floating point', () => {
    expect(parseDollarsToCents('12')).toBe(1200);
    expect(parseDollarsToCents('12.5')).toBe(1250);
    expect(parseDollarsToCents('$1,234.56')).toBe(123456);
    expect(parseDollarsToCents('0.07')).toBe(7);
    expect(parseDollarsToCents('19.99')).toBe(1999);
    expect(parseDollarsToCents('1.005')).toBeNull();
    expect(parseDollarsToCents('-5')).toBeNull();
    expect(parseDollarsToCents('')).toBeNull();
    expect(parseDollarsToCents('abc')).toBeNull();
    expect(parseDollarsToCents('1,23')).toBeNull();
    expect(parseDollarsToCents('99999999999')).toBeNull();
  });
  it('round trips through the input box', () => {
    for (const c of [0, 1, 99, 100, 123456]) {
      expect(parseDollarsToCents(centsToInput(c))).toBe(c);
    }
  });
  it('handles quantities and percents', () => {
    expect(formatQuantity(1500)).toBe('1.5');
    expect(formatQuantity(2000)).toBe('2');
    expect(formatQuantity(250)).toBe('0.25');
    expect(parseQuantityToMilli('1.5')).toBe(1500);
    expect(parseQuantityToMilli('0')).toBeNull();
    expect(parseQuantityToMilli('1.2345')).toBeNull();
    expect(formatBasisPoints(825)).toBe('8.25%');
    expect(formatBasisPoints(0)).toBe('0%');
    expect(parsePercentToBasisPoints('8.25')).toBe(825);
    expect(parsePercentToBasisPoints('7%')).toBe(700);
    expect(parsePercentToBasisPoints('x')).toBeNull();
  });
});

describe('labels', () => {
  it('names drafts and statuses in plain words', () => {
    expect(invoiceLabel({ number: null, status: 'draft' })).toBe('Draft');
    expect(invoiceLabel({ number: 'INV-2027-0004', status: 'issued' })).toBe('INV-2027-0004');
    expect(invoiceStatusLabel('partially_paid')).toBe('Part paid');
    expect(invoiceStatusLabel('nope')).toBe('Unknown');
    expect(agingBucketLabel('over_90')).toBe('Over 90 days late');
  });
  it('never shows an unpriced line as $0.00', () => {
    expect(lineAmountText(null)).toBe('No price');
    expect(lineAmountText(0)).toBe('$0.00');
  });
});

describe('overdue', () => {
  const base = { status: 'issued', due_on: '2027-01-10', balance_cents: 100 };
  it('is late only after the due date, with a balance, once issued', () => {
    expect(isOverdue(base, '2027-01-11')).toBe(true);
    expect(isOverdue(base, '2027-01-10')).toBe(false);
    expect(isOverdue({ ...base, status: 'draft' }, '2027-02-01')).toBe(false);
    expect(isOverdue({ ...base, balance_cents: 0 }, '2027-02-01')).toBe(false);
  });
  it('counts days', () => {
    expect(daysBetween('2027-01-01', '2027-01-31')).toBe(30);
  });
});

describe('csv', () => {
  it('guards formula cells', () => {
    for (const c of ['=1+1', '+1', '-1', '@SUM(A1)', '\tx', '\rx']) {
      expect(csvCell(c).replace(/^"/, '').startsWith("'")).toBe(true);
    }
    expect(csvCell('Normal')).toBe('Normal');
  });
  it('quotes commas, quotes and line breaks', () => {
    expect(csvCell('a,b')).toBe('"a,b"');
    expect(csvCell('say "hi"')).toBe('"say ""hi"""');
    expect(csvCell(null)).toBe('');
  });
  it('joins rows', () => {
    expect(
      toCsv([
        ['a', 1],
        ['=x', null],
      ]),
    ).toBe("a,1\r\n'=x,\r\n");
  });
});
