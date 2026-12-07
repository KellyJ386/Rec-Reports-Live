// Pure helpers for the daily log: which handoffs to highlight, the new order when a category
// moves, who may correct an entry, and the local date of "today". Nothing here reads or logs an
// entry body.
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
 * Move one active category up or down by one place. Returns the ids of every active category in
 * the new order, for reorder_daily_log_categories (which renumbers them 10, 20, 30 ... in one
 * call). Null when the move is not possible (already first or last, or the id is not in the list).
 */
export function moveCategoryOrder(
  active: readonly CategoryOrderRow[],
  id: string,
  direction: 'up' | 'down',
): string[] | null {
  const ids = [...active]
    .sort(
      (a, b) =>
        a.sort_order - b.sort_order || a.label.localeCompare(b.label) || a.id.localeCompare(b.id),
    )
    .map((c) => c.id);
  const at = ids.indexOf(id);
  const to = direction === 'up' ? at - 1 : at + 1;
  if (at < 0 || to < 0 || to >= ids.length) return null;
  [ids[at], ids[to]] = [ids[to] as string, ids[at] as string];
  return ids;
}

/**
 * Who may correct an entry: its author, or a daily_log admin at the location. The database
 * checks the same rule (post_daily_log_entry, 20261210000200); this only decides whether to show
 * the "Correct this" link.
 */
export function canCorrectEntry(
  entry: Pick<EntryLike, 'author_person_id'>,
  me: string | null,
  isLogAdmin: boolean,
): boolean {
  return isLogAdmin || (me !== null && entry.author_person_id === me);
}
