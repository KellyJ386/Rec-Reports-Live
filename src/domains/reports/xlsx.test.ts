import { describe, expect, it } from 'vitest';
import ExcelJS from 'exceljs';
import { buildXlsx, sheetName, xlsxValue } from './xlsx';
import type { ExportColumn } from './logic';

const columns: ExportColumn[] = [
  { key: 'at', label: 'When', type: 'datetime' },
  { key: 'day', label: 'Day', type: 'date' },
  { key: 'title', label: 'Title', type: 'text' },
  { key: 'n', label: 'Count', type: 'number' },
  { key: 'ok', label: 'Done', type: 'boolean' },
];

describe('xlsxValue', () => {
  it('types each cell and guards formula-like text', () => {
    expect(xlsxValue(columns[0]!, '2026-11-03T19:05:00Z', 'America/New_York')).toEqual(
      new Date(Date.UTC(2026, 10, 3, 14, 5)),
    );
    expect(xlsxValue(columns[1]!, '2026-11-03', 'UTC')).toEqual(new Date(Date.UTC(2026, 10, 3)));
    expect(xlsxValue(columns[2]!, '=1+1', 'UTC')).toBe("'=1+1");
    expect(xlsxValue(columns[3]!, 4.5, 'UTC')).toBe(4.5);
    expect(xlsxValue(columns[4]!, false, 'UTC')).toBe(false);
    expect(xlsxValue(columns[2]!, null, 'UTC')).toBeNull();
  });
  it('makes a valid sheet name', () => {
    expect(sheetName('Work orders: A1/B?')).toBe('Work orders  A1 B');
    expect(sheetName('')).toBe('Report');
  });
});

describe('buildXlsx', () => {
  it('writes a workbook with typed cells and no formulas', async () => {
    const bytes = await buildXlsx({
      sheetName: 'Checklists',
      columns,
      timeZone: 'UTC',
      rows: [{ at: '2026-11-03T19:05:00Z', day: '2026-11-03', title: '=cmd|x', n: 3, ok: true }],
      note: 'Only the newest 1 rows are in this file.',
    });
    const book = new ExcelJS.Workbook();
    await book.xlsx.load(
      bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer,
    );
    const sheet = book.getWorksheet('Checklists')!;
    expect(sheet.getRow(1).getCell(1).value).toBe('When');
    const row = sheet.getRow(2);
    expect(row.getCell(1).value).toEqual(new Date(Date.UTC(2026, 10, 3, 19, 5)));
    expect(row.getCell(3).value).toBe("'=cmd|x");
    expect(row.getCell(4).value).toBe(3);
    expect(row.getCell(5).value).toBe(true);
    sheet.eachRow((r) =>
      r.eachCell((cell) => expect(cell.type).not.toBe(ExcelJS.ValueType.Formula)),
    );
    expect(sheet.getRow(4).getCell(1).value).toBe('Only the newest 1 rows are in this file.');
  });
});
