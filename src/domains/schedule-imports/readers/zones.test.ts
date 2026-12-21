import { describe, expect, it } from 'vitest';

import { isValidTimeZone, resolveTimeZone, wallToUtcMs } from './zones';

describe('resolveTimeZone', () => {
  it('accepts IANA names, case-insensitively, and the Mozilla path form', () => {
    expect(resolveTimeZone('America/New_York', 'UTC')).toEqual({
      timeZone: 'America/New_York',
      fallbackUsed: false,
    });
    expect(resolveTimeZone('america/chicago', 'UTC').fallbackUsed).toBe(false);
    expect(resolveTimeZone('/mozilla.org/20050126_1/America/Denver', 'UTC')).toEqual({
      timeZone: 'America/Denver',
      fallbackUsed: false,
    });
  });

  it('maps common Windows and Outlook display names', () => {
    expect(resolveTimeZone('Eastern Standard Time', 'UTC').timeZone).toBe('America/New_York');
    expect(resolveTimeZone('Central Standard Time', 'UTC').timeZone).toBe('America/Chicago');
    expect(resolveTimeZone('(UTC-08:00) Pacific Time (US & Canada)', 'UTC').timeZone).toBe(
      'America/Los_Angeles',
    );
  });

  it('does NOT guess from a substring (Central America is not Chicago)', () => {
    expect(resolveTimeZone('Central America Standard Time', 'America/Toronto')).toEqual({
      timeZone: 'America/Toronto',
      fallbackUsed: true,
    });
  });

  it('falls back, flagged, for unknown names; no TZID is not a fallback', () => {
    expect(resolveTimeZone('Rink Standard Time', 'America/Toronto')).toEqual({
      timeZone: 'America/Toronto',
      fallbackUsed: true,
    });
    expect(resolveTimeZone(undefined, 'America/Toronto')).toEqual({
      timeZone: 'America/Toronto',
      fallbackUsed: false,
    });
  });
});

describe('wallToUtcMs', () => {
  it('converts wall clock to UTC with the right offset on both sides of DST', () => {
    expect(new Date(wallToUtcMs(2027, 3, 13, 12, 0, 0, 'America/New_York')!).toISOString()).toBe(
      '2027-03-13T17:00:00.000Z',
    );
    expect(new Date(wallToUtcMs(2027, 3, 15, 12, 0, 0, 'America/New_York')!).toISOString()).toBe(
      '2027-03-15T16:00:00.000Z',
    );
  });

  it('rejects dates that do not exist instead of rolling them over', () => {
    expect(wallToUtcMs(2027, 2, 30, 10, 0, 0, 'America/New_York')).toBeNull();
    expect(wallToUtcMs(2027, 13, 1, 10, 0, 0, 'America/New_York')).toBeNull();
  });

  it('converts a summer wall time in a non-Eastern zone', () => {
    const ms = wallToUtcMs(2027, 7, 4, 10, 30, 0, 'America/Chicago');
    expect(new Date(ms!).toISOString()).toBe('2027-07-04T15:30:00.000Z');
  });

  it('isValidTimeZone', () => {
    expect(isValidTimeZone('America/New_York')).toBe(true);
    expect(isValidTimeZone('Mars/Olympus')).toBe(false);
    expect(isValidTimeZone(null)).toBe(false);
    expect(isValidTimeZone('')).toBe(false);
  });
});
