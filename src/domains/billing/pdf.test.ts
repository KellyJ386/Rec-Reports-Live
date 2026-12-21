import { describe, expect, it } from 'vitest';
import { PDFDocument } from 'pdf-lib';
import { buildInvoicePdf, type InvoicePdfInput } from './pdf';

const input: InvoicePdfInput = {
  organizationName: 'North Arena',
  remitTo: 'Pay to North Arena, PO Box 1',
  footerNote: 'Thank you.',
  numberLabel: 'Draft',
  isDraft: true,
  isVoid: false,
  statusLabel: 'Draft',
  customerName: 'Hawks',
  customerAddress: null,
  locationName: 'A1 Arena',
  issuedOn: null,
  dueOn: null,
  lines: Array.from({ length: 80 }, (_, i) => ({
    description: `Ice time ${i} ☃`,
    quantity: '1.5',
    unit: '$100.00',
    amount: '$150.00',
  })),
  subtotal: '$12,000.00',
  tax: null,
  taxLabel: 'Tax',
  total: '$12,000.00',
  paid: '$0.00',
  balance: '$12,000.00',
  notes: null,
};

describe('invoice pdf', () => {
  it('makes a multi-page PDF, even with characters the font lacks', async () => {
    const bytes = await buildInvoicePdf(input);
    expect(Buffer.from(bytes.slice(0, 5)).toString()).toBe('%PDF-');
    const doc = await PDFDocument.load(bytes);
    expect(doc.getPageCount()).toBeGreaterThan(1);
  });
});
