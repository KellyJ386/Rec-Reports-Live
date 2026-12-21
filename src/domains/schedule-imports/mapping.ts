// Map events from the other system to a space and a booking kind. Pure.
//
// Place rules match the event's place name (iCal LOCATION, DaySmart resource, CSV location) and
// pick a space. Kind rules match the event's title and pick a booking kind. Both compare
// case-insensitively on trimmed text; there is no regex. When several rules match, the first of
// this order wins: higher priority, then exact before prefix before contains, then the longer
// pattern, then the lower id (so the answer never depends on the order the database returned).
import {
  IMPORT_LIMITS,
  type BookingKind,
  type KindRule,
  type MapResult,
  type MappedEvent,
  type MatchType,
  type NormalizedEvent,
  type PlaceRule,
  type UnmatchedPlace,
} from './types';

/** Name counted for events that have no place at all. */
export const NO_PLACE_NAME = '(no place)';

export function normalizeForMatch(text: string): string {
  return text.trim().toLowerCase();
}

export function matches(matchType: MatchType, pattern: string, text: string): boolean {
  const p = normalizeForMatch(pattern);
  const t = normalizeForMatch(text);
  if (p === '') return false; // an empty pattern never matches (it would match everything)
  switch (matchType) {
    case 'exact':
      return t === p;
    case 'prefix':
      return t.startsWith(p);
    case 'contains':
      return t.includes(p);
  }
}

const TYPE_ORDER: Record<MatchType, number> = { exact: 0, prefix: 1, contains: 2 };

type AnyRule = { id: string; matchType: MatchType; pattern: string; priority: number };

/** Rule order: higher priority, exact > prefix > contains, longer pattern, lower id. */
export function compareRules(a: AnyRule, b: AnyRule): number {
  return (
    b.priority - a.priority ||
    TYPE_ORDER[a.matchType] - TYPE_ORDER[b.matchType] ||
    normalizeForMatch(b.pattern).length - normalizeForMatch(a.pattern).length ||
    (a.id < b.id ? -1 : a.id > b.id ? 1 : 0)
  );
}

export type MappingConfig = {
  placeRules: PlaceRule[];
  kindRules: KindRule[];
  defaultSpaceId: string | null;
  defaultKind: BookingKind;
};

export type Mapper = {
  /** The space for a place name, or null when no rule matches and there is no default. */
  spaceFor(place: string): string | null;
  kindFor(title: string): BookingKind;
};

export function buildMapper(config: MappingConfig): Mapper {
  const placeRules = [...config.placeRules].sort(compareRules);
  const kindRules = [...config.kindRules].sort(compareRules);
  return {
    spaceFor(place) {
      const hit = place.trim()
        ? placeRules.find((r) => matches(r.matchType, r.pattern, place))
        : undefined;
      return hit?.spaceId ?? config.defaultSpaceId;
    },
    kindFor(title) {
      return (
        kindRules.find((r) => matches(r.matchType, r.pattern, title))?.kind ?? config.defaultKind
      );
    },
  };
}

export function mapEvents(events: NormalizedEvent[], config: MappingConfig): MapResult {
  const mapper = buildMapper(config);
  const mapped: MappedEvent[] = [];
  const unmatched = new Map<string, UnmatchedPlace>();
  let skipped = 0;

  for (const e of events) {
    const spaceId = mapper.spaceFor(e.place);
    if (!spaceId) {
      skipped++;
      const name = e.place.trim() || NO_PLACE_NAME;
      const key = normalizeForMatch(name);
      const seen = unmatched.get(key);
      if (seen) seen.count++;
      else unmatched.set(key, { name, count: 1 });
      continue;
    }
    mapped.push({
      uid: e.uid,
      occurrence_start: e.occurrenceStart,
      start_at: e.start,
      end_at: e.end,
      title: e.title,
      place: e.place,
      space_id: spaceId,
      kind: mapper.kindFor(e.title),
    });
  }

  return { mapped, unmatchedPlaces: topUnmatched(unmatched), skipped };
}

function topUnmatched(m: Map<string, UnmatchedPlace>): UnmatchedPlace[] {
  return [...m.values()]
    .sort((a, b) => b.count - a.count || a.name.localeCompare(b.name))
    .slice(0, IMPORT_LIMITS.maxUnmatchedPlaces);
}

/** Distinct place names in a read, most frequent first (for "Test connection"). */
export function placesFound(events: NormalizedEvent[]): UnmatchedPlace[] {
  const m = new Map<string, UnmatchedPlace>();
  for (const e of events) {
    const name = e.place.trim() || NO_PLACE_NAME;
    const key = normalizeForMatch(name);
    const seen = m.get(key);
    if (seen) seen.count++;
    else m.set(key, { name, count: 1 });
  }
  return topUnmatched(m);
}
