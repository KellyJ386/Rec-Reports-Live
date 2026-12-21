import { describe, expect, it } from 'vitest';
import { buildCsv, csvField, guardFormula } from './csv';
import type { ExportColumn } from './logic';

const columns: ExportColumn[] = [
  { key: 'at', label: 'When', type: 'datetime' },
  { key: 'title', label: 'Title', type: 'text' },
  { key: 'n', label: 'Count', type: 'number' },
  { key: 'ok', label: 'Done', type: 'boolean' },
];

describe('formula-injection guard', () => {
  it.each(['=SUM(A1)', '+1', '-2+3', '@cmd', '\tx', '\rx'])('guards %j', (text) => {
    expect(guardFormula(text)).toBe(`'${text}`);
  });
  it('leaves other text alone', () => {
    expect(guardFormula('Ice resurface')).toBe('Ice resurface');
    expect(guardFormula('')).toBe('');
  });
});

describe('RFC 4180 fields', () => {
  it('quotes commas, quotes and line breaks', () => {
    expect(csvField('a,b')).toBe('"a,b"');
    expect(csvField('say "hi"')).toBe('"say ""hi"""');
    expect(csvField('two\nlines')).toBe('"two\nlines"');
    expect(csvField('plain')).toBe('plain');
  });
});

describe('buildCsv', () => {
  it('writes a BOM, a header, CRLF rows, local times and a guarded title', () => {
    const csv = buildCsv({
      columns,
      timeZone: 'America/New_York',
      rows: [
        { at: '2026-11-03T19:05:00Z', title: '=HYPERLINK("x")', n: -4, ok: true },
        { at: null, title: 'Zamboni, north', n: 2, ok: false },
      ],
      note: 'Only the newest 2 rows are in this file.',
    });
    expect(csv.startsWith('\uFEFFWhen,Title,Count,Done\r\n')).toBe(true);
    const lines = csv.slice(1).split('\r\n');
    expect(lines[1]).toBe(`2026-11-03 14:05,"'=HYPERLINK(""x"")",-4,Yes`);
    expect(lines[2]).toBe(',"Zamboni, north",2,No');
    expect(lines[3]).toBe('Only the newest 2 rows are in this file.');
    expect(csv.endsWith('\r\n')).toBe(true);
  });

  it('guards a number column that holds text', () => {
    const csv = buildCsv({
      columns,
      timeZone: 'UTC',
      rows: [{ at: null, title: 'x', n: '-1+1', ok: null }],
    });
    expect(csv).toContain(`,'-1+1,`);
  });
});
