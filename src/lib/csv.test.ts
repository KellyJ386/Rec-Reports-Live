import { describe, expect, it } from 'vitest';
import { CSV_BOM, csvCell, toCsv } from './csv';

describe('csvCell', () => {
  it('leaves plain text and numbers as they are', () => {
    expect(csvCell('Main Rink')).toBe('Main Rink');
    expect(csvCell(0)).toBe('0');
    expect(csvCell(12)).toBe('12');
  });

  it('writes null, undefined and non-finite numbers as blank (never 0)', () => {
    expect(csvCell(null)).toBe('');
    expect(csvCell(undefined)).toBe('');
    expect(csvCell(Number.NaN)).toBe('');
  });

  it('quotes commas, quotes and line breaks, doubling quotes', () => {
    expect(csvCell('North, East')).toBe('"North, East"');
    expect(csvCell('The "Big" Pool')).toBe('"The ""Big"" Pool"');
    expect(csvCell('a\nb')).toBe('"a\nb"');
    expect(csvCell('a\r\nb')).toBe('"a\r\nb"');
  });

  it('defuses formula injection with a leading single quote', () => {
    expect(csvCell('=HYPERLINK("x")')).toBe('"\'=HYPERLINK(""x"")"');
    expect(csvCell('+1')).toBe("'+1");
    expect(csvCell('-2')).toBe("'-2");
    expect(csvCell('@SUM(A1)')).toBe("'@SUM(A1)");
    expect(csvCell('\tcmd')).toBe("'\tcmd");
    expect(csvCell('\rcmd')).toBe('"\'\rcmd"');
    expect(csvCell('Rink = 1')).toBe('Rink = 1');
  });
});

describe('toCsv', () => {
  it('starts with a BOM and ends every line with CRLF', () => {
    const out = toCsv([
      ['Location', 'Count'],
      ['Ice, A', null],
    ]);
    expect(out.startsWith(CSV_BOM)).toBe(true);
    expect(out).toBe(`${CSV_BOM}Location,Count\r\n"Ice, A",\r\n`);
  });

  it('is just the BOM with no rows', () => {
    expect(toCsv([])).toBe(CSV_BOM);
  });
});
