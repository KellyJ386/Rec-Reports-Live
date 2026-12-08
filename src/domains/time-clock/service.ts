// Time clock services. Every change is a database RPC (no table write exists for tenants): clock in,
// clock out, fix a punch, add a missed punch. Reads go through the caller's session client: the
// day view and "My time" are RPCs that compute the flags in the database; the open punch and the
// open punches of a location are table reads that RLS limits (your own punches with time_clock
// view, all of a location for a time_clock admin). A fix reason is never logged here.
import { createClient } from '@/lib/supabase/server';
import type { Database } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import type { ClockIn, ClockOut, DayQuery, PunchAdd, PunchFix, RangeQuery } from './schemas';

type Fns = Database['public']['Functions'];
export type DayRow = Fns['time_clock_day']['Returns'][number];
export type MyPunchRow = Fns['my_punches']['Returns'][number];
export type OpenPunch = {
  id: string;
  location_id: string;
  person_id: string;
  shift_id: string | null;
  clock_in_at: string;
};

export type PunchRow = OpenPunch & { clock_out_at: string | null; break_minutes: number };

const OPEN_COLUMNS = 'id, location_id, person_id, shift_id, clock_in_at';
const PUNCH_COLUMNS =
  'id, location_id, person_id, shift_id, clock_in_at, clock_out_at, break_minutes';
/** Open punches listed on the admin screen (one per person at most; names are read 100 at a time). */
export const OPEN_PUNCH_LIMIT = 100;

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

/** Clock in at a location. A repeat with the same submission id returns the first punch. */
export async function clockIn(input: ClockIn): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('clock_in', {
    p_location_id: input.location_id,
    p_shift_id: input.shift_id ?? null,
    p_client_submission_id: input.client_submission_id,
  });
  return done(error, data as string);
}

/** Clock out of the open punch. A repeat with the same submission id returns the same punch. */
export async function clockOut(input: ClockOut): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('clock_out', {
    p_break_minutes: input.break_minutes,
    p_client_submission_id: input.client_submission_id,
  });
  return done(error, data as string);
}

/** Fix another person's punch (time_clock admin there). Returns the fix's id. */
export async function fixPunch(input: PunchFix): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('admin_fix_punch', {
    p_punch_id: input.punch_id,
    p_clock_in_at: input.clock_in_at,
    p_clock_out_at: input.clock_out_at,
    p_break_minutes: input.break_minutes,
    p_reason: input.reason.trim(),
  });
  return done(error, data as string);
}

/** Add a punch someone missed (time_clock admin there; never for yourself). Returns its id. */
export async function addPunch(input: PunchAdd): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('admin_add_punch', {
    p_person_id: input.person_id,
    p_location_id: input.location_id,
    p_clock_in_at: input.clock_in_at,
    p_clock_out_at: input.clock_out_at,
    p_break_minutes: input.break_minutes,
    p_reason: input.reason.trim(),
  });
  return done(error, data as string);
}

/** The shifts and punches of one local day at a location, with their flags (time_clock admin). */
export async function getTimeClockDay(query: DayQuery): Promise<Result<DayRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('time_clock_day', {
    p_location_id: query.location_id,
    p_date: query.date,
  });
  return done(error, (data ?? []) as DayRow[]);
}

/** The caller's own punches between two local dates (at most 31 days), newest first. */
export async function listMyPunches(range: RangeQuery): Promise<Result<MyPunchRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('my_punches', { p_from: range.from, p_to: range.to });
  return done(error, (data ?? []) as MyPunchRow[]);
}

/** The person's open punch, or null. A person has at most one (a unique index). */
export async function getOpenPunch(
  orgId: string,
  personId: string,
): Promise<Result<OpenPunch | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('time_punches')
    .select(OPEN_COLUMNS)
    .eq('organization_id', orgId)
    .eq('person_id', personId)
    .is('clock_out_at', null)
    .maybeSingle();
  return done(error, (data ?? null) as OpenPunch | null);
}

/** The open punches of a location, oldest first (time_clock admin: RLS shows them all). */
export async function listOpenPunches(
  orgId: string,
  locationId: string,
): Promise<Result<OpenPunch[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('time_punches')
    .select(OPEN_COLUMNS)
    .eq('organization_id', orgId)
    .eq('location_id', locationId)
    .is('clock_out_at', null)
    .order('clock_in_at')
    .order('id')
    .limit(OPEN_PUNCH_LIMIT);
  return done(error, (data ?? []) as OpenPunch[]);
}

/** One punch by id, as RLS shows it (your own, or any at a location where you are a time_clock admin). */
export async function getPunch(orgId: string, punchId: string): Promise<Result<PunchRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('time_punches')
    .select(PUNCH_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', punchId)
    .maybeSingle();
  return done(error, (data ?? null) as PunchRow | null);
}
