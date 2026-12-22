// CSV export (slice 7d). RFC 4180: fields separated by commas, CRLF line ends, a field quoted when
// it holds a comma, a quote, CR or LF, with quotes doubled. A UTF-8 byte order mark first, so Excel
// reads accents right. Formula-injection guard: a text cell that starts with = + - @, a tab or a
// CR gets a leading apostrophe, so a spreadsheet shows it as text and never runs it. Numbers are
// written as numbers (a negative number is not text and is left alone).
import { cellText, type ExportColumn } from './logic';
import type { ExportRow } from './schemas';

const FORMULA_START = /^[=+\-@\t\r]/;

/** Text that a spreadsheet could read as a formula gets a leading apostrophe. */
export function guardFormula(text: string): string {
  return FORMULA_START.test(text) ? `'${text}` : text;
}

/** One RFC 4180 field. */
export function csvField(text: string): string {
  return /[",\r\n]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
}

export type CsvInput = {
  columns: readonly ExportColumn[];
  rows: readonly ExportRow[];
  timeZone: string;
  /** A last line when the file was cut (see truncatedNote). */
  note?: string | null;
};

export function buildCsv(input: CsvInput): string {
  const lines: string[] = [input.columns.map((col) => csvField(guardFormula(col.label))).join(',')];
  for (const row of input.rows) {
    lines.push(
      input.columns
        .map((col) => {
          const value = row[col.key];
          const text = cellText(col, value, input.timeZone);
          const safe =
            col.type === 'number' && typeof value === 'number' ? text : guardFormula(text);
          return csvField(safe);
        })
        .join(','),
    );
  }
  if (input.note) lines.push(csvField(guardFormula(input.note)));
  return `\uFEFF${lines.join('\r\n')}\r\n`;
}
