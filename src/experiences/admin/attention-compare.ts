// "All my locations": the admin_attention counts of several locations side by side, for the cards,
// the compare table and its CSV. Pure (no server imports) so it is unit tested. Counts and
// location names only: never a person's name, never report text. A null count (the caller may not
// see it there) stays hidden on a card and is a blank cell in the table and the CSV, never 0.
import { z } from 'zod';
import { toCsv, type CsvValue } from '@/lib/csv';
import type { AdminAttention } from '@/domains/organizations';
import {
  attentionItems,
  visibleFields,
  type AttentionField,
  type AttentionItem,
} from './attention';

/** At most this many locations are counted on one page view (one admin_attention call each). */
export const MAX_ATTENTION_LOCATIONS = 50;

/** One location's answer: its counts, or the plain refusal text. */
export type LocationAttention = {
  id: string;
  name: string;
  attention: AdminAttention | null;
  error: string | null;
};

export const attentionViewSchema = z.object({
  view: z.enum(['cards', 'compare']).catch('cards'),
});

export type CompareTable = {
  columns: AttentionField[];
  rows: { id: string; name: string; cells: (number | null)[]; error: string | null }[];
};

export function compareTable(list: readonly LocationAttention[]): CompareTable {
  const columns = visibleFields(list.map((l) => l.attention));
  return {
    columns,
    rows: list.map((l) => ({
      id: l.id,
      name: l.name,
      error: l.error,
      cells: columns.map((c) => {
        const v = l.attention?.[c.key];
        return typeof v === 'number' ? v : null;
      }),
    })),
  };
}

/** The cards: per location, only the counts the caller may see, each with its link. */
export function attentionCards(
  list: readonly LocationAttention[],
): { id: string; name: string; items: AttentionItem[]; error: string | null }[] {
  return list.map((l) => ({
    id: l.id,
    name: l.name,
    error: l.error,
    items: l.attention ? attentionItems(l.attention, l.id) : [],
  }));
}

export const COULD_NOT_LOAD = 'Could not load';

/** The CSV of the compare table: Location, the visible counts, and a Note for a failed location. */
export function compareCsv(table: CompareTable): string {
  const header: CsvValue[] = ['Location', ...table.columns.map((c) => c.label), 'Note'];
  const body = table.rows.map((r): CsvValue[] => [
    r.name,
    ...r.cells,
    r.error ? COULD_NOT_LOAD : null,
  ]);
  return toCsv([header, ...body]);
}

/** The same table for Excel: number cells, blank where the person may not see a count. */
export function compareSheet(table: CompareTable): {
  columns: { key: string; label: string; type: 'text' | 'number' }[];
  rows: Record<string, string | number | null>[];
} {
  return {
    columns: [
      { key: 'location', label: 'Location', type: 'text' },
      ...table.columns.map((c) => ({ key: c.key, label: c.label, type: 'number' as const })),
      { key: 'note', label: 'Note', type: 'text' },
    ],
    rows: table.rows.map((r) => ({
      location: r.name,
      ...Object.fromEntries(table.columns.map((c, i) => [c.key, r.cells[i] ?? null])),
      note: r.error ? COULD_NOT_LOAD : null,
    })),
  };
}

/** Runs `fn` over `items` with at most `limit` running at once; keeps the order. */
export async function mapLimited<T, R>(
  items: readonly T[],
  limit: number,
  fn: (item: T) => Promise<R>,
): Promise<R[]> {
  const out = new Array<R>(items.length);
  let next = 0;
  const workers = Array.from({ length: Math.max(1, Math.min(limit, items.length)) }, async () => {
    while (next < items.length) {
      const i = next++;
      out[i] = await fn(items[i] as T);
    }
  });
  await Promise.all(workers);
  return out;
}
