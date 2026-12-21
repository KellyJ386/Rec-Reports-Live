import { createHash } from 'node:crypto';
import { describe, expect, it } from 'vitest';

import { IMPORT_LIMITS, ImportReadError, STABLE_OCCURRENCE_ANCHOR } from '../types';
import { csvRowUid, parseCsv, parseCsvRecords, parseCsvTime } from './csv';

const NY = 'America/New_York';
const opts = {
  timeZone: NY,
  windowStart: new Date('2027-03-01T00:00:00Z'),
  windowEnd: new Date('2027-04-01T00:00:00Z'),
};

describe('parseCsvRecords (RFC 4180)', () => {
  it('reads quotes, escaped quotes, commas and line breaks inside quotes, CRLF, and a BOM', () => {
    const r = parseCsvRecords('\ufeffa,b,c\r\n"x, y","say ""hi""","two\nlines"\r\n');
    expect(r.map((x) => x.fields)).toEqual([
      ['a', 'b', 'c'],
      ['x, y', 'say "hi"', 'two\nlines'],
    ]);
  });
  it('handles LF and CR line ends, a missing final newline, and empty fields', () => {
    expect(parseCsvRecords('a,b\n1,\n,2').map((x) => x.fields)).toEqual([
      ['a', 'b'],
      ['1', ''],
      ['', '2'],
    ]);
    expect(parseCsvRecords('a\r1\r2').map((x) => x.fields)).toEqual([['a'], ['1'], ['2']]);
  });
  it('numbers records by their first line, counting breaks inside quotes', () => {
    const r = parseCsvRecords('h\n"a\nb"\nc');
    expect(r.map((x) => x.line)).toEqual([1, 2, 4]);
  });
  it('refuses a quote that never closes, without echoing the text', () => {
    try {
      parseCsvRecords('a,b\n"oops,1');
      expect.unreachable();
    } catch (e) {
      expect(e).toBeInstanceOf(ImportReadError);
      expect((e as ImportReadError).code).toBe('malformed');
      expect((e as Error).message).not.toMatch(/oops/);
    }
  });
});

describe('parseCsvTime', () => {
  it('reads ISO with an offset as that instant', () => {
    expect(new Date(parseCsvTime('2027-03-05T18:00:00-05:00', NY)!).toISOString()).toBe(
      '2027-03-05T23:00:00.000Z',
    );
    expect(new Date(parseCsvTime('2027-03-05T18:00Z', NY)!).toISOString()).toBe(
      '2027-03-05T18:00:00.000Z',
    );
    expect(new Date(parseCsvTime('2027-03-05 18:00:00+0530', NY)!).toISOString()).toBe(
      '2027-03-05T12:30:00.000Z',
    );
  });
  it('reads local times in the location zone, on both sides of a clock change', () => {
    expect(new Date(parseCsvTime('2027-03-13 12:00', NY)!).toISOString()).toBe(
      '2027-03-13T17:00:00.000Z',
    );
    expect(new Date(parseCsvTime('2027-03-15 12:00', NY)!).toISOString()).toBe(
      '2027-03-15T16:00:00.000Z',
    );
    expect(new Date(parseCsvTime('2027-03-15T12:00:30', NY)!).toISOString()).toBe(
      '2027-03-15T16:00:30.000Z',
    );
  });
  it('reads MM/DD/YYYY h:mm AM/PM, including 12 AM and 12 PM', () => {
    const t = (s: string) => new Date(parseCsvTime(s, NY)!).toISOString();
    expect(t('3/5/2027 6:00 PM')).toBe('2027-03-05T23:00:00.000Z');
    expect(t('03/05/2027 12:00 AM')).toBe('2027-03-05T05:00:00.000Z');
    expect(t('03/05/2027 12:30 pm')).toBe('2027-03-05T17:30:00.000Z');
    expect(t('03/05/2027 18:00')).toBe('2027-03-05T23:00:00.000Z');
  });
  it('refuses what it cannot read', () => {
    for (const bad of [
      '',
      'tomorrow',
      '2027-03-05',
      '2027-02-30 10:00',
      '2027-03-05 25:00',
      '13/05/2027 6:00 PM',
      '3/5/2027 13:00 PM',
      '3/5/2027 0:30 AM',
      '2027-03-05T10:00+99:00',
    ]) {
      expect(parseCsvTime(bad, NY), bad).toBeNull();
    }
  });
});

const CSV = [
  'ID,Title,Start,End,Location',
  'a1,Public Skate,2027-03-05 18:00,2027-03-05 19:30,Main Rink',
  ',Learn to Skate,03/06/2027 9:00 AM,03/06/2027 10:00 AM,Rink B',
  'a3,"Hockey, Adult",2027-03-07T20:00:00-05:00,2027-03-07T21:00:00-05:00,',
  'a4,Outside the window,2027-06-01 10:00,2027-06-01 11:00,Main Rink',
].join('\r\n');

