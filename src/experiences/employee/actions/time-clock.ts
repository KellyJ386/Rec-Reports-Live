'use server';

// Clocking in and out. The location comes from a hidden field or a choice that the server checks
// against the caller's time_clock level; the person is always the caller (the database takes it
// from the session). Clocking out sends the id of the open punch the card showed; the database
// checks that it is the caller's own and still open (and lets it be closed even if time_clock was
// switched off there since). A server-rendered submission id makes a double press write one punch.
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission, requireOrgMember } from '@/lib/auth';
import { firstIssue } from '@/lib/auth/schemas';
import {
  BAD_ID,
  activeOrgId,
  bad,
  guid,
  str,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { backPath } from '@/experiences/time-clock/paths';
import {
  clockIn,
  clockInSchema,
  clockOut,
  clockOutSchema,
  parseBreakMinutes,
} from '@/domains/time-clock';

/**
 * The one position the phone read at the tap (hidden fields). Anything missing or not a number is
 * left out; the database turns that into "unavailable" and decides what to do. Never logged or
 * stored here: it goes to the RPC and no further.
 */
function readGeo(formData: FormData): {
  latitude?: number;
  longitude?: number;
  accuracy_m?: number;
} {
  const out: { latitude?: number; longitude?: number; accuracy_m?: number } = {};
  for (const [field, key] of [
    ['latitude', 'latitude'],
    ['longitude', 'longitude'],
    ['accuracy_m', 'accuracy_m'],
  ] as const) {
    const text = str(formData, field).trim();
    if (text === '' || text.length > 24) continue;
    const n = Number(text);
    if (Number.isFinite(n)) out[key] = n;
  }
  return out;
}

function refresh() {
  revalidatePath('/app');
  revalidatePath('/app/time');
  revalidatePath('/app/schedule');
}

export async function clockInAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, 'Choose where you are working.');
  await requireModulePermission(orgId, locationId, 'time_clock', 'edit');
  const parsed = clockInSchema.safeParse({
    location_id: locationId,
    client_submission_id: str(formData, 'client_submission_id').trim(),
    ...readGeo(formData),
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await clockIn(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`${backPath(str(formData, 'back'))}?clock=in`);
}

export async function clockOutAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const membership = await requireOrgMember(orgId);
  if (!membership.personId) return bad(formData, BAD_ID);
  const punchId = guid(formData, 'punch_id');
  if (!punchId) return bad(formData, 'You are not clocked in. Reload the page.');
  const parsed = clockOutSchema.safeParse({
    punch_id: punchId,
    break_minutes: parseBreakMinutes(str(formData, 'break_minutes')),
    client_submission_id: str(formData, 'client_submission_id').trim(),
    ...readGeo(formData),
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await clockOut(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`${backPath(str(formData, 'back'))}?clock=out`);
}
