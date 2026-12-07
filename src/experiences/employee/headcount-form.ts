// Pure parsing of the headcount form fields (kept out of the 'use server' file, which may export
// only async functions).
import { z } from 'zod';

/** "space:<id>" or "point:<id>" from the where picker. */
export function parseWhere(value: string): { kind: 'space' | 'point'; id: string } | null {
  const m = /^(space|point):(.+)$/.exec(value.trim());
  if (!m) return null;
  const id = z.guid().safeParse(m[2]);
  return id.success ? { kind: m[1] as 'space' | 'point', id: id.data } : null;
}

/** The count as a whole number from the text box; NaN (refused by the schema) for anything else. */
export function parseCount(text: string): number {
  const t = text.trim();
  return /^\d{1,7}$/.test(t) ? Number(t) : Number.NaN;
}
