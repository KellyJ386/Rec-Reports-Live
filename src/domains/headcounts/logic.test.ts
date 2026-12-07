import { describe, expect, it } from 'vitest';
import { countText, dayBoundsUtc, parseTimesText, timesLabel } from './logic';

describe('dayBoundsUtc', () => {
  it('is the local day of the location', () => {
    const now = Date.parse('2026-12-07T03:30:00Z'); // still Dec 6 in New York
    expect(dayBoundsUtc(now, 'America/New_York')).toEqual({
      start: '2026-12-06T05:00:00.000Z',
      end: '2026-12-07T05:00:00.000Z',
    });
  });
  it('handles a 23 hour day', () => {
    const b = dayBoundsUtc(Date.parse('2027-03-14T18:00:00Z'), 'America/New_York');
    expect(b && (Date.parse(b.end) - Date.parse(b.start)) / 3600000).toBe(23);
  });
});

describe('times text', () => {
  it('splits on commas, spaces and new lines; blank is any time', () => {
    expect(parseTimesText('09:00, 12:30\n15:00')).toEqual(['09:00', '12:30', '15:00']);
    expect(parseTimesText('  ')).toBeNull();
    expect(parseTimesText('9am')).toEqual(['9am']);
  });
  it('shows stored times as HH:MM in order', () => {
    expect(timesLabel(['12:30:00', '09:00:00'])).toBe('09:00, 12:30');
    expect(timesLabel(null)).toBe('Any time');
  });
  it('marks a count over capacity with its capacity', () => {
    expect(countText(120, 100, true)).toBe('120 (capacity 100)');
    expect(countText(50, 100, false)).toBe('50');
    expect(countText(50, null, false)).toBe('50');
  });
});
