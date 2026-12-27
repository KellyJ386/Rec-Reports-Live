// Pure helpers for lost and found: labels, the search text and the holding time.
import { z } from 'zod';
import { DISPOSALS, type Category, type Disposal } from './schemas';

export const CATEGORY_LABELS: Record<Category, string> = {
  clothing: 'Clothing',
  bag: 'Bag',
  bottle: 'Water bottle',
  electronics: 'Phone or electronics',
  keys: 'Keys',
  wallet: 'Wallet or cards',
  jewelry: 'Jewelry or glasses',
  sports_gear: 'Sports gear',
  other: 'Something else',
};

export const DISPOSAL_LABELS: Record<Disposal, string> = {
  donated: 'Donated',
  thrown_out: 'Thrown out',
  police: 'Handed to the police',
};

export function categoryLabel(key: string): string {
  return CATEGORY_LABELS[key as Category] ?? 'Something else';
}

/** "Collected", "Donated"... for a closed item; null while it is held. */
export function closedLabel(item: { status: string; disposal: string | null }): string | null {
  if (item.status === 'returned') return 'Collected';
  if (item.status === 'disposed') return DISPOSAL_LABELS[item.disposal as Disposal] ?? 'Closed';
  return null;
}

/** A closing that was undone: who had collected the item, kept for the module's admins. */
const earlierClosingSchema = z.object({
  status: z.string(),
  disposal: z.string().nullable(),
  returned_to: z.string().nullable(),
  note: z.string().nullable(),
  closed_at: z.string().nullable(),
  closed_by_name: z.string().nullable(),
});
export type EarlierClosing = z.infer<typeof earlierClosingSchema>;

/** The newest first, as lost_item_details sends them; nothing when the shape is not known. */
export function parseEarlierClosings(value: unknown): EarlierClosing[] {
  const parsed = z.array(earlierClosingSchema).safeParse(value);
  return parsed.success ? parsed.data : [];
}

/** What an admin may do with an item now: only the police may have it before its time is over. */
export function disposalsFor(past: boolean): readonly Disposal[] {
  return past ? DISPOSALS : ['police'];
}

const DAY_MS = 24 * 60 * 60 * 1000;

/** The instant an item found then has been kept long enough. */
export function holdUntilMs(foundAt: string, holdDays: number): number {
  return Date.parse(foundAt) + holdDays * DAY_MS;
}

/** The same question the database asks before an item is given away. */
export function isPastHold(foundAt: string, holdDays: number, nowMs: number): boolean {
  return holdUntilMs(foundAt, holdDays) < nowMs;
}

/** What someone typed in the search box as an ILIKE pattern: their % and _ are plain characters. */
export function searchPattern(text: string | undefined): string | null {
  const words = (text ?? '').trim().slice(0, 100);
  if (words === '') return null;
  return `%${words.replace(/[\\%_]/g, (c) => `\\${c}`)}%`;
}
