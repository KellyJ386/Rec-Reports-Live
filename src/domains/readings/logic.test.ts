import { describe, expect, it } from 'vitest';
import {
  STARTER_LABELS,
  checkValue,
  clockText,
  daysText,
  expectedSlots,
  isOutOfRange,
  localDateOf,
  localToInstantMs,
  noteRequired,
  parseNumber,
  parseTimesText,
  rangeText,
  roundTo,
  scheduleText,
  slotCovered,
  timesOfDay,
  valueText,
  type ScheduleFields,
} from './logic';
import { STARTER_KEYS } from './schemas';

const NY = 'America/New_York';
const hhmmUtc = (ms: number) => new Date(ms).toISOString().slice(11, 16);
const sched = (over: Partial<ScheduleFields>): ScheduleFields => ({
  schedule_kind: 'times',
  times: null,
  every_minutes: null,
  window_start: null,
  window_end: null,
  days_of_week: [1, 2, 3, 4, 5, 6, 7],
  ...over,
});

describe('values and ranges', () => {
  it('rounds half away from zero, like Postgres numeric round', () => {
    expect(roundTo(2.25, 1)).toBe(2.3);
    expect(roundTo(-2.25, 1)).toBe(-2.3);
    expect(roundTo(7.449, 1)).toBe(7.4);
    expect(roundTo(41.5, 0)).toBe(42);
  });

  it('is out of range only past a limit, and the limits are inside', () => {
    const r = { min: 1, max: 10 };
    expect(isOutOfRange(1, r)).toBe(false);
    expect(isOutOfRange(10, r)).toBe(false);
    expect(isOutOfRange(0.9, r)).toBe(true);
    expect(isOutOfRange(10.1, r)).toBe(true);
    expect(isOutOfRange(-50, { min: null, max: 0 })).toBe(false);
    expect(isOutOfRange(999, { min: null, max: null })).toBe(false);
  });

  it('needs a note for a value out of range after rounding to the decimals', () => {
    // 41.4 rounds to 41 with 0 decimals: in range, as the database stores it.
    expect(noteRequired(41.4, { min: null, max: 41, decimals: 0 })).toBe(false);
    expect(noteRequired(41.5, { min: null, max: 41, decimals: 0 })).toBe(true);
    expect(checkValue(7.85, { min: 7, max: 7.8, decimals: 1 })).toMatchObject({ outOfRange: true });
  });

  it('writes ranges and values in plain words', () => {
    expect(rangeText({ min: 1, max: 10 }, 'ppm', 1)).toBe('1.0 to 10.0 ppm');
    expect(rangeText({ min: null, max: 41 }, '°F')).toBe('41 °F or less');
    expect(rangeText({ min: 135, max: null }, '°F')).toBe('135 °F or more');
    expect(rangeText({ min: null, max: null }, null)).toBe('No range');
    expect(valueText(7.4, 2)).toBe('7.40');
  });

  it('reads numbers and times from form text', () => {
    expect(parseNumber('')).toBeNull();
    expect(parseNumber(' 7.4 ')).toBe(7.4);
    expect(parseNumber('7,4')).toBe(7.4); // a decimal comma
    expect(parseNumber('7.4.1')).toBeNaN();
    expect(parseNumber('abc')).toBeNaN();
    expect(parseTimesText('8:00, 14:00 20:00')).toEqual(['08:00', '14:00', '20:00']);
  });
});

