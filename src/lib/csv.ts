// CSV for downloads. Pure, so it is unit tested.
// - UTF-8 with a byte order mark, so Excel opens accented names correctly.
// - RFC 4180 quoting: a cell with a comma, a double quote, CR or LF is quoted, quotes doubled.
// - Lines end in CRLF.
// - Formula injection: a text cell that starts with = + - @, a tab or CR gets a leading single
//   quote, so a spreadsheet shows it as text and never runs it. Numbers are written as numbers.
// - null and undefined are blank cells (never 0).

export type CsvValue = string | number | null | undefined;

export const CSV_BOM = '\uFEFF';

const FORMULA_START = /^[=+\-@\t\r]/;

export function csvCell(value: CsvValue): string {
  if (value === null || value === undefined) return '';
  if (typeof value === 'number') return Number.isFinite(value) ? String(value) : '';
  const text = FORMULA_START.test(value) ? `'${value}` : value;
  return /[",\r\n]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
}

/** The whole file: BOM, then one CRLF-ended line per row. */
export function toCsv(rows: readonly (readonly CsvValue[])[]): string {
  return CSV_BOM + rows.map((r) => r.map(csvCell).join(',') + '\r\n').join('');
}
