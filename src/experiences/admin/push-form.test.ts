import { describe, expect, it } from 'vitest';
import { chosenPlaces, pushedText } from './push-form';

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
