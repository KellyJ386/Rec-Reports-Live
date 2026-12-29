import { describe, expect, it } from 'vitest';
import { chosenPlaces, expectText, pushedText, readExpect } from './push-form';

const places = [
  { id: 'a', name: 'A' },
  { id: 'b', name: 'B' },
];

describe('chosenPlaces', () => {
  it('keeps only locations the person may push to, once each, in list order', () => {
    expect(chosenPlaces(undefined, places)).toEqual([]);
    expect(chosenPlaces('b', places)).toEqual(['b']);
    expect(chosenPlaces(['b', 'a', 'b', 'elsewhere'], places)).toEqual(['a', 'b']);
  });
});

describe('pushedText', () => {
  it('says what was pushed, and nothing for anything else', () => {
    expect(pushedText('1', '0')).toBe('Pushed to 1 location.');
    expect(pushedText('2', '1')).toBe('Pushed to 2 locations. 1 left alone.');
    expect(pushedText(undefined, '1')).toBeNull();
    expect(pushedText('<b>', undefined)).toBeNull();
  });
});

describe('expectText and readExpect', () => {
  it('round trips the stamps and refuses anything else', () => {
    const id = '11111111-1111-4111-8111-111111111111';
    const stamp = 'a'.repeat(32);
    expect(readExpect(expectText([{ location_id: id, stamp }]))).toEqual({ [id]: stamp });
    for (const bad of ['', 'x', '[]x', `{"${id}":"short"}`, `{"nope":"${stamp}"}`]) {
      expect(readExpect(bad)).toBeNull();
    }
  });
});
