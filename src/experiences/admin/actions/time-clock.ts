'use server';

// Fixing punches and adding missed ones (time_clock admin at the punch's location). The location
// and its zone come from the database: a fix uses the punch's own location, an add the location
// the server checked. The database checks everything again, refuses a fix of your own punches,
// and keeps the reason (redacted in the audit log). The reason is never logged here.
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import {
  BAD_ID,
  activeOrgId,
  bad,
  fromResult,
  guid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';
import { getLocationMap } from '@/experiences/employee/access';
import { readPunchTimes } from '@/experiences/time-clock/form';
import {
  addPunch,
  fixPunch,
  getPunch,
  parseBreakMinutes,
  punchAddSchema,
  punchFixSchema,
} from '@/domains/time-clock';

const PATH = '/app/admin/time';

async function zoneOf(orgId: string, locationId: string): Promise<string | null> {
  return (await getLocationMap(orgId)).get(locationId)?.timezone ?? null;
}

export async function fixPunchAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const punchId = guid(formData, 'punch_id');
  if (!punchId) return bad(formData, BAD_ID);
  const punch = await getPunch(orgId, punchId);
  if (!punch.ok) return bad(formData, punch.message);
  if (!punch.data) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, punch.data.location_id, 'time_clock', 'admin');
  const zone = await zoneOf(orgId, punch.data.location_id);
  if (!zone) return bad(formData, BAD_ID);
  const times = readPunchTimes(str(formData, 'clock_in'), str(formData, 'clock_out'), zone);
  if (!times.ok) return bad(formData, times.message);
  const parsed = punchFixSchema.safeParse({
    punch_id: punchId,
    clock_in_at: times.clockInAt,
    clock_out_at: times.clockOutAt,
    break_minutes: parseBreakMinutes(str(formData, 'break_minutes')),
    reason: str(formData, 'reason'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await fixPunch(parsed.data);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, 'Punch fixed.');
}

export async function addPunchAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const personId = guid(formData, 'person_id');
  if (!locationId) return bad(formData, BAD_ID);
  if (!personId) return bad(formData, 'Choose a person.');
  await requireModulePermission(orgId, locationId, 'time_clock', 'admin');
  const zone = await zoneOf(orgId, locationId);
  if (!zone) return bad(formData, BAD_ID);
  const times = readPunchTimes(str(formData, 'clock_in'), str(formData, 'clock_out'), zone);
  if (!times.ok) return bad(formData, times.message);
  if (times.clockOutAt === null) return bad(formData, 'Enter the clock-out time.');
  const parsed = punchAddSchema.safeParse({
    person_id: personId,
    location_id: locationId,
    clock_in_at: times.clockInAt,
    clock_out_at: times.clockOutAt,
    break_minutes: parseBreakMinutes(str(formData, 'break_minutes')),
    reason: str(formData, 'reason'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await addPunch(parsed.data);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, 'Punch added.');
}