describe('parseCsv', () => {
  const r = parseCsv(CSV, opts);

  it('reads rows in the window, sorted, with the same output shape as the other readers', () => {
    expect(r.complete).toBe(true);
    expect(r.itemCount).toBe(4);
    expect(
      r.events.map((e) => [e.uid.startsWith('csv-') ? 'hash' : e.uid, e.title, e.place]),
    ).toEqual([
      ['a1', 'Public Skate', 'Main Rink'],
      ['hash', 'Learn to Skate', 'Rink B'],
      ['a3', 'Hockey, Adult', ''],
    ]);
    expect(r.events[0]).toEqual({
      uid: 'a1',
      occurrenceStart: STABLE_OCCURRENCE_ANCHOR,
      start: '2027-03-05T23:00:00.000Z',
      end: '2027-03-06T00:30:00.000Z',
      title: 'Public Skate',
      place: 'Main Rink',
      allDay: false,
    });
  });

  it('keys a row with no id by sha256(title|start|location), first 32 hex, and keeps its start as occurrenceStart', () => {
    const e = r.events[1]!;
    const expected = createHash('sha256')
      .update('Learn to Skate|03/06/2027 9:00 AM|Rink B')
      .digest('hex')
      .slice(0, 32);
    expect(e.uid).toBe(`csv-${expected}`);
    expect(e.uid).toBe(csvRowUid('Learn to Skate', '03/06/2027 9:00 AM', 'Rink B'));
    expect(e.occurrenceStart).toBe(e.start);
    // the same row again gives the same key
    expect(parseCsv(CSV, opts).events[1]!.uid).toBe(e.uid);
  });

  it('accepts other header names, any case, and column order', () => {
    const x = parseCsv(
      'End,START,Event,Resource\n2027-03-05 11:00,2027-03-05 10:00,Clinic,Rink C',
      opts,
    );
    expect(x.events.map((e) => [e.title, e.place, e.start])).toEqual([
      ['Clinic', 'Rink C', '2027-03-05T15:00:00.000Z'],
    ]);
    const y = parseCsv('name,facility,start,end\nCamp,Gym,2027-03-05 10:00,2027-03-05 11:00', opts);
    expect(y.events[0]).toMatchObject({ title: 'Camp', place: 'Gym' });
  });

  it('titles an empty title "Imported booking" and cleans text', () => {
    const x = parseCsv(
      `title,start,end,location\n,2027-03-05 10:00,2027-03-05 11:00,"  Rink\u202e  A "`,
      opts,
    );
    expect(x.events[0]).toMatchObject({ title: 'Imported booking', place: 'Rink A' });
  });

  it('puts bad rows in skipped with a reason and the line, and does not stop', () => {
    const x = parseCsv(
      [
        'id,title,start,end,location',
        'ok,Fine,2027-03-05 10:00,2027-03-05 11:00,A',
        'b1,No start,,2027-03-05 11:00,A',
        'b2,Bad start,someday,2027-03-05 11:00,A',
        'b3,Bad end,2027-03-05 10:00,never,A',
        'b4,Backwards,2027-03-05 12:00,2027-03-05 11:00,A',
        'b5,Too long,2027-03-05 10:00,2027-03-06 10:01,A',
        'b6,Too many,2027-03-05 10:00,2027-03-05 11:00,A,extra',
        'ok,Dup,2027-03-05 10:00,2027-03-05 11:00,A',
        '',
        ',,,,',
      ].join('\n'),
      opts,
    );
    expect(x.events.map((e) => e.uid)).toEqual(['ok']);
    expect(x.skippedCounts).toEqual({
      missing_start: 1,
      invalid_time: 2,
      non_positive_duration: 1,
      too_long: 1,
      bad_row: 1,
      duplicate: 1,
    });
    expect(x.skipped.find((s) => s.uid === 'b2')).toMatchObject({
      reason: 'invalid_time',
      line: 4,
    });
    // rows with an id that could not be read are reported, so their bookings are not cancelled
    expect(x.unreadableUids.sort()).toEqual(['b1', 'b2', 'b3', 'b6']);
    expect(x.complete).toBe(true);
  });

  it('an unreadable row with no id makes the read incomplete, with a warning', () => {
    const x = parseCsv(
      'title,start,end\nA,soon,2027-03-05 11:00\nB,2027-03-05 10:00,2027-03-05 11:00',
      opts,
    );
    expect(x.events).toHaveLength(1);
    expect(x.complete).toBe(false);
    expect(x.warnings[0]).toMatch(/nothing was removed/);
  });

  it('reads at most 5,000 rows, then says the read is incomplete', () => {
    const rows = Array.from(
      { length: IMPORT_LIMITS.maxCsvRows + 3 },
      (_, i) => `r${i},T,2027-03-05 10:00,2027-03-05 11:00,A`,
    );
    const x = parseCsv(['id,title,start,end,location', ...rows].join('\n'), opts);
    expect(x.itemCount).toBe(IMPORT_LIMITS.maxCsvRows);
    expect(x.events).toHaveLength(IMPORT_LIMITS.maxCsvRows);
    expect(x.complete).toBe(false);
  });

  it('refuses a file without start and end columns, an empty file, and a bad zone', () => {
    for (const bad of ['title,when\nA,B', '']) {
      try {
        parseCsv(bad, opts);
        expect.unreachable();
      } catch (e) {
        expect((e as ImportReadError).code).toBe('bad_file');
      }
    }
    expect(() => parseCsv(CSV, { ...opts, timeZone: 'Mars/Olympus' })).toThrowError(
      ImportReadError,
    );
  });

  it('a header-only file is complete with no events', () => {
    const x = parseCsv('title,start,end\n', opts);
    expect(x.events).toEqual([]);
    expect(x.complete).toBe(true);
  });

  it('applies the window as [start, end)', () => {
    const x = parseCsv(
      'id,title,start,end\na,A,2027-03-01T00:00:00Z,2027-03-01T01:00:00Z\nb,B,2027-04-01T00:00:00Z,2027-04-01T01:00:00Z',
      opts,
    );
    expect(x.events.map((e) => e.uid)).toEqual(['a']);
  });
});
