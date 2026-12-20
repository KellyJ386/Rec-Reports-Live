// Excel export (slice 7d) with exceljs. Typed cells: numbers as numbers, yes/no as booleans, times
// as dates in the location's local time (Excel has no zones), days as dates. Never a formula: every
// cell value is a plain string, number, boolean or date, and text that starts like a formula gets
// the same leading apostrophe as the CSV.
import ExcelJS from 'exceljs';
import { guardFormula } from './csv';
import { cellText, localDateTime, type ExportColumn } from './logic';
import type { ExportRow } from './schemas';

export type XlsxInput = {
  sheetName: string;
  columns: readonly ExportColumn[];
  rows: readonly ExportRow[];
  timeZone: string;
  note?: string | null;
};

/** "2026-11-03 14:05" (local) as a Date whose UTC fields are that wall-clock time. */
function wallClock(local: string): Date | null {
  const m = /^(\d{4})-(\d{2})-(\d{2})(?: (\d{2}):(\d{2}))?$/.exec(local);
  if (!m) return null;
  return new Date(Date.UTC(+m[1]!, +m[2]! - 1, +m[3]!, +(m[4] ?? 0), +(m[5] ?? 0)));
}

export type XlsxCell = string | number | boolean | Date | null;

/** The typed value of one cell. */
export function xlsxValue(
  col: ExportColumn,
  value: ExportRow[string] | undefined,
  timeZone: string,
): XlsxCell {
  if (value === null || value === undefined) return null;
  switch (col.type) {
    case 'number':
      return typeof value === 'number' ? value : guardFormula(String(value));
    case 'boolean':
      return typeof value === 'boolean' ? value : null;
    case 'datetime':
      return typeof value === 'string' ? wallClock(localDateTime(value, timeZone)) : null;
    case 'date':
      return typeof value === 'string' ? wallClock(value) : null;
    default:
      return guardFormula(cellText(col, value, timeZone));
  }
}

/** A sheet name Excel accepts: no []:*?/\ and at most 31 characters. */
export function sheetName(text: string): string {
  const clean = text
    .replace(/[[\]:*?/\\]/g, ' ')
    .trim()
    .slice(0, 31);
  return clean === '' ? 'Report' : clean;
}

export async function buildXlsx(input: XlsxInput): Promise<Uint8Array> {
  const book = new ExcelJS.Workbook();
  book.creator = 'Rec Reports';
  const sheet = book.addWorksheet(sheetName(input.sheetName));
  sheet.columns = input.columns.map((col) => ({
    header: guardFormula(col.label),
    key: col.key,
    width: col.type === 'datetime' ? 18 : col.type === 'text' ? 24 : 12,
    style:
      col.type === 'datetime'
        ? { numFmt: 'yyyy-mm-dd hh:mm' }
        : col.type === 'date'
          ? { numFmt: 'yyyy-mm-dd' }
          : {},
  }));
  sheet.getRow(1).font = { bold: true };
  for (const row of input.rows) {
    sheet.addRow(input.columns.map((col) => xlsxValue(col, row[col.key], input.timeZone)));
  }
  if (input.note) {
    sheet.addRow([]);
    sheet.addRow([guardFormula(input.note)]);
  }
  const buffer = await book.xlsx.writeBuffer();
  return new Uint8Array(buffer as ArrayBuffer);
}
