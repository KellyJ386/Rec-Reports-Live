import { describe, expect, it } from 'vitest';
import {
  EXPORT_COLUMNS,
  EXPORT_LEVEL,
  REPORT_MODULE,
  atAGlanceLines,
  cellText,
  defaultRange,
  exportFilename,
  localDate,
  localDateTime,
  rangeText,
  bucketDays,
  shiftDate,
  reportEmailBody,
  reportEmailSubject,
  reportsLink,
  slugText,
} from './logic';
import { REPORT_KEYS } from './schemas';

describe('dates', () => {
  it('defaults to the last 30 days, today included', () => {
    expect(defaultRange('2026-12-20')).toEqual({ from: '2026-11-21', to: '2026-12-20' });
  });
  it('reads the local date of an instant', () => {
    expect(localDate(Date.parse('2026-12-21T03:00:00Z'), 'America/New_York')).toBe('2026-12-20');
  });
  it('writes a range in plain words', () => {
    expect(rangeText('2026-12-14', '2026-12-20')).toBe('Dec 14 to 20, 2026');
    expect(rangeText('2026-11-30', '2026-12-06')).toBe('Nov 30 to Dec 6, 2026');
    expect(rangeText('2026-12-28', '2027-01-03')).toBe('Dec 28, 2026 to Jan 3, 2027');
    expect(rangeText('2026-12-14', '2026-12-14')).toBe('Dec 14, 2026');
  });
  it('shows times in the location zone', () => {
    expect(localDateTime('2026-11-03T19:05:00Z', 'America/New_York')).toBe('2026-11-03 14:05');
    expect(localDateTime('nope', 'America/New_York')).toBe('');
  });
});

describe('report emails', () => {
  it('builds the subject', () => {
    expect(reportEmailSubject('week', 'A1 Arena', '2026-12-14', '2026-12-20')).toBe(
      'Weekly report for A1 Arena: Dec 14 to 20, 2026',
    );
    expect(reportEmailSubject('year', ' ', '2026-01-01', '2026-12-31')).toBe(
      'Year-end report for your location: Jan 1 to Dec 31, 2026',
    );
  });

  it('lists only the reports the person may see and that are on', () => {
    const summary = {
      checklists: { on_time: 40, late: 2, missed: 1, on_the_spot: 3 },
      accidents: { total: 2 },
      bookings: { total: 12, hours: 30.25 },
      time_clock: { punches: 1, hours: 7.5 },
    };
    expect(atAGlanceLines(summary, ['checklists', 'bookings', 'time_clock', 'tasks'])).toEqual([
      'Checklists: 40 on time, 2 late, 1 missed',
      'Bookings: 12, 30.3 h',
      'Time clock: 1 punch, 7.5 h',
    ]);
    expect(atAGlanceLines(summary, [])).toEqual([]);
  });

  it('keeps the body within 500 characters', () => {
    const body = reportEmailBody(
      Array.from({ length: 40 }, (_, i) => `Line ${i} ${'x'.repeat(60)}`),
    );
    expect(body.length).toBeLessThanOrEqual(500);
    expect(body.startsWith('At a glance:\n- Line 0')).toBe(true);
    expect(reportEmailBody([])).toBe('At a glance:\n- Nothing to show for this period.');
  });

  it('links to the reports screen with the dates', () => {
    expect(reportsLink('loc-1', '2026-12-14', '2026-12-20')).toBe(
      '/app/reports?location=loc-1&from=2026-12-14&to=2026-12-20',
    );
  });
});

describe('export files', () => {
  it('makes a slug-safe file name of the module, place and dates only', () => {
    expect(
      exportFilename('work_orders', 'Rink A1 / "Main" Arena', '2026-11-01', '2026-11-30', 'csv'),
    ).toBe('work-orders-rink-a1-main-arena-2026-11-01-to-2026-11-30.csv');
    expect(slugText('Patinoire Élan')).toBe('patinoire-elan');
    expect(slugText('../..')).toBe('location');
    expect(slugText('a'.repeat(80)).length).toBe(40);
  });

  it('has columns, a module and a level for every report', () => {
    for (const key of REPORT_KEYS) {
      expect(EXPORT_COLUMNS[key].length).toBeGreaterThan(0);
      expect(REPORT_MODULE[key]).toBeTruthy();
      expect(['view', 'admin']).toContain(EXPORT_LEVEL[key]);
    }
    expect(EXPORT_LEVEL.accidents).toBe('admin');
    expect(EXPORT_LEVEL.time_clock).toBe('admin');
  });

  it('never has a column for free text the rules keep out', () => {
    const keys = Object.values(EXPORT_COLUMNS)
      .flat()
      .map((c) => c.key);
    for (const banned of [
      'description',
      'note',
      'notes',
      'summary',
      'contact_name',
      'contact_note',
      'reason',
      'body',
      'injury',
    ]) {
      expect(keys).not.toContain(banned);
    }
    expect(EXPORT_COLUMNS.accidents.map((c) => c.key)).not.toContain('type');
  });

  it('writes cells as plain text', () => {
    const [due, , , result] = EXPORT_COLUMNS.checklists;
    expect(cellText(due!, '2026-11-03T19:05:00Z', 'America/New_York')).toBe('2026-11-03 14:05');
    expect(cellText(result!, 'on_the_spot', 'UTC')).toBe('On the spot');
    expect(cellText({ key: 'x', label: 'X', type: 'boolean' }, true, 'UTC')).toBe('Yes');
    expect(cellText({ key: 'x', label: 'X', type: 'text' }, null, 'UTC')).toBe('');
  });
});

describe('bucketDays', () => {
  const days = (n: number) =>
    Array.from({ length: n }, (_, i) => ({ day: shiftDate('2026-11-01', i), a: 1, peak: i }));
  it('keeps days up to 62', () => {
    const b = bucketDays(days(30), ['a', 'peak'], ['peak']);
    expect(b).toHaveLength(30);
    expect(b[0]).toEqual({
      label: 'Nov 1',
      from: '2026-11-01',
      to: '2026-11-01',
      values: { a: 1, peak: 0 },
    });
  });
  it('groups longer ranges by week from Monday, summing and keeping peaks', () => {
    const b = bucketDays(days(70), ['a', 'peak'], ['peak']);
    // Nov 1 2026 is a Sunday: a one-day first week, then Mon Nov 2 to Sun Nov 8.
    expect(b[0]).toMatchObject({ from: '2026-11-01', to: '2026-11-01', values: { a: 1, peak: 0 } });
    expect(b[1]).toMatchObject({
      from: '2026-11-02',
      to: '2026-11-08',
      label: 'Nov 2 to Nov 8',
      values: { a: 7, peak: 7 },
    });
    expect(b.reduce((s, x) => s + x.values.a, 0)).toBe(70);
  });
});
