// TYPES: every call here goes through callRpc until database.types.ts has the slice 5e functions
// (see rpc.ts). Slice 5e services: settings, timesheets, payroll, PINs and kiosks for a signed-in
// person. Every change is an RPC that checks permission in its body; these functions only send
// validated input. A reopen reason, a PIN and a kiosk token are never logged here.
import { createClient } from '@/lib/supabase/server';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import {
  callRpc,
  firstOf,
  rowsOf,
  type ApproveResultRow,
  type KioskListRow,
  type LocationClockSettings,
  type MyTimesheetRow,
  type PayPeriod,
  type PayrollRow,
  type PinPerson,
  type PinStatus,
  type TimeClockSettings,
  type TimesheetHeader,
  type TimesheetPunchRow,
  type TimesheetSummaryRow,
} from './rpc';
import { payrollFileSchema } from './timesheet-schemas';
import type {
  ApproveMany,
  CreateKiosk,
  LocationSettingsInput,
  PayrollFile,
  PayrollFileQuery,
  PayrollQuery,
  PeriodQuery,
  PersonPeriod,
  Reopen,
  TimeClockSettingsInput,
} from './timesheet-schemas';

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

// ---- Pay periods and settings -----------------------------------------------------------------

export async function getPayPeriodsNear(orgId: string, date: string): Promise<Result<PayPeriod[]>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'pay_periods_near', { p_organization_id: orgId, p_date: date });
  return done(r.error, rowsOf<PayPeriod>(r.data));
}

export async function getPayPeriodFor(
  orgId: string,
  date: string,
): Promise<Result<PayPeriod | null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'pay_period_for', { p_organization_id: orgId, p_date: date });
  return done(r.error, firstOf<PayPeriod>(r.data));
}

export async function getTimeClockSettings(
  orgId: string,
): Promise<Result<TimeClockSettings | null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'time_clock_settings_get', { p_organization_id: orgId });
  return done(r.error, firstOf<TimeClockSettings>(r.data));
}

export async function setTimeClockSettings(
  orgId: string,
  input: TimeClockSettingsInput,
): Promise<Result<null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'set_time_clock_settings', {
    p_organization_id: orgId,
    p_pay_period_kind: input.pay_period_kind,
    p_pay_period_anchor: input.pay_period_anchor,
    p_week_starts_on: input.week_starts_on,
    p_weekly_overtime_minutes: input.weekly_overtime_minutes,
  });
  return done(r.error, null);
}

/** latitude and longitude come back only for a time_clock admin at the location. */
export async function getLocationClockSettings(
  locationId: string,
): Promise<Result<LocationClockSettings | null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'time_clock_location_settings_get', {
    p_location_id: locationId,
  });
  return done(r.error, firstOf<LocationClockSettings>(r.data));
}

export async function setLocationClockSettings(
  input: LocationSettingsInput,
): Promise<Result<null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'set_time_clock_location_settings', {
    p_location_id: input.location_id,
    p_geo_mode: input.geo_mode,
    p_latitude: input.latitude,
    p_longitude: input.longitude,
    p_radius_m: input.radius_m,
    p_phone_clock_in: input.phone_clock_in,
  });
  return done(r.error, null);
}

// ---- Timesheets -------------------------------------------------------------------------------

export async function getTimesheetSummary(q: PeriodQuery): Promise<Result<TimesheetSummaryRow[]>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'timesheet_summary', {
    p_location_id: q.location_id,
    p_period_start: q.period_start,
  });
  return done(r.error, rowsOf<TimesheetSummaryRow>(r.data));
}

export async function getTimesheetDetail(q: PersonPeriod): Promise<Result<TimesheetPunchRow[]>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'timesheet_detail', {
    p_location_id: q.location_id,
    p_person_id: q.person_id,
    p_period_start: q.period_start,
  });
  return done(r.error, rowsOf<TimesheetPunchRow>(r.data));
}

export async function getTimesheetStatus(q: PersonPeriod): Promise<Result<TimesheetHeader | null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'timesheet_status', {
    p_location_id: q.location_id,
    p_person_id: q.person_id,
    p_period_start: q.period_start,
  });
  return done(r.error, firstOf<TimesheetHeader>(r.data));
}

