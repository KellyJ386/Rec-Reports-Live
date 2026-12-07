import { describe, expect, it } from 'vitest';
import { parseCount, parseWhere } from './headcount-form';

const ID = '11111111-1111-4111-8111-111111111111';

describe('parseWhere', () => {
  it('takes a space or a point with a real id', () => {
    expect(parseWhere(`space:${ID}`)).toEqual({ kind: 'space', id: ID });
    expect(parseWhere(`point:${ID}`)).toEqual({ kind: 'point', id: ID });
  });
  it('refuses anything else', () => {
    for (const v of ['', 'space:', 'space:nope', `room:${ID}`, ID]) {
      expect(parseWhere(v)).toBeNull();
    }
  });
});

describe('parseCount', () => {
  it('reads whole numbers only', () => {
    expect(parseCount(' 42 ')).toBe(42);
    expect(parseCount('0')).toBe(0);
    for (const v of ['', '1.5', '-3', '1e3', 'abc', '12345678']) {
      expect(parseCount(v)).toBeNaN();
    }
  });
});
