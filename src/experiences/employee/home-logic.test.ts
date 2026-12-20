import { describe, expect, it } from 'vitest';
import { greetingFor } from './home-logic';

describe('greetingFor', () => {
  const at = (iso: string) => Date.parse(iso);
  it('follows the local hour of the time zone', () => {
    // 13:00 UTC is 8 AM in New York (EST) and 2 PM in Paris (CET).
    expect(greetingFor(at('2026-12-20T13:00:00Z'), 'America/New_York')).toBe('Good morning');
    expect(greetingFor(at('2026-12-20T13:00:00Z'), 'Europe/Paris')).toBe('Good afternoon');
    expect(greetingFor(at('2026-12-20T23:30:00Z'), 'America/New_York')).toBe('Good evening');
  });
  it('says Hello without a usable time zone', () => {
    expect(greetingFor(at('2026-12-20T13:00:00Z'), undefined)).toBe('Hello');
    expect(greetingFor(at('2026-12-20T13:00:00Z'), 'Not/AZone')).toBe('Hello');
  });
});
