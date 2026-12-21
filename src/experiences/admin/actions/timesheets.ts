'use server';

// Timesheets, payroll settings, the location check, PINs and kiosks (time_clock admin). The
// location comes from a hidden field that is checked against the caller's time_clock level
// before the RPC (the database checks again, including the tier rule: nobody approves their own
// hours or the hours of people at their level or above). A reopen reason, a PIN and the kiosk
// token are never logged here. Setting up a kiosk puts the one-time token in an httpOnly cookie
// scoped to /kiosk and signs the admin out on this device.
import { cookies } from 'next/headers';
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { createClient } from '@/lib/supabase/server';
import { requireModulePermission } from '@/lib/auth';
import { clearActivity } from '@/lib/auth/activity-server';
import { ACTIVE_ORG_COOKIE } from '@/lib/auth/active-org';
import { firstIssue } from '@/lib/auth/schemas';
import {
  BAD_ID,
  activeOrgId,
  bad,
  fromResult,
  good,
  guid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';
import {
  KIOSK_COOKIE,
  approveManySchema,
  approveTimesheet,
  approveTimesheets,
  clearPin,
  clearPinSchema,
  createKiosk,
  createKioskSchema,
  kioskCookieOptions,
  kioskIdSchema,
  locationSettingsSchema,
  parseHoursToMinutes,
  personPeriodSchema,
  reopenSchema,
  reopenTimesheet,
  revokeKiosk,
  setLocationClockSettings,
  setTimeClockSettings,
  timeClockSettingsSchema,
  unlockKiosk,
} from '@/domains/time-clock';

const TIME = '/app/admin/time';

function refresh() {
  revalidatePath(`${TIME}/timesheets`);
  revalidatePath(`${TIME}/payroll`);
  revalidatePath('/app/time');
}

// ---- Timesheets -------------------------------------------------------------------------------

/** "Approve selected" on the timesheet list: one answer per person. */
export async function approveSelectedAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'time_clock', 'admin');
  const parsed = approveManySchema.safeParse({
    location_id: locationId,
    period_start: str(formData, 'period_start').trim(),
    person_ids: formData.getAll('person_id').filter((v): v is string => typeof v === 'string'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await approveTimesheets(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  const approved = result.data.filter(
    (r) => r.result === 'approved' || r.result === 'already_approved',
  );
  const refused = result.data.length - approved.length;
  if (refused === 0) return good(`Approved ${approved.length}.`);
  // The refusal sentences are plain words from the database (no names in them).
  const why = [...new Set(result.data.filter((r) => !approved.includes(r)).map((r) => r.result))];
  return {
    ok: false,
    message: `Approved ${approved.length}. ${refused} not approved: ${why.join('; ')}.`,
  };
}

export async function approveOneAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'time_clock', 'admin');
  const parsed = personPeriodSchema.safeParse({
    location_id: locationId,
    person_id: guid(formData, 'person_id') ?? '',
    period_start: str(formData, 'period_start').trim(),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await approveTimesheet(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Approved.');
}

export async function reopenAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'time_clock', 'admin');
  const parsed = reopenSchema.safeParse({
    location_id: locationId,
    person_id: guid(formData, 'person_id') ?? '',
    period_start: str(formData, 'period_start').trim(),
    reason: str(formData, 'reason'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await reopenTimesheet(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Reopened. You can fix punches now.');
}

// ---- Settings ---------------------------------------------------------------------------------

export async function saveSettingsAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireModulePermission(orgId, null, 'time_clock', 'admin');
  const overtime = parseHoursToMinutes(str(formData, 'overtime_hours'));
  const anchor = str(formData, 'pay_period_anchor').trim();
  const parsed = timeClockSettingsSchema.safeParse({
    pay_period_kind: str(formData, 'pay_period_kind'),
    pay_period_anchor: anchor === '' ? null : anchor,
    week_starts_on: Number(str(formData, 'week_starts_on')),
    weekly_overtime_minutes: overtime,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await setTimeClockSettings(orgId, parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Saved.');
}

function readNumber(formData: FormData, name: string): number | null {
  const text = str(formData, name).trim();
  if (text === '') return null;
  const n = Number(text);
  return Number.isFinite(n) ? n : Number.NaN;
}

export async function saveLocationSettingsAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'time_clock', 'admin');
  const lat = readNumber(formData, 'latitude');
  const lng = readNumber(formData, 'longitude');
  if (Number.isNaN(lat) || Number.isNaN(lng))
    return bad(formData, 'The map point must be numbers.');
  const parsed = locationSettingsSchema.safeParse({
    location_id: locationId,
    geo_mode: str(formData, 'geo_mode'),
    latitude: lat,
    longitude: lng,
    radius_m: Number(str(formData, 'radius_m')),
    phone_clock_in: formData.get('phone_clock_in') === 'yes',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await setLocationClockSettings(parsed.data);
  if (result.ok) revalidatePath(`${TIME}/settings`);
  return fromResult(formData, result, 'Saved.');
}

// ---- PINs and kiosks --------------------------------------------------------------------------

export async function clearPinAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'time_clock', 'admin');
  const parsed = clearPinSchema.safeParse({ person_id: guid(formData, 'person_id') ?? '' });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await clearPin(parsed.data.person_id);
  if (result.ok) revalidatePath(`${TIME}/kiosks`);
  return fromResult(formData, result, 'PIN cleared. They can set a new one on their phone.');
}

/**
 * "Make this device a kiosk": creates the kiosk, puts its one-time token in the rr_kiosk cookie
 * (httpOnly, SameSite=Strict, only sent under /kiosk, 400 days), signs the admin out on this
 * device and opens /kiosk. The token is never returned to the page and never logged.
 */
export async function setUpKioskAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'time_clock', 'admin');
  const parsed = createKioskSchema.safeParse({
    location_id: locationId,
    name: str(formData, 'name'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await createKiosk(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  const jar = await cookies();
  jar.set(KIOSK_COOKIE, result.data.token, kioskCookieOptions());
  const supabase = await createClient();
  const { error: signOutError } = await supabase.auth.signOut();
  if (signOutError) {
    // Never leave an admin's session on a shared tablet: drop the auth cookies by hand.
    for (const c of jar.getAll()) if (c.name.startsWith('sb-')) jar.delete(c.name);
  }
  jar.delete(ACTIVE_ORG_COOKIE);
  await clearActivity();
  redirect('/kiosk');
}

export async function revokeKioskAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'time_clock', 'admin');
  const parsed = kioskIdSchema.safeParse({ kiosk_id: guid(formData, 'kiosk_id') ?? '' });
  if (!parsed.success) return { ok: false, message: firstIssue(parsed.error) };
  const result = await revokeKiosk(parsed.data.kiosk_id);
  if (result.ok) revalidatePath(`${TIME}/kiosks`);
  return fromResult(formData, result, 'This kiosk is switched off for good.');
}

export async function unlockKioskAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'time_clock', 'admin');
  const parsed = kioskIdSchema.safeParse({ kiosk_id: guid(formData, 'kiosk_id') ?? '' });
  if (!parsed.success) return { ok: false, message: firstIssue(parsed.error) };
  const result = await unlockKiosk(parsed.data.kiosk_id);
  if (result.ok) revalidatePath(`${TIME}/kiosks`);
  return fromResult(formData, result, 'Unlocked.');
}
