import { describe, expect, it } from 'vitest';
import { daysBetween, expiresLabel, expiresPhrase, expiryTone } from './expiry-text';

describe('expiry text', () => {
  it('says the days in plain words', () => {
    expect(expiresPhrase(0)).toBe('expires today');
    expect(expiresPhrase(1)).toBe('expires tomorrow');
    expect(expiresPhrase(7)).toBe('expires in 7 days');
    expect(expiresPhrase(30)).toBe('expires in 30 days');
    expect(expiresPhrase(-1)).toBe('expired yesterday');
    expect(expiresPhrase(-4)).toBe('expired 4 days ago');
    expect(expiresPhrase(Number.NaN)).toBe('expires');
    expect(expiresLabel(7)).toBe('Expires in 7 days');
  });

  it('counts whole days between two dates', () => {
    expect(daysBetween('2026-12-20', '2026-12-20')).toBe(0);
    expect(daysBetween('2026-12-20', '2027-01-19')).toBe(30);
    expect(daysBetween('2026-03-01', '2026-02-27')).toBe(-2);
    expect(daysBetween('2026-12-20', 'nope')).toBeNull();
  });

  it('gives a tone', () => {
    expect(expiryTone(null)).toBe('none');
    expect(expiryTone(-1)).toBe('expired');
    expect(expiryTone(0)).toBe('soon');
    expect(expiryTone(30)).toBe('soon');
    expect(expiryTone(31)).toBe('later');
  });
});
