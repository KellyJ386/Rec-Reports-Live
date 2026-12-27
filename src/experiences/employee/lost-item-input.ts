// Reading a found item out of its form. Shared by the Server Action (typed now) and the offline
// sync (typed earlier, sent from the phone's queue), so both build exactly the same
// record_lost_item input. Not a 'use server' file. The location is checked by the caller.
import { firstIssue } from '@/lib/auth/schemas';
import { BAD_ID, optionalGuid, str } from '@/experiences/admin/actions/helpers';
import { lostItemRecordSchema, type LostItemRecord } from '@/domains/lost-found';
import { TYPED_TIME_SLACK_MINUTES } from '@/lib/offline/reading-check';
import { zonedLocalToUtc } from '@/lib/time';

export const BAD_FOUND_AT = 'Enter the date and time it was found.';

export function lostItemFromForm(
  form: FormData,
  place: {
    locationId: string;
    timeZone: string;
    /** When Save was pressed on the phone (offline sync, never later than now), or null for now. */
    savedAt: string | null;
  },
): { ok: true; value: LostItemRecord } | { ok: false; message: string } {
  const typed = str(form, 'found_at').trim();
  let foundAt = typed === '' ? place.savedAt : zonedLocalToUtc(typed, place.timeZone);
  if (foundAt !== null && place.savedAt !== null) {
    // Typed on the phone: a time a few minutes after Save (clocks differ) means Save.
    const late = Date.parse(foundAt) - Date.parse(place.savedAt);
    if (late > 0 && late <= TYPED_TIME_SLACK_MINUTES * 60_000) foundAt = place.savedAt;
  }
  if (typed !== '' && foundAt === null) return { ok: false, message: BAD_FOUND_AT };
  const spaceId = optionalGuid(form, 'space_id');
  if (spaceId === undefined) return { ok: false, message: BAD_ID };
  const parsed = lostItemRecordSchema.safeParse({
    location_id: place.locationId,
    client_submission_id: str(form, 'client_submission_id').trim(),
    found_at: foundAt,
    category: str(form, 'category'),
    description: str(form, 'description'),
    space_id: spaceId,
    found_place: str(form, 'found_place'),
    kept_at: str(form, 'kept_at'),
  });
  return parsed.success
    ? { ok: true, value: parsed.data }
    : { ok: false, message: firstIssue(parsed.error) };
}
