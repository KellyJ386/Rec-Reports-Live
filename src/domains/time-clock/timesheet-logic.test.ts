import { describe, expect, it } from 'vitest';
import {
  KIOSK_COOKIE,
  decimalHours,
  geoBadges,
  kioskCookieOptions,
  kioskDoneText,
  kioskResultText,
  matchesSearch,
  minutesToHoursText,
  parseHoursToMinutes,
  periodLabel,
  personLabel,
  shortDate,
  timesheetStatusLabel,
  waitText,
} from './timesheet-logic';

describe('hours as text', () => {
  it('shows decimal hours with two places', () => {
    expect(decimalHours(450)).toBe('7.50');
    expect(decimalHours(0)).toBe('0.00');
    expect(decimalHours(100)).toBe('1.67');
    expect(decimalHours(-5)).toBe('0.00');
  });
  it('reads overtime hours typed in settings', () => {
    expect(parseHoursToMinutes('40')).toBe(2400);
    expect(parseHoursToMinutes('37.5')).toBe(2250);
    expect(parseHoursToMinutes('  ')).toBeNull();
    expect(parseHoursToMinutes('forty')).toBeNaN();
    expect(parseHoursToMinutes('-1')).toBeNaN();
    expect(minutesToHoursText(2400)).toBe('40');
    expect(minutesToHoursText(2250)).toBe('37.5');
    expect(minutesToHoursText(null)).toBe('');
  });
});

describe('pay period labels', () => {
  it('writes a period with the year once, or twice across New Year', () => {
    expect(shortDate('2026-12-06')).toBe('Dec 6');
    expect(periodLabel('2026-12-06', '2026-12-19')).toBe('Dec 6 to Dec 19, 2026');
    expect(periodLabel('2026-12-20', '2027-01-02')).toBe('Dec 20, 2026 to Jan 2, 2027');
    expect(shortDate('nope')).toBe('nope');
  });
  it('names a status in plain words', () => {
    expect(timesheetStatusLabel('approved')).toBe('Approved');
    expect(timesheetStatusLabel('confirmed')).toBe('Hours confirmed');
    expect(timesheetStatusLabel('weird')).toBe('Open');
  });
  it('names a person from the summary row', () => {
    expect(personLabel({ first_name: 'Ana', last_name: 'Diaz', preferred_name: 'Annie' })).toBe(
      'Annie Diaz',
    );
    expect(personLabel({ first_name: null, last_name: null, preferred_name: null })).toBe(
      'A team member',
    );
  });
});

describe('geo badges', () => {
  it('marks outside and kiosk punches', () => {
    expect(geoBadges({ clock_in_geo: 'inside' })).toEqual([]);
    expect(geoBadges({ clock_in_geo: 'outside' })).toEqual(['Outside']);
    expect(geoBadges({ off_site: true })).toEqual(['Outside']);
    expect(geoBadges({ clock_in_geo: 'kiosk', kiosk_name: 'Front desk' })).toEqual([
      'Kiosk: Front desk',
    ]);
    expect(geoBadges({ source: 'kiosk' })).toEqual(['Kiosk']);
  });
});

describe('kiosk texts', () => {
  const now = Date.parse('2026-06-10T12:00:00Z');
  it('says how long a lock lasts', () => {
    expect(waitText('2026-06-10T12:15:00Z', now)).toBe('15 minutes');
    expect(waitText('2026-06-10T12:00:20Z', now)).toBe('1 minute');
    expect(waitText('2026-06-10T13:00:00Z', now)).toBe('about 1 hour');
    expect(waitText(null, now)).toBe('a little while');
  });
  it('has a plain sentence for every result that is not ok', () => {
    expect(kioskResultText('ok', null, now)).toBe('');
    expect(kioskResultText('wrong_pin', null, now)).toMatch(/not right/);
    expect(kioskResultText('person_locked', '2026-06-10T12:15:00Z', now)).toMatch(/15 minutes/);
    expect(kioskResultText('pin_turned_off', null, now)).toMatch(/new one on your phone/);
    expect(kioskResultText('kiosk_locked', '2026-06-10T13:00:00Z', now)).toMatch(/kiosk is locked/);
  });
  it('confirms a punch', () => {
    expect(kioskDoneText('in', '9:02 AM')).toBe('Clocked in at 9:02 AM');
    expect(kioskDoneText('out', '5:30 PM', 450)).toBe('Clocked out at 5:30 PM. Worked 7 h 30 min.');
  });
  it('searches names by the start of each word', () => {
    expect(matchesSearch('Annie D.', 'an')).toBe(true);
    expect(matchesSearch('Annie D.', 'ann d')).toBe(true);
    expect(matchesSearch('Annie D.', 'nnie')).toBe(false);
    expect(matchesSearch('Annie D.', '')).toBe(true);
  });
});

describe('the kiosk cookie', () => {
  it('is httpOnly, SameSite=Strict, only under /kiosk, 400 days, Secure in production', () => {
    expect(KIOSK_COOKIE).toBe('rr_kiosk');
    expect(kioskCookieOptions(true)).toEqual({
      httpOnly: true,
      secure: true,
      sameSite: 'strict',
      path: '/kiosk',
      maxAge: 400 * 24 * 60 * 60,
    });
    expect(kioskCookieOptions(false).secure).toBe(false);
  });
});
