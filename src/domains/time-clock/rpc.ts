// TYPES: the slice 5e RPCs are not in src/lib/supabase/database.types.ts until the migration
// 20261220000100 lands and the types are regenerated. Until then every slice 5e call goes through
// `callRpc`, which accepts any function name and returns unknown rows, and the row shapes below
// are written by hand from docs/plans/timesheets-and-kiosk.md. After regenerating: delete this
// file, call `supabase.rpc(...)` directly and take the row types from `Database['public']['Functions']`.
import type { DbErrorLike } from '@/lib/db-errors';

type Reply = { data: unknown; error: DbErrorLike | null };
type Untyped = { rpc: (name: string, args?: Record<string, unknown>) => PromiseLike<Reply> };

/** Calls an RPC by name with no generated types (see the TYPES note above). */
export async function callRpc(
  client: unknown,
  name: string,
  args: Record<string, unknown> = {},
): Promise<Reply> {
  return (client as Untyped).rpc(name, args);
}

/** Rows of a table-returning RPC (an empty list for nothing). */
export function rowsOf<T>(data: unknown): T[] {
  return Array.isArray(data) ? (data as T[]) : data == null ? [] : [data as T];
}

export function firstOf<T>(data: unknown): T | null {
  return rowsOf<T>(data)[0] ?? null;
}

// TYPES: hand-written row shapes (section 4 of the plan).
export type PayPeriodKindText = 'weekly' | 'biweekly' | 'semimonthly' | 'monthly';

export type TimeClockSettings = {
  pay_period_kind: PayPeriodKindText;
  pay_period_anchor: string | null;
  week_starts_on: number;
  weekly_overtime_minutes: number | null;
  is_default: boolean;
};

export type LocationClockSettings = {
  geo_mode: 'off' | 'record' | 'require';
  radius_m: number;
  phone_clock_in: boolean;
  latitude: number | null;
  longitude: number | null;
};

export type PayPeriod = { starts_on: string; ends_on: string; is_current?: boolean };

export type TimesheetSummaryRow = {
  person_id: string;
  first_name: string | null;
  last_name: string | null;
  preferred_name: string | null;
  employee_number: string | null;
  punch_count: number;
  open_punches: number;
  worked_minutes: number;
  break_minutes: number;
  regular_minutes: number;
  overtime_minutes: number;
  edited_count: number;
  off_site_count: number;
  status: 'open' | 'confirmed' | 'approved';
  confirmed_at: string | null;
  approved_at: string | null;
  approved_by_name: string | null;
  changed_since_approval: boolean;
};

export type TimesheetPunchRow = {
  punch_id: string;
  local_date: string;
  clock_in_at: string;
  clock_out_at: string | null;
  break_minutes: number;
  worked_minutes: number | null;
  overtime_minutes: number | null;
  source: string;
  edited: boolean;
  clock_in_geo: string | null;
  clock_out_geo: string | null;
  off_site: boolean | null;
  kiosk_name: string | null;
  late: boolean;
  early_out: boolean;
  missed_clock_out: boolean;
  unscheduled: boolean;
};

export type TimesheetHeader = {
  status: 'open' | 'confirmed' | 'approved';
  period_start: string;
  period_end: string;
  worked_minutes: number;
  break_minutes: number;
  regular_minutes: number;
  overtime_minutes: number;
  punch_count: number;
  open_punches: number;
  confirmed_at: string | null;
  approved_at: string | null;
  approved_by_name: string | null;
  location_timezone: string | null;
};

export type MyTimesheetRow = {
  location_id: string;
  location_name: string;
  location_timezone: string | null;
  worked_minutes: number;
  break_minutes: number;
  regular_minutes: number;
  overtime_minutes: number;
  punch_count: number;
  open_punches?: number;
  status: 'open' | 'confirmed' | 'approved';
  can_confirm: boolean;
};

export type ApproveResultRow = { person_id: string; result: string };

export type PayrollRow = {
  location_id?: string | null;
  location_name: string;
  person_id?: string | null;
  first_name: string | null;
  last_name: string | null;
  preferred_name: string | null;
  employee_number: string | null;
  regular_minutes: number;
  overtime_minutes: number;
  break_minutes: number;
  worked_minutes: number;
  status: 'open' | 'confirmed' | 'approved';
  approved_by_name: string | null;
  approved_at: string | null;
  open_punches: number;
};

export type PinStatus = { has_pin: boolean; locked_until: string | null; set_at: string | null };

export type PinPerson = {
  person_id: string;
  first_name: string | null;
  last_name: string | null;
  preferred_name: string | null;
  has_pin: boolean;
  locked_until: string | null;
};

export type KioskListRow = {
  id: string;
  name: string;
  created_by_name: string | null;
  created_at: string;
  last_used_at: string | null;
  locked_until: string | null;
  revoked_at: string | null;
};
