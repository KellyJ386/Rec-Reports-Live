import { describe, expect, it } from 'vitest';
import { backPath } from './paths';

describe('backPath', () => {
  it('keeps the known screens and sends anything else home', () => {
    expect(backPath('/app/time')).toBe('/app/time');
    expect(backPath('/app/schedule')).toBe('/app/schedule');
    expect(backPath('/app')).toBe('/app');
    expect(backPath('https://example.com')).toBe('/app');
    expect(backPath('//evil')).toBe('/app');
    expect(backPath('')).toBe('/app');
  });
});
