// Pure helpers of the Area page (/app/admin/areas): which spaces make up an area, the local day
// as a UTC range, and which rows of other modules belong to the area. No I/O, unit tested.
import { addDays, zonedLocalToUtc } from '@/lib/time';

type SpaceLike = { id: string; parent_space_id: string | null; archived_at?: string | null };

/**
 * A space and every part of it (children, grandchildren), as ADR-0006 divides a space: a booking
 * of the full gym and a booking of one half court both belong to the gym's area.
 */
export function areaSpaceIds(rootId: string, spaces: readonly SpaceLike[]): string[] {
  const ids = [rootId];
  for (let i = 0; i < ids.length && ids.length <= spaces.length; i += 1) {
    for (const s of spaces) {
      if (s.parent_space_id === ids[i] && !ids.includes(s.id)) ids.push(s.id);
    }
  }
  return ids;
}

/** The spaces above this one (its parent, the parent's parent), nearest first. */
export function parentSpaceIds(rootId: string, spaces: readonly SpaceLike[]): string[] {
  const byId = new Map(spaces.map((s) => [s.id, s]));
  const out: string[] = [];
  let cur = byId.get(rootId)?.parent_space_id ?? null;
  while (cur && !out.includes(cur) && out.length < spaces.length) {
    out.push(cur);
    cur = byId.get(cur)?.parent_space_id ?? null;
  }
  return out;
}

/** A location's local day ('YYYY-MM-DD') as [start, end) in UTC, or null for a bad date. */
export function localDayRange(date: string, zone: string): { start: string; end: string } | null {
  const next = addDays(date, 1);
  if (!next) return null;
  const start = zonedLocalToUtc(`${date}T00:00`, zone);
  const end = zonedLocalToUtc(`${next}T00:00`, zone);
  return start && end ? { start, end } : null;
}

/** Rows whose space is in the area, or whose asset sits in the area (work orders). */
export function inArea<T extends { space_id: string | null; asset_id?: string | null }>(
  rows: readonly T[],
  spaceIds: readonly string[],
  assetIds: readonly string[] = [],
): T[] {
  const spaces = new Set(spaceIds);
  const assets = new Set(assetIds);
  return rows.filter(
    (r) =>
      (r.space_id !== null && spaces.has(r.space_id)) ||
      (r.asset_id ? assets.has(r.asset_id) : false),
  );
}

/** Shifts that touch [start, end), by start time (cancelled ones left out). */
export function shiftsOnDay<T extends { starts_at: string; ends_at: string; status: string }>(
  shifts: readonly T[],
  range: { start: string; end: string },
): T[] {
  const lo = Date.parse(range.start);
  const hi = Date.parse(range.end);
  return shifts
    .filter((s) => s.status !== 'cancelled')
    .filter((s) => Date.parse(s.starts_at) < hi && Date.parse(s.ends_at) > lo)
    .sort((a, b) => Date.parse(a.starts_at) - Date.parse(b.starts_at));
}
