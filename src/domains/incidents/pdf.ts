// The PDF of one incident or accident report (slice 4d). Pure: it takes text that is already
// formatted and photo bytes, and returns the PDF bytes, so it is unit tested. It never logs.
//
// Letter pages, Helvetica (the PDF standard fonts, so nothing is downloaded or embedded). Those
// fonts cover Western European text only (WinAnsi); any other character prints as "?".
import { PDFDocument, StandardFonts, rgb, type PDFFont, type PDFPage } from 'pdf-lib';

export type PdfBlock =
  | { kind: 'heading'; text: string }
  | { kind: 'line'; label?: string; text: string }
  | { kind: 'paragraph'; text: string }
  | { kind: 'note'; text: string };

export type ReportPdfInput = {
  title: string;
  /** Under the title, e.g. "A1 Arena. Generated Dec 19, 2026, 4:12 PM by Morgan Mock". */
  subtitle: string;
  blocks: PdfBlock[];
  /** JPEG bytes, in order. */
  photos: Uint8Array[];
  /** Said under the photos heading when some were left out, e.g. "2 more photos are too large". */
  photosNote?: string;
  /** On every page, e.g. "Confidential: injury details". */
  footer: string;
};

const PAGE_W = 612;
const PAGE_H = 792;
const MARGIN = 54;
const WIDTH = PAGE_W - 2 * MARGIN;
const BODY = 10.5;
const LEADING = 14;
const PHOTO_MAX_H = 330;

const REPLACEMENTS: Record<string, string> = {
  '\u2018': "'",
  '\u2019': "'",
  '\u201a': "'",
  '\u201b': "'",
  '\u201c': '"',
  '\u201d': '"',
  '\u201e': '"',
  '\u2013': '-',
  '\u2014': '-',
  '\u2212': '-',
  '\u2026': '...',
  '\u2022': '-',
  '\u00a0': ' ',
  '\u202f': ' ',
  '\u2009': ' ',
  '\t': ' ',
};

/** Text the standard fonts can print: Latin-1 printable characters; anything else is "?". */
export function toPdfText(text: string): string {
  let out = '';
  for (const ch of text.normalize('NFC')) {
    const r = REPLACEMENTS[ch];
    if (r !== undefined) {
      out += r;
      continue;
    }
    const code = ch.codePointAt(0) ?? 0;
    if ((code >= 0x20 && code <= 0x7e) || (code >= 0xa1 && code <= 0xff)) out += ch;
    else if (code === 0x0a) out += '\n';
    else if (code === 0x0d) continue;
    else out += '?';
  }
  return out;
}

/** Break text into lines that fit the width (long words are cut). Blank lines are kept. */
export function wrapText(text: string, font: PDFFont, size: number, width: number): string[] {
  const lines: string[] = [];
  for (const para of toPdfText(text).split('\n')) {
    const words = para.split(/ +/).filter((w) => w.length > 0);
    if (words.length === 0) {
      lines.push('');
      continue;
    }
    let line = '';
    for (let word of words) {
      if (font.widthOfTextAtSize(word, size) > width) {
        // A word wider than the line: cut it into pieces, one pass over its character widths.
        if (line) {
          lines.push(line);
          line = '';
        }
        let piece = '';
        let pieceWidth = 0;
        for (const ch of word) {
          const w = font.widthOfTextAtSize(ch, size);
          if (piece && pieceWidth + w > width) {
            lines.push(piece);
            piece = '';
            pieceWidth = 0;
          }
          piece += ch;
          pieceWidth += w;
        }
        word = piece;
      }
      const next = line ? `${line} ${word}` : word;
      if (font.widthOfTextAtSize(next, size) > width && line) {
        lines.push(line);
        line = word;
      } else {
        line = next;
      }
    }
    lines.push(line);
  }
  return lines;
}

class Writer {
  page!: PDFPage;
  y = 0;
  constructor(
    readonly doc: PDFDocument,
    readonly font: PDFFont,
    readonly bold: PDFFont,
  ) {
    this.newPage();
  }
  newPage() {
    this.page = this.doc.addPage([PAGE_W, PAGE_H]);
    this.y = PAGE_H - MARGIN;
  }
  room(height: number) {
    if (this.y - height < MARGIN + 20) this.newPage();
  }
  text(lines: string[], font: PDFFont, size: number, indent = 0) {
    for (const line of lines) {
      this.room(LEADING);
      this.y -= LEADING;
      if (line)
        this.page.drawText(line, {
          x: MARGIN + indent,
          y: this.y,
          size,
          font,
          color: rgb(0, 0, 0),
        });
    }
  }
  gap(h: number) {
    this.y -= h;
  }
}

export async function buildReportPdf(input: ReportPdfInput): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  doc.setTitle(toPdfText(input.title));
  doc.setProducer('Rec Reports');
  doc.setCreator('Rec Reports');
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const w = new Writer(doc, font, bold);

  w.text(wrapText(input.title, bold, 16, WIDTH), bold, 16);
  w.gap(4);
  w.text(wrapText(input.subtitle, font, 9, WIDTH), font, 9);
  w.gap(8);

  for (const b of input.blocks) {
    if (b.kind === 'heading') {
      w.gap(8);
      w.room(LEADING * 3);
      w.text(wrapText(b.text, bold, 12, WIDTH), bold, 12);
      w.gap(2);
    } else if (b.kind === 'line') {
      const label = b.label ? `${b.label}: ` : '';
      const labelWidth = label ? bold.widthOfTextAtSize(toPdfText(label), BODY) : 0;
      const lines = wrapText(b.text, font, BODY, WIDTH - labelWidth);
      w.room(LEADING);
      w.y -= LEADING;
      if (label) w.page.drawText(toPdfText(label), { x: MARGIN, y: w.y, size: BODY, font: bold });
      if (lines[0]) w.page.drawText(lines[0], { x: MARGIN + labelWidth, y: w.y, size: BODY, font });
      w.text(lines.slice(1), font, BODY, labelWidth);
    } else if (b.kind === 'paragraph') {
      w.text(wrapText(b.text, font, BODY, WIDTH), font, BODY);
      w.gap(4);
    } else {
      w.text(wrapText(b.text, font, BODY - 1, WIDTH - 12), font, BODY - 1, 12);
      w.gap(2);
    }
  }

  if (input.photos.length > 0 || input.photosNote) {
    w.gap(8);
    w.room(LEADING * 3);
    w.text(['Photos'], bold, 12);
    if (input.photosNote) w.text(wrapText(input.photosNote, font, BODY, WIDTH), font, BODY);
    for (const [i, bytes] of input.photos.entries()) {
      let image;
      try {
        image = await doc.embedJpg(bytes);
      } catch {
        w.text([`Photo ${i + 1} could not be included.`], font, BODY);
        continue;
      }
      const scale = Math.min(WIDTH / image.width, PHOTO_MAX_H / image.height, 1);
      const width = image.width * scale;
      const height = image.height * scale;
      w.room(height + LEADING + 8);
      w.y -= LEADING;
      w.page.drawText(`Photo ${i + 1}`, { x: MARGIN, y: w.y, size: 9, font });
      w.y -= height + 4;
      w.page.drawImage(image, { x: MARGIN, y: w.y, width, height });
      w.gap(8);
    }
  }

  const pages = doc.getPages();
  const footer = toPdfText(input.footer);
  pages.forEach((p, i) => {
    const text = `${footer}   Page ${i + 1} of ${pages.length}`;
    p.drawText(text, { x: MARGIN, y: MARGIN - 24, size: 8, font, color: rgb(0.3, 0.3, 0.3) });
  });
  return doc.save();
}