describe('schedules', () => {
  it('describes a schedule', () => {
    expect(scheduleText(sched({ times: ['14:00:00', '08:00:00'] }))).toBe(
      '08:00, 14:00, Every day',
    );
    expect(
      scheduleText(
        sched({
          schedule_kind: 'every',
          every_minutes: 240,
          window_start: '08:00:00',
          window_end: '20:00:00',
          days_of_week: [1, 2, 3, 4, 5],
        }),
      ),
    ).toBe('Every 4 h, 08:00 to 20:00, Mon to Fri');
    expect(scheduleText(sched({ schedule_kind: 'none', days_of_week: null }))).toBe('No schedule');
    expect(daysText([6, 7])).toBe('Sat and Sun');
    expect(daysText([1, 3, 5])).toBe('Mon, Wed, Fri');
  });

  it('repeats from the first time up to and including the last', () => {
    expect(
      timesOfDay(
        sched({
          schedule_kind: 'every',
          every_minutes: 240,
          window_start: '08:00',
          window_end: '20:00',
        }),
      ),
    ).toEqual(['08:00', '12:00', '16:00', '20:00']);
    expect(
      timesOfDay(
        sched({
          schedule_kind: 'every',
          every_minutes: 180,
          window_start: '08:00',
          window_end: '20:00',
        }),
      ),
    ).toEqual(['08:00', '11:00', '14:00', '17:00', '20:00']);
  });

  it('reads clock-change days like Postgres (pgTAP 922 expects the same times)', () => {
    const spring = expectedSlots(
      sched({ times: ['01:30', '02:30', '03:30'], days_of_week: [7] }),
      NY,
      Date.parse('2026-03-08T05:00:00Z'),
      Date.parse('2026-03-09T04:00:00Z'),
    );
    expect(spring.map(hhmmUtc)).toEqual(['06:30', '07:30']);
    const fall = expectedSlots(
      sched({
        schedule_kind: 'every',
        every_minutes: 60,
        window_start: '00:00',
        window_end: '03:00',
        days_of_week: [7],
      }),
      NY,
      Date.parse('2026-11-01T04:00:00Z'),
      Date.parse('2026-11-02T05:00:00Z'),
    );
    expect(fall.map(hhmmUtc)).toEqual(['04:00', '06:00', '07:00', '08:00']);
    expect(localToInstantMs('2026-11-01', '01:30', NY)).toBe(Date.parse('2026-11-01T06:30:00Z'));
    expect(localToInstantMs('2026-03-08', '02:30', NY)).toBe(Date.parse('2026-03-08T07:30:00Z'));
    expect(localToInstantMs('2026-13-01', '01:30', NY)).toBeNull();
  });

  it('keeps to its weekdays and its range', () => {
    const week = expectedSlots(
      sched({ times: ['08:00'], days_of_week: [1] }),
      NY,
      Date.parse('2026-07-01T04:00:00Z'),
      Date.parse('2026-07-08T04:00:00Z'),
    );
    expect(week).toHaveLength(1);
    const all = expectedSlots(
      sched({
        schedule_kind: 'every',
        every_minutes: 15,
        window_start: '00:00',
        window_end: '23:45',
      }),
      NY,
      Date.parse('2026-07-01T04:00:00Z'),
      Date.parse('2026-07-02T04:00:00Z'),
    );
    expect(all).toHaveLength(96);
    expect(
      expectedSlots(sched({ schedule_kind: 'none', days_of_week: null }), NY, 0, 1e12),
    ).toEqual([]);
  });

  it('covers a slot with a reading within the grace time either side', () => {
    const slot = Date.parse('2026-07-01T12:00:00Z');
    expect(slotCovered(slot, 30, [slot - 30 * 60000])).toBe(true);
    expect(slotCovered(slot, 30, [slot + 30 * 60000])).toBe(true);
    expect(slotCovered(slot, 30, [slot + 31 * 60000])).toBe(false);
    expect(slotCovered(slot, 30, [])).toBe(false);
  });
});

describe('dates and labels', () => {
  it('gives the local date and clock time at the location', () => {
    expect(localDateOf(Date.parse('2026-06-11T02:30:00Z'), NY)).toBe('2026-06-10');
    expect(clockText('2026-06-11T02:30:00Z', NY)).toBe('10:30 PM');
    expect(clockText('nonsense', NY)).toBe('');
  });

  it('names every starter', () => {
    expect(Object.keys(STARTER_LABELS).sort()).toEqual([...STARTER_KEYS].sort());
  });
});
