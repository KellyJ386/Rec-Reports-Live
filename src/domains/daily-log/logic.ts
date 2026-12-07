// Pure helpers for the daily log: which handoffs to highlight, the plan for moving a category,
// and the local date of "today". Nothing here reads or logs an entry body.
import { utcToZonedLocal } from '@/lib/time';

export type EntryLike = {
  id: string;
  is_handoff: boolean;
  author_person_id: string;
};

/** Handoffs by someone else that this person has not marked read. Entries are in page order. */
export function unreadHandoffIds(
  entries: readonly EntryLike[],
  readIds: ReadonlySet<string>,
  me: string | null,
): Set<string> {
  return new Set(
    entries
      .filter((e) => e.is_handoff && e.author_person_id !== me && !readIds.has(e.id))
      .map((e) => e.id),
  );
}

/** The local date (YYYY-MM-DD) at a location right now, from its own time zone. */
export function localDateAt(nowMs: number, timeZone: string): string {
  return utcToZonedLocal(new Date(nowMs).toISOString(), timeZone).slice(0, 10);
}

export type CategoryOrderRow = { id: string; label: string; sort_order: number };

/**
 * Move one active category up or down by one place. Returns the rows whose sort_order must be
 * saved: the whole active list is renumbered 10, 20, 30 ... so equal or gappy numbers never
 * make a move do nothing. Empty when the move is not possible (already first or last, or the
 * category is not in the list).
 */
export function moveCategoryPlan(
  active: readonly CategoryOrderRow[],
  id: string,
  direction: 'up' | 'down',
): CategoryOrderRow[] {
  const sorted = [...active].sort(
    (a, b) =>
      a.sort_order - b.sort_order || a.label.localeCompare(b.label) || a.id.localeCompare(b.id),
  );
  const at = sorted.findIndex((c) => c.id === id);
  const to = direction === 'up' ? at - 1 : at + 1;
  if (at < 0 || to < 0 || to >= sorted.length) return [];
  const moved = [...sorted];
  [moved[at], moved[to]] = [moved[to] as CategoryOrderRow, moved[at] as CategoryOrderRow];
  const changed: CategoryOrderRow[] = [];
  moved.forEach((c, i) => {
    const sort_order = (i + 1) * 10;
    if (sort_order !== c.sort_order) changed.push({ ...c, sort_order });
  });
  return changed;
}