export async function listMyTimesheets(periodStart: string): Promise<Result<MyTimesheetRow[]>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'my_timesheets', { p_period_start: periodStart });
  return done(r.error, rowsOf<MyTimesheetRow>(r.data));
}

export async function confirmTimesheet(q: PeriodQuery): Promise<Result<null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'confirm_timesheet', {
    p_location_id: q.location_id,
    p_period_start: q.period_start,
  });
  return done(r.error, null);
}

export async function approveTimesheet(q: PersonPeriod): Promise<Result<null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'approve_timesheet', {
    p_location_id: q.location_id,
    p_person_id: q.person_id,
    p_period_start: q.period_start,
  });
  return done(r.error, null);
}

/** One answer per person: `approved`, `already_approved`, or the plain refusal. */
export async function approveTimesheets(q: ApproveMany): Promise<Result<ApproveResultRow[]>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'approve_timesheets', {
    p_location_id: q.location_id,
    p_period_start: q.period_start,
    p_person_ids: q.person_ids,
  });
  return done(r.error, rowsOf<ApproveResultRow>(r.data));
}

export async function reopenTimesheet(q: Reopen): Promise<Result<null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'reopen_timesheet', {
    p_location_id: q.location_id,
    p_person_id: q.person_id,
    p_period_start: q.period_start,
    p_reason: q.reason.trim(),
  });
  return done(r.error, null);
}

export async function getPayrollReport(
  orgId: string,
  q: PayrollQuery,
): Promise<Result<PayrollRow[]>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'payroll_report', {
    p_organization_id: orgId,
    p_location_id: q.location_id,
    p_period_start: q.period_start,
  });
  return done(r.error, rowsOf<PayrollRow>(r.data));
}

/** The rows of a payroll file. The database writes the audit row in the same call. */
export async function getPayrollFile(
  orgId: string,
  q: PayrollFileQuery,
): Promise<Result<PayrollFile>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'payroll_export', {
    p_organization_id: orgId,
    p_location_id: q.location_id,
    p_period_start: q.period_start,
    p_layout: q.layout,
    p_format: q.format,
    p_include_unapproved: q.include_unapproved,
  });
  if (r.error) return failure(r.error);
  const parsed = payrollFileSchema.safeParse(r.data);
  return parsed.success ? ok(parsed.data) : failure(null);
}

// ---- PINs -------------------------------------------------------------------------------------

export async function setMyPin(orgId: string, pin: string): Promise<Result<null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'set_my_time_clock_pin', {
    p_organization_id: orgId,
    p_pin: pin,
  });
  return done(r.error, null);
}

export async function getMyPinStatus(orgId: string): Promise<Result<PinStatus | null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'my_time_clock_pin', { p_organization_id: orgId });
  return done(r.error, firstOf<PinStatus>(r.data));
}

export async function clearPin(personId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'clear_time_clock_pin', { p_person_id: personId });
  return done(r.error, null);
}

export async function listPinPeople(locationId: string): Promise<Result<PinPerson[]>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'time_clock_pin_people', { p_location_id: locationId });
  return done(r.error, rowsOf<PinPerson>(r.data));
}

// ---- Kiosks (admin side) ----------------------------------------------------------------------

/** The token comes back once. The caller puts it in the device cookie and nowhere else. */
export async function createKiosk(
  input: CreateKiosk,
): Promise<Result<{ kiosk_id: string; token: string }>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'create_time_clock_kiosk', {
    p_location_id: input.location_id,
    p_name: input.name,
  });
  if (r.error) return failure(r.error);
  const row = firstOf<{ kiosk_id: string; token: string }>(r.data);
  return row ? ok(row) : failure(null);
}

export async function listKiosks(locationId: string): Promise<Result<KioskListRow[]>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'time_clock_kiosks_list', { p_location_id: locationId });
  return done(r.error, rowsOf<KioskListRow>(r.data));
}

export async function revokeKiosk(kioskId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'revoke_time_clock_kiosk', { p_kiosk_id: kioskId });
  return done(r.error, null);
}

export async function unlockKiosk(kioskId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const r = await callRpc(supabase, 'unlock_time_clock_kiosk', { p_kiosk_id: kioskId });
  return done(r.error, null);
}
