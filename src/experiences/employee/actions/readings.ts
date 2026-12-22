'use server';

// Recording a reading. The location comes from a hidden field that the server checks against the
// caller's readings level; the reading type must be one in use at that location (read with the
// caller's session, so RLS applies). The person and the time come from the database. A
// server-rendered submission id makes a double press write one reading; the page is reloaded after
// a save so the next reading gets a new one. "What was done" is never logged.
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import { firstIssue } from '@/lib/auth/schemas';
import {
  BAD_ID,
  activeOrgId,
  bad,
  guid,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { readingFromForm } from '@/experiences/readings/form';
import { getLocation } from '@/domains/organizations';
import {
  listReadingTypes,
  localDateOf,
  noteRequired,
  readingRecordSchema,
  recordReading,
} from '@/domains/readings';
import { addDays } from '@/lib/time';

const NOTE_NEEDED = 'Out of range: say what was done.';

export async function recordReadingAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'readings', 'edit');
  const [location, types] = await Promise.all([
    getLocation(orgId, locationId),
    listReadingTypes(orgId, locationId, { activeOnly: true }),
  ]);
  if (!location.ok || !location.data) return bad(formData, BAD_ID);
  if (!types.ok) return bad(formData, types.message);
  const nowMs = Date.now();
  const today = localDateOf(nowMs, location.data.timezone);
  const yesterday = today ? addDays(today, -1) : null;
  if (!today || !yesterday) return bad(formData, "Could not work out today's date. Try again.");
  const raw = readingFromForm(formData, {
    nowMs,
    timeZone: location.data.timezone,
    today,
    yesterday,
  });
  const type = types.data.find((t) => t.id === raw.reading_type_id);
  if (!type) return bad(formData, 'Choose a reading from the list.');
  const parsed = readingRecordSchema.safeParse(raw);
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const range = { min: type.min_value, max: type.max_value, decimals: type.decimals };
  const out = noteRequired(parsed.data.value, range);
  if (out && !parsed.data.action_note) return bad(formData, NOTE_NEEDED);
  const result = await recordReading(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath('/app/readings');
  redirect(`/app/readings?location=${locationId}&saved=${out ? 'out' : '1'}`);
}
