import { describe, expect, it } from 'vitest';

import { buildMapper, compareRules, mapEvents, matches, placesFound } from './mapping';
import type { KindRule, NormalizedEvent, PlaceRule } from './types';

const ev = (uid: string, place: string, title = 'T'): NormalizedEvent => ({
  uid,
  occurrenceStart: '2027-03-05T23:00:00.000Z',
  start: '2027-03-05T23:00:00.000Z',
  end: '2027-03-06T00:00:00.000Z',
  title,
  place,
  allDay: false,
});
const pr = (
  id: string,
  matchType: PlaceRule['matchType'],
  pattern: string,
  spaceId: string,
  priority = 0,
): PlaceRule => ({ id, matchType, pattern, spaceId, priority });
const kr = (
  id: string,
  matchType: KindRule['matchType'],
  pattern: string,
  kind: KindRule['kind'],
  priority = 0,
): KindRule => ({ id, matchType, pattern, kind, priority });

const base = {
  placeRules: [] as PlaceRule[],
  kindRules: [] as KindRule[],
  defaultSpaceId: null,
  defaultKind: 'other' as const,
};

describe('matches', () => {
  it('is case-insensitive and trimmed, with exact, prefix and contains', () => {
    expect(matches('exact', ' main RINK ', '  Main Rink')).toBe(true);
    expect(matches('exact', 'main', 'Main Rink')).toBe(false);
    expect(matches('prefix', 'MAIN', 'main rink')).toBe(true);
    expect(matches('prefix', 'rink', 'main rink')).toBe(false);
    expect(matches('contains', 'rink', 'Main Rink A')).toBe(true);
    expect(matches('contains', 'pool', 'Main Rink A')).toBe(false);
  });
  it('never matches an empty pattern', () => {
    expect(matches('contains', '   ', 'anything')).toBe(false);
  });
});

describe('rule order', () => {
  it('higher priority first, then exact > prefix > contains, then longer pattern, then id', () => {
    const rules = [
      pr('d', 'contains', 'rink a', 's-contains-long'),
      pr('c', 'prefix', 'rink', 's-prefix'),
      pr('b', 'exact', 'rink a', 's-exact'),
      pr('a', 'contains', 'rink', 's-contains-short'),
      pr('z', 'contains', 'rink', 's-contains-short-z'),
      pr('hi', 'contains', 'a', 's-priority', 5),
    ];
    expect([...rules].sort(compareRules).map((r) => r.id)).toEqual(['hi', 'b', 'c', 'd', 'a', 'z']);
  });
  it('is the same whatever order the rules arrive in', () => {
    const rules = [pr('2', 'contains', 'rink', 'B'), pr('1', 'contains', 'rink', 'A')];
    for (const r of [rules, [...rules].reverse()]) {
      expect(buildMapper({ ...base, placeRules: r }).spaceFor('Rink 1')).toBe('A');
    }
  });
  it('a higher priority contains rule beats a lower priority exact rule', () => {
    const m = buildMapper({
      ...base,
      placeRules: [
        pr('1', 'exact', 'main rink', 'exact', 0),
        pr('2', 'contains', 'rink', 'contains', 10),
      ],
    });
    expect(m.spaceFor('Main Rink')).toBe('contains');
  });
});

describe('mapEvents', () => {
  const config = {
    placeRules: [
      pr('1', 'exact', 'main rink', 'space-main'),
      pr('2', 'prefix', 'party', 'space-party'),
    ],
    kindRules: [kr('1', 'contains', 'game', 'game'), kr('2', 'prefix', 'practice', 'practice')],
    defaultSpaceId: null,
    defaultKind: 'event' as const,
  };

  it('returns the snake_case element apply_import_run reads', () => {
    const r = mapEvents([ev('u1', ' Main Rink ', 'Adult Game')], config);
    expect(r.mapped).toEqual([
      {
        uid: 'u1',
        occurrence_start: '2027-03-05T23:00:00.000Z',
        start_at: '2027-03-05T23:00:00.000Z',
        end_at: '2027-03-06T00:00:00.000Z',
        title: 'Adult Game',
        place: ' Main Rink ',
        space_id: 'space-main',
        kind: 'game',
      },
    ]);
    expect(r.skipped).toBe(0);
    expect(r.unmatchedPlaces).toEqual([]);
  });

  it('uses the default kind when no kind rule matches', () => {
    expect(mapEvents([ev('u', 'Main Rink', 'Open skate')], config).mapped[0]!.kind).toBe('event');
  });

  it('a place with no rule and no default is unmatched, counted by name, and left out', () => {
    const events = [
      ev('1', 'Pool'),
      ev('2', 'pool '),
      ev('3', 'Gym'),
      ev('4', ''),
      ev('5', 'Main Rink'),
    ];
    const r = mapEvents(events, config);
    expect(r.mapped.map((m) => m.uid)).toEqual(['5']);
    expect(r.skipped).toBe(4);
    expect(r.unmatchedPlaces).toEqual(
      [
        { name: 'Pool', count: 2 },
        { name: '(no place)', count: 1 },
        { name: 'Gym', count: 1 },
      ].sort((a, b) => b.count - a.count || a.name.localeCompare(b.name)),
    );
  });

  it('the default space catches unmatched and empty places', () => {
    const r = mapEvents([ev('1', 'Pool'), ev('2', '')], {
      ...config,
      defaultSpaceId: 'space-default',
    });
    expect(r.mapped.map((m) => m.space_id)).toEqual(['space-default', 'space-default']);
    expect(r.unmatchedPlaces).toEqual([]);
  });

  it('keeps the 50 most frequent unmatched places', () => {
    const events: NormalizedEvent[] = [];
    for (let i = 0; i < 60; i++)
      for (let j = 0; j <= i; j++)
        events.push(ev(`${i}-${j}`, `Place ${String(i).padStart(2, '0')}`));
    const r = mapEvents(events, config);
    expect(r.unmatchedPlaces).toHaveLength(50);
    expect(r.unmatchedPlaces[0]).toEqual({ name: 'Place 59', count: 60 });
    expect(r.unmatchedPlaces[49]!.name).toBe('Place 10');
    expect(r.skipped).toBe(events.length);
  });
});

describe('placesFound', () => {
  it('counts distinct place names, most frequent first', () => {
    expect(placesFound([ev('1', 'A'), ev('2', 'b'), ev('3', 'B'), ev('4', '')])).toEqual(
      [
        { name: 'b', count: 2 },
        { name: '(no place)', count: 1 },
        { name: 'A', count: 1 },
      ].sort((a, b) => b.count - a.count || a.name.localeCompare(b.name)),
    );
  });
});
