import { describe, expect, it } from 'vitest';
import { PDFDocument, StandardFonts } from 'pdf-lib';
import { buildExportPdf, columnWidths, fitText } from './pdf';
import { EXPORT_COLUMNS } from './logic';

describe('export PDF', () => {
  it('splits the width across the columns', () => {
    const widths = columnWidths(EXPORT_COLUMNS.work_orders);
    expect(widths.reduce((a, b) => a + b, 0)).toBeCloseTo(720);
  });

  it('cuts text that does not fit', async () => {
    const doc = await PDFDocument.create();
    const font = await doc.embedFont(StandardFonts.Helvetica);
    expect(fitText('short', font, 9, 200)).toBe('short');
    const cut = fitText('a very long title '.repeat(10), font, 9, 60);
    expect(cut.endsWith('...')).toBe(true);
    expect(font.widthOfTextAtSize(cut, 9)).toBeLessThanOrEqual(60);
  });

  it('makes one page per screenful of rows', async () => {
    const rows = Array.from({ length: 90 }, (_, i) => ({
      created_at: '2026-11-03T19:05:00Z',
      title: `Order ${i}`,
      source: 'request',
      priority: 'normal',
      status: 'open',
      due_on: '2026-11-05',
      completed_at: null,
      asset: null,
      space: 'Rink 1',
    }));
    const bytes = await buildExportPdf({
      title: 'Work orders',
      subtitle: 'A1 Arena. Nov 1 to 30, 2026. 90 rows.',
      columns: EXPORT_COLUMNS.work_orders,
      rows,
      timeZone: 'America/New_York',
      note: null,
    });
    const doc = await PDFDocument.load(bytes);
    expect(doc.getPageCount()).toBeGreaterThan(1);
    expect(new TextDecoder().decode(bytes.slice(0, 5))).toBe('%PDF-');
  });

  it('says when there are no rows', async () => {
    const bytes = await buildExportPdf({
      title: 'Headcounts',
      subtitle: 'x',
      columns: EXPORT_COLUMNS.headcounts,
      rows: [],
      timeZone: 'UTC',
    });
    expect((await PDFDocument.load(bytes)).getPageCount()).toBe(1);
  });
});
