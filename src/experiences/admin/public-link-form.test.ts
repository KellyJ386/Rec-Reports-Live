import { describe, expect, it, vi } from 'vitest';

// The scheduling index reaches the public schedule service, whose anon client is server-only.
vi.mock('server-only', () => ({}));
import { readLinkDays } from './public-link-form';

describe('readLinkDays', () => {
  it('reads a whole number, blank is 14', () => {
    expect(readLinkDays('7')).toBe(7);
    expect(readLinkDays(' ')).toBe(14);
    expect(readLinkDays('1.5')).toBeNaN();
    expect(readLinkDays('-1')).toBeNaN();
  });
});
