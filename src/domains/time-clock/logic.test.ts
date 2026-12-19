import { describe, expect, it } from 'vitest';
import {
  MY_TIME_DAYS,
  clockText,
  dayClockText,
  dayHeading,
  flagLabels,
  formatMinutes,
  localDateOf,
  myTimeRange,
  openLongerThan,
  workedMinutes,
} from './logic';

const NY = 'America/New_York';

describe('flagLabels', () => {
  it('names each flag in a fixed order, and nothing for a clean row', () => {
    const none = { late: false, early_out: false, missed_clock_out: false, unscheduled: false };
    expect(flagLabels(none)).toEqual([]);
    expect(
      flagLabels({
        late: true,
        early_out: true,
        no_show: true,
        missed_clock_out: true,
        unscheduled: true,
      }),
    ).toEqual(['No-show', 'Late', 'Left early', 'Did not clock out', 'Not on the schedule']);
    expect(flagLabels({ ...none, no_show: true, punched_elsewhere: true })).toEqual([
      'No-show',
      'Clocked in at another location then',
    ]);
    expect(flagLabels({ ...none, unscheduled: true, missed_clock_out: true })).toEqual([
      'Did not clock out',
      'Not on the schedule',
    ]);
  });
});

describe('workedMinutes', () => {
  it('is real time minus the break', () => {
    expect(workedMinutes('2026-06-10T13:05:00Z', '2026-06-10T20:55:00Z', 30)).toBe(440);
  });

  it('counts real time across a clock change (spring forward: 01:04 EST to 04:50 EDT is 2 h 46 min)', () => {
    expect(workedMinutes('2026-03-08T06:04:00Z', '2026-03-08T08:50:00Z', 0)).toBe(166);
  });

  it('is null for an open punch or bad times, and never below 0', () => {
    expect(workedMinutes('2026-06-10T13:05:00Z', null, 0)).toBeNull();
    expect(workedMinutes('nope', '2026-06-10T13:05:00Z', 0)).toBeNull();
    expect(workedMinutes('2026-06-10T13:05:00Z', '2026-06-10T13:00:00Z', 0)).toBeNull();
    expect(workedMinutes('2026-06-10T13:00:00Z', '2026-06-10T13:10:00Z', 60)).toBe(0);
  });
});

describe('formatMinutes', () => {
  it('reads as hours and minutes', () => {
    expect(formatMinutes(0)).toBe('0 min');
    expect(formatMinutes(45)).toBe('45 min');
    expect(formatMinutes(480)).toBe('8 h');
    expect(formatMinutes(445)).toBe('7 h 25 min');
  });
});

describe('local dates', () => {
  it('uses the location zone, not UTC', () => {
    // 2026-03-09 03:50Z is 23:50 EDT on March 8.
    expect(localDateOf(Date.parse('2026-03-09T03:50:00Z'), NY)).toBe('2026-03-08');
    expect(localDateOf(Date.parse('2026-03-09T04:30:00Z'), NY)).toBe('2026-03-09');
    expect(localDateOf(Number.NaN, NY)).toBeNull();
    expect(localDateOf(0, 'Not/AZone')).toBeNull();
  });

  it('"My time" is the last 14 local days, today included', () => {
    expect(MY_TIME_DAYS).toBe(14);
    expect(myTimeRange(Date.parse('2026-06-10T03:00:00Z'), NY)).toEqual({
      from: '2026-05-27',
      to: '2026-06-09',
    });
    expect(myTimeRange(Date.parse('2026-06-10T03:00:00Z'), 'Not/AZone')).toBeNull();
  });
});

describe('time text', () => {
  it('shows times in the zone given', () => {
    expect(clockText('2026-06-10T13:05:00Z', NY)).toBe('9:05 AM');
    expect(clockText(null, NY)).toBe('');
    expect(dayClockText('2026-06-10T13:05:00Z', NY)).toBe('Wed, Jun 10, 9:05 AM');
    expect(dayClockText('2026-06-10T13:05:00Z', 'America/Denver')).toBe('Wed, Jun 10, 7:05 AM');
    expect(dayHeading('2026-06-10')).toBe('Wed, Jun 10');
  });

  it('knows when a punch has been open too long', () => {
    const now = Date.parse('2026-06-11T06:00:00Z');
    expect(openLongerThan('2026-06-10T13:00:00Z', now, 16)).toBe(true);
    expect(openLongerThan('2026-06-10T15:00:00Z', now, 16)).toBe(false);
    expect(openLongerThan('nope', now, 16)).toBe(false);
  });
});
