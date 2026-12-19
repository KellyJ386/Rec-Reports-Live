import { describe, expect, it } from 'vitest';
import { readPunchTimes } from './form';

describe('readPunchTimes', () => {
  it('reads local times in the location zone', () => {
    expect(readPunchTimes('2026-06-10T09:05', '2026-06-10T17:00', 'America/New_York')).toEqual({
      ok: true,
      clockInAt: '2026-06-10T13:05:00.000Z',
      clockOutAt: '2026-06-10T21:00:00.000Z',
    });
    expect(readPunchTimes('2026-06-10T09:05', '2026-06-10T17:00', 'America/Denver')).toMatchObject({
      clockInAt: '2026-06-10T15:05:00.000Z',
    });
  });

  it('a blank clock-out leaves the punch open', () => {
    expect(readPunchTimes('2026-06-10T09:05', ' ', 'America/New_York')).toEqual({
      ok: true,
      clockInAt: '2026-06-10T13:05:00.000Z',
      clockOutAt: null,
    });
  });

  it('refuses a missing or bad time with its own sentence', () => {
    expect(readPunchTimes('', '', 'America/New_York')).toEqual({
      ok: false,
      message: 'Enter the clock-in time.',
    });
    expect(readPunchTimes('2026-02-30T09:00', '', 'America/New_York')).toEqual({
      ok: false,
      message: 'The clock-in time is not valid.',
    });
    expect(readPunchTimes('2026-06-10T09:00', 'later', 'America/New_York')).toEqual({
      ok: false,
      message: 'The clock-out time is not valid.',
    });
  });
});
