// Reading a daily log entry (or a handoff) out of its form. Shared by the Server Action (typed
// now) and the offline sync (typed earlier, sent from the phone's queue, Phase 14), so both build
// exactly the same post_daily_log_entry input. Not a 'use server' file. The location is checked by
// the caller (permission) before this runs. An entry body is free text: it is never logged and
// never repeated in a message.
import { firstIssue } from '@/lib/auth/schemas';
import { BAD_ID, optionalGuid, str } from '@/experiences/admin/actions/helpers';
import { entryPostSchema, type EntryPost } from '@/domains/daily-log';

/** A correction names an entry the phone may not have seen as it is now: online only. */
export const CORRECTION_NEEDS_CONNECTION =
  'A correction needs a connection. Add it again when you are back online.';

export function logEntryFromForm(
  formData: FormData,
  place: { locationId: string; allowCorrection: boolean },
): { ok: true; value: EntryPost } | { ok: false; message: string } {
  const spaceId = optionalGuid(formData, 'space_id');
  const corrects = optionalGuid(formData, 'corrects_entry_id');
  if (spaceId === undefined || corrects === undefined) return { ok: false, message: BAD_ID };
  if (corrects !== null && !place.allowCorrection)
    return { ok: false, message: CORRECTION_NEEDS_CONNECTION };
  const parsed = entryPostSchema.safeParse({
    location_id: place.locationId,
    category_id: str(formData, 'category_id').trim(),
    body: str(formData, 'body'),
    client_submission_id: str(formData, 'client_submission_id').trim(),
    space_id: spaceId,
    is_handoff: formData.get('is_handoff') === 'yes',
    corrects_entry_id: corrects,
  });
  return parsed.success
    ? { ok: true, value: parsed.data }
    : { ok: false, message: firstIssue(parsed.error) };
}
