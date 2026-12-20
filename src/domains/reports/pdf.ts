// PDF export (slice 7d) with pdf-lib: a plain table on landscape Letter pages, the title and dates
// on the first page, the column heads and page numbers on every page. Pure: rows in, bytes out.
// Helvetica (a PDF standard font): text outside Western European prints as "?" (toPdfText).
// A cell that is too wide is cut with "...". It never logs.
import { PDFDocument, StandardFonts, rgb, type PDFFont, type PDFPage } from 'pdf-lib';
import { toPdfText } from '@/domains/incidents';
import { cellText, type ExportColumn } from './logic';
import type { ExportRow } from './schemas';

export type ExportPdfInput = {
  title: string;
  /** E.g. "A1 Arena. Nov 1 to 30, 2026. 42 rows." */
  subtitle: string;
  columns: readonly ExportColumn[];
  rows: readonly ExportRow[];
  timeZone: string;
  note?: string | null;
};

const PAGE_W = 792;
const PAGE_H = 612;
const MARGIN = 36;
const WIDTH = PAGE_W - 2 * MARGIN;
const SIZE = 8.5;
const ROW_H = 13;
const PAD = 4;

/** Column widths in points: text columns get twice the share of the others. */
export function columnWidths(columns: readonly ExportColumn[]): number[] {
  const weights = columns.map((col) =>
    col.type === 'text' ? 2 : col.type === 'datetime' ? 1.6 : 1,
  );
  const total = weights.reduce((a, b) => a + b, 0) || 1;
  return weights.map((w) => (w / total) * WIDTH);
}

/** Text cut to fit `width` points, with "..." when it was cut. */
export function fitText(text: string, font: PDFFont, size: number, width: number): string {
  const clean = toPdfText(text).replace(/\s+/g, ' ').trim();
  if (font.widthOfTextAtSize(clean, size) <= width) return clean;
  let lo = 0;
  let hi = clean.length;
  while (lo < hi) {
    const mid = Math.ceil((lo + hi) / 2);
    if (font.widthOfTextAtSize(`${clean.slice(0, mid)}...`, size) <= width) lo = mid;
    else hi = mid - 1;
  }
  return `${clean.slice(0, lo).trimEnd()}...`;
}

export async function buildExportPdf(input: ExportPdfInput): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  doc.setTitle(toPdfText(input.title));
  doc.setCreator('Rec Reports');
  doc.setProducer('Rec Reports');
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const widths = columnWidths(input.columns);
  const ink = rgb(0.1, 0.12, 0.16);
  const muted = rgb(0.42, 0.45, 0.5);
  const line = rgb(0.85, 0.87, 0.9);

  let page: PDFPage = doc.addPage([PAGE_W, PAGE_H]);
  let y = PAGE_H - MARGIN;

  const drawHead = () => {
    let x = MARGIN;
    for (let i = 0; i < input.columns.length; i += 1) {
      const w = widths[i] ?? 0;
      page.drawText(fitText(input.columns[i]!.label, bold, SIZE, w - PAD), {
        x,
        y: y - SIZE,
        size: SIZE,
        font: bold,
        color: ink,
      });
      x += w;
    }
    y -= ROW_H;
    page.drawLine({
      start: { x: MARGIN, y: y + 3 },
      end: { x: PAGE_W - MARGIN, y: y + 3 },
      thickness: 0.8,
      color: ink,
    });
  };

  page.drawText(fitText(input.title, bold, 15, WIDTH), {
    x: MARGIN,
    y: y - 15,
    size: 15,
    font: bold,
    color: ink,
  });
  y -= 22;
  page.drawText(fitText(input.subtitle, font, 10, WIDTH), {
    x: MARGIN,
    y: y - 10,
    size: 10,
    font,
    color: muted,
  });
  y -= 18;
  if (input.note) {
    page.drawText(fitText(input.note, bold, 9, WIDTH), {
      x: MARGIN,
      y: y - 9,
      size: 9,
      font: bold,
      color: ink,
    });
    y -= 16;
  }
  drawHead();

  if (input.rows.length === 0) {
    page.drawText('No rows for these dates.', {
      x: MARGIN,
      y: y - SIZE - 2,
      size: SIZE,
      font,
      color: muted,
    });
  }
  for (const row of input.rows) {
    if (y - ROW_H < MARGIN + 14) {
      page = doc.addPage([PAGE_W, PAGE_H]);
      y = PAGE_H - MARGIN;
      drawHead();
    }
    let x = MARGIN;
    for (let i = 0; i < input.columns.length; i += 1) {
      const col = input.columns[i]!;
      const w = widths[i] ?? 0;
      const text = fitText(cellText(col, row[col.key], input.timeZone), font, SIZE, w - PAD);
      if (text !== '') page.drawText(text, { x, y: y - SIZE - 1, size: SIZE, font, color: ink });
      x += w;
    }
    y -= ROW_H;
    page.drawLine({
      start: { x: MARGIN, y: y + 3 },
      end: { x: PAGE_W - MARGIN, y: y + 3 },
      thickness: 0.4,
      color: line,
    });
  }

  const pages = doc.getPages();
  pages.forEach((p, i) => {
    const label = `Page ${i + 1} of ${pages.length}`;
    p.drawText(label, {
      x: PAGE_W - MARGIN - font.widthOfTextAtSize(label, 8),
      y: MARGIN - 18,
      size: 8,
      font,
      color: muted,
    });
  });
  return doc.save();
}
