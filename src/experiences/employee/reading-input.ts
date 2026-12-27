// Reading a pool or food reading out of its form. Shared by the Server Action (typed now) and the
// offline sync (typed earlier, sent from the phone's queue), so both build exactly the same
// record_reading input. Not a 'use server' file. The location is checked by the caller
// (permission) before this runs; the reading type must be one in use there.
import { firstIssue } from '@/lib/auth/schemas';
import type { Result } from '@/lib/db-errors';
import { READING_CORRECTION_ONLINE, TYPED_TIME_SLACK_MINUTES } from '@/lib/offline/reading-check';
import { readingFromForm } from '@/experiences/readings/form';
import {
  localDateOf,
  noteRequired,
  readingRecordSchema,
  type ReadingRecord,
  type ReadingTypeRow,
} from '@/domains/readings';
import { addDays } from '@/lib/time';

export const NOTE_NEEDED = 'Out of range: say what was done.';
const CHOOSE_READING = 'Choose a reading from the list.';
/** The database's clock may be a moment behind this server's: "just now" stays in its past. */
const CLOCK_SLACK_MS = 5000;
const NO_TODAY = "Could not work out today's date. Try again.";

export async function readingInputFromForm(
  formData: FormData,
  ctx: {
    timeZone: string;
    /** The server's clock. */
    nowMs: number;
    /**
     * When Save was pressed on the phone (offline sync), or null for a form sent now. Then the
     * reading was taken at that moment, or at the time typed that day. Never later than now. The
     * database refuses anything more than 4 hours old: a reading is never given a newer time than
     * it was taken.
     */
    savedAt: string | null;
    loadTypes: () => Promise<Result<readonly ReadingTypeRow[]>>;
  },
): Promise<
  { ok: true; value: ReadingRecord; outOfRange: boolean } | { ok: false; message: string }
> {
  const typedAtMs = ctx.savedAt ? Math.min(Date.parse(ctx.savedAt), ctx.nowMs) : ctx.nowMs;
  // Typed on the phone: a time a few minutes after Save means Save, not the day before.
  const latestMs = ctx.savedAt ? typedAtMs + TYPED_TIME_SLACK_MINUTES * 60_000 : typedAtMs;
  const today = localDateOf(latestMs, ctx.timeZone);
  const yesterday = today ? addDays(today, -1) : null;
  if (!today || !yesterday) return { ok: false, message: NO_TODAY };
  const raw = readingFromForm(formData, {
    nowMs: latestMs,
    timeZone: ctx.timeZone,
    today,
    yesterday,
  });
  if (ctx.savedAt) {
    if (raw.corrects_reading_id) return { ok: false, message: READING_CORRECTION_ONLINE };
    const takenMs = raw.taken_at === null ? typedAtMs : Date.parse(raw.taken_at);
    if (!Number.isNaN(takenMs))
      raw.taken_at = new Date(
        Math.min(takenMs, typedAtMs, ctx.nowMs - CLOCK_SLACK_MS),
      ).toISOString();
  }
  const types = await ctx.loadTypes();
  // A failed lookup keeps its own message (the offline sync tries it again later).
  if (!types.ok) return { ok: false, message: types.message };
  const type = types.data.find((t) => t.id === raw.reading_type_id);
  if (!type) return { ok: false, message: CHOOSE_READING };
  const parsed = readingRecordSchema.safeParse(raw);
  if (!parsed.success) return { ok: false, message: firstIssue(parsed.error) };
  const outOfRange = noteRequired(parsed.data.value, {
    min: type.min_value,
    max: type.max_value,
    decimals: type.decimals,
  });
  if (outOfRange && !parsed.data.action_note) return { ok: false, message: NOTE_NEEDED };
  return { ok: true, value: parsed.data, outOfRange };
}
