// The PDF of one invoice. Pure: it takes text that is already formatted and returns the PDF
// bytes, so it is unit tested. Letter pages, Helvetica (standard fonts: Western European text
// only; anything else prints as "?"). A draft carries a large "Draft" watermark on every page.
// It never logs and never holds more than the invoice itself.
import { PDFDocument, StandardFonts, degrees, rgb, type PDFFont, type PDFPage } from 'pdf-lib';
import { toPdfText } from '@/domains/incidents';

export type InvoicePdfInput = {
  organizationName: string;
  /** Where to send payment (letterhead). */
  remitTo: string | null;
  footerNote: string | null;
  /** "INV-2027-0004", or "Draft". */
  numberLabel: string;
  isDraft: boolean;
  isVoid: boolean;
  statusLabel: string;
  customerName: string;
  customerAddress: string | null;
  locationName: string;
  issuedOn: string | null;
  dueOn: string | null;
  lines: { description: string; quantity: string; unit: string; amount: string }[];
  subtotal: string;
  tax: string | null;
  taxLabel: string;
  total: string;
  paid: string;
  balance: string;
  notes: string | null;
};

const PAGE_W = 612;
const PAGE_H = 792;
const MARGIN = 54;
const WIDTH = PAGE_W - 2 * MARGIN;
const BODY = 10;
const LEADING = 13;
// Right edges of the number columns.
const COL_AMOUNT = PAGE_W - MARGIN;
const COL_UNIT = COL_AMOUNT - 80;
const COL_QTY = COL_UNIT - 80;
const DESC_W = COL_QTY - 40 - MARGIN;

function wrap(text: string, font: PDFFont, size: number, width: number): string[] {
  const out: string[] = [];
  for (const para of toPdfText(text).split('\n')) {
    let line = '';
    for (const word of para.split(/ +/).filter(Boolean)) {
      let w = word;
      while (font.widthOfTextAtSize(w, size) > width) {
        let cut = w.length - 1;
        while (cut > 1 && font.widthOfTextAtSize(w.slice(0, cut), size) > width) cut--;
        if (line) {
          out.push(line);
          line = '';
        }
        out.push(w.slice(0, cut));
        w = w.slice(cut);
      }
      const next = line ? `${line} ${w}` : w;
      if (line && font.widthOfTextAtSize(next, size) > width) {
        out.push(line);
        line = w;
      } else line = next;
    }
    out.push(line);
  }
  return out;
}

export async function buildInvoicePdf(input: InvoicePdfInput): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  doc.setTitle(toPdfText(`Invoice ${input.numberLabel}`));
  doc.setProducer('Rec Reports');
  doc.setCreator('Rec Reports');
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);

  let page!: PDFPage;
  let y = 0;
  const newPage = () => {
    page = doc.addPage([PAGE_W, PAGE_H]);
    y = PAGE_H - MARGIN;
  };
  const room = (h: number) => {
    if (y - h < MARGIN + 30) newPage();
  };
  const draw = (t: string, x: number, f: PDFFont, size = BODY) =>
    page.drawText(toPdfText(t), { x, y, size, font: f, color: rgb(0, 0, 0) });
  const right = (t: string, edge: number, f: PDFFont, size = BODY) => {
    const s = toPdfText(t);
    page.drawText(s, { x: edge - f.widthOfTextAtSize(s, size), y, size, font: f });
  };
  const para = (t: string, f: PDFFont = font, size = BODY, x = MARGIN, width = WIDTH) => {
    for (const l of wrap(t, f, size, width)) {
      room(LEADING);
      y -= LEADING;
      if (l) draw(l, x, f, size);
    }
  };

  newPage();
  // Letterhead.
  para(input.organizationName, bold, 16);
  if (input.remitTo) para(input.remitTo, font, 9);
  y -= 10;
  room(LEADING * 2);
  y -= 18;
  draw(input.isVoid ? 'Invoice (void)' : 'Invoice', MARGIN, bold, 14);
  right(input.numberLabel, COL_AMOUNT, bold, 14);
  y -= 4;
  para(`Status: ${input.statusLabel}`, font, 9);
  para(`Location: ${input.locationName}`, font, 9);
  if (input.issuedOn) para(`Issued: ${input.issuedOn}`, font, 9);
  if (input.dueOn) para(`Due: ${input.dueOn}`, font, 9);
  y -= 8;
  para('Bill to', bold, 10);
  para(input.customerName);
  if (input.customerAddress) para(input.customerAddress);
  y -= 10;

  // Lines table.
  const head = () => {
    room(LEADING * 2);
    y -= LEADING;
    draw('Description', MARGIN, bold);
    right('Qty', COL_QTY, bold);
    right('Price', COL_UNIT, bold);
    right('Amount', COL_AMOUNT, bold);
    y -= 3;
    page.drawLine({
      start: { x: MARGIN, y },
      end: { x: COL_AMOUNT, y },
      thickness: 0.5,
      color: rgb(0.4, 0.4, 0.4),
    });
  };
  head();
  for (const l of input.lines) {
    const rows = wrap(l.description, font, BODY, DESC_W);
    if (y - LEADING * rows.length < MARGIN + 30) {
      newPage();
      head();
    }
    rows.forEach((r, i) => {
      y -= LEADING;
      if (r) draw(r, MARGIN, font);
      if (i === 0) {
        right(l.quantity, COL_QTY, font);
        right(l.unit, COL_UNIT, font);
        right(l.amount, COL_AMOUNT, font);
      }
    });
  }
  y -= 8;

  const total = (label: string, value: string, f: PDFFont = font) => {
    room(LEADING);
    y -= LEADING;
    draw(label, COL_UNIT - 60, f);
    right(value, COL_AMOUNT, f);
  };
  total('Subtotal', input.subtotal);
  if (input.tax !== null) total(input.taxLabel, input.tax);
  total('Total', input.total, bold);
  total('Paid', input.paid);
  total('Balance due', input.balance, bold);

  if (input.notes) {
    y -= 10;
    para('Notes', bold);
    para(input.notes);
  }
  if (input.footerNote) {
    y -= 10;
    para(input.footerNote, font, 9);
  }

  const pages = doc.getPages();
  pages.forEach((p, i) => {
    p.drawText(toPdfText(`${input.numberLabel}   Page ${i + 1} of ${pages.length}`), {
      x: MARGIN,
      y: MARGIN - 24,
      size: 8,
      font,
      color: rgb(0.3, 0.3, 0.3),
    });
    const mark = input.isDraft ? 'DRAFT' : input.isVoid ? 'VOID' : null;
    if (mark) {
      p.drawText(mark, {
        x: 130,
        y: 250,
        size: 120,
        font: bold,
        color: rgb(0.85, 0.85, 0.85),
        rotate: degrees(35),
        opacity: 0.5,
      });
    }
  });
  return doc.save();
}
