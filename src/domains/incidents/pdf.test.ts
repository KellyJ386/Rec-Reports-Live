import { describe, expect, it } from 'vitest';
import { PDFDocument, StandardFonts } from 'pdf-lib';
import { buildReportPdf, toPdfText, wrapText } from './pdf';

// A 1 x 1 white JPEG.
const TINY_JPEG = Uint8Array.from(
  atob(
    '/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/yQALCAABAAEBAREA/8wABgAQEAX/2gAIAQEAAD8A0s8g/9k=',
  ),
  (c) => c.charCodeAt(0),
);

describe('toPdfText', () => {
  it('keeps Latin-1 text and swaps typographic marks', () => {
    expect(toPdfText('Café “wet deck” – 5’ fall…')).toBe('Café "wet deck" - 5\' fall...');
  });
  it('prints anything else as ?', () => {
    expect(toPdfText('Pool 🏊 闭')).toBe('Pool ? ?');
    expect(toPdfText('a\u0007b\r\nc')).toBe('a?b\nc');
  });
});

describe('wrapText', () => {
  it('wraps to the width and cuts a word that is too long', async () => {
    const doc = await PDFDocument.create();
    const font = await doc.embedFont(StandardFonts.Helvetica);
    const lines = wrapText(`${'word '.repeat(40)}\n\n${'x'.repeat(300)}`, font, 10, 200);
    expect(lines.length).toBeGreaterThan(4);
    for (const l of lines) expect(font.widthOfTextAtSize(l, 10)).toBeLessThanOrEqual(200);
    expect(lines).toContain('');
  });
});

describe('wrapText speed', () => {
  it('cuts 4,000 characters with no space quickly', async () => {
    const doc = await PDFDocument.create();
    const font = await doc.embedFont(StandardFonts.Helvetica);
    const started = Date.now();
    const lines = wrapText('W'.repeat(4000), font, 10.5, 504);
    expect(Date.now() - started).toBeLessThan(500);
    for (const l of lines) expect(font.widthOfTextAtSize(l, 10.5)).toBeLessThanOrEqual(504);
    expect(lines.join('')).toBe('W'.repeat(4000));
  });
});

describe('buildReportPdf', () => {
  it('makes a PDF with the blocks, photos and a footer on each page', async () => {
    const bytes = await buildReportPdf({
      title: 'Incident report',
      subtitle: 'A1 Arena. Generated Dec 19, 2026',
      blocks: [
        { kind: 'line', label: 'Status', text: 'In review' },
        { kind: 'heading', text: 'What happened' },
        { kind: 'paragraph', text: 'A long summary. '.repeat(400) },
        { kind: 'note', text: 'A note' },
      ],
      photos: [TINY_JPEG, Uint8Array.from([1, 2, 3])],
      photosNote: '1 more photo is too large to include.',
      footer: 'Confidential',
    });
    expect(new TextDecoder('latin1').decode(bytes.subarray(0, 5))).toBe('%PDF-');
    const doc = await PDFDocument.load(bytes);
    expect(doc.getPageCount()).toBeGreaterThan(1);
    expect(doc.getTitle()).toBe('Incident report');
  });
});
