import { describe, expect, it } from 'vitest';
import { readLinkDays } from './public-link-form';

describe('readLinkDays', () => {
  it('reads a whole number, blank is 14', () => {
    expect(readLinkDays('7')).toBe(7);
    expect(readLinkDays(' ')).toBe(14);
    expect(readLinkDays('1.5')).toBeNaN();
    expect(readLinkDays('-1')).toBeNaN();
  });
});
