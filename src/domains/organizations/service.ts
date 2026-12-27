// Organizations domain services: organizations, settings, locations.
// Reads and writes go through the caller's session client, so RLS decides what is allowed.
// Each function returns a Result with a plain-language message on failure.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, requireChanged, type Result } from '@/lib/db-errors';
import { fetchAllRows, fetchClampedPage, type Paged } from '@/lib/paging';
import type {
  LocationCreate,
  LocationModuleInput,
  LocationUpdate,
  OrganizationSettingsUpdate,
  OrganizationUpdate,
} from './schemas';

export type Location = Pick<
  Tables<'locations'>,
  'id' | 'name' | 'code' | 'timezone' | 'address' | 'phone' | 'archived_at'
>;
export type OrganizationSummary = Pick<Tables<'organizations'>, 'id' | 'name'>;
export type OrganizationSettings = Pick<
  Tables<'organization_settings'>,
  'default_timezone' | 'week_starts_on'
>;

const LOCATION_COLUMNS = 'id, name, code, timezone, address, phone, archived_at';
const LOCATION_CONFLICT = 'A location with that name or code already exists.';

/** One page of locations, archived ones last. */
export async function listLocations(orgId: string, page: number): Promise<Result<Paged<Location>>> {
  const supabase = await createClient();
  return fetchClampedPage(page, (from, to) =>
    supabase
      .from('locations')
      .select(LOCATION_COLUMNS, { count: 'exact' })
      .eq('organization_id', orgId)
      .order('archived_at', { ascending: true, nullsFirst: true })
      .order('name')
      .order('id')
      .range(from, to),
  );
}

/** Every location, for pickers and name lookups. Read in chunks, never truncated. */
export async function listAllLocations(
  orgId: string,
  options: { includeArchived?: boolean } = {},
): Promise<Result<Location[]>> {
  const supabase = await createClient();
  return fetchAllRows<Location>((from, to) => {
    const q = supabase.from('locations').select(LOCATION_COLUMNS).eq('organization_id', orgId);
    return (options.includeArchived ? q : q.is('archived_at', null))
      .order('name')
      .order('id')
      .range(from, to);
  });
}

export async function getLocation(orgId: string, id: string): Promise<Result<Location | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('locations')
    .select(LOCATION_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  if (error) return failure(error);
  return ok(data);
}

export async function createLocation(input: LocationCreate): Promise<Result<{ id: string }>> {
  const supabase = await createClient();
  const { data, error } = await supabase.from('locations').insert(input).select('id').single();
  if (error) return failure(error, { unique: LOCATION_CONFLICT });
  return ok({ id: data.id });
}

export async function updateLocation(
  orgId: string,
  id: string,
  patch: LocationUpdate,
): Promise<Result<number>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('locations')
    .update(patch)
    .eq('organization_id', orgId)
    .eq('id', id)
    .select('id');
  if (error) return failure(error, { unique: LOCATION_CONFLICT });
  return requireChanged(data);
}

export function setLocationArchived(
  orgId: string,
  id: string,
  archived: boolean,
): Promise<Result<number>> {
  return updateLocation(orgId, id, { archived_at: archived ? new Date().toISOString() : null });
}

export async function getOrganization(orgId: string): Promise<Result<OrganizationSummary | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('organizations')
    .select('id, name')
    .eq('id', orgId)
    .maybeSingle();
  if (error) return failure(error);
  return ok(data);
}

export async function getOrganizationSettings(
  orgId: string,
): Promise<Result<OrganizationSettings | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('organization_settings')
    .select('default_timezone, week_starts_on')
    .eq('organization_id', orgId)
    .maybeSingle();
  if (error) return failure(error);
  return ok(data);
}

export async function updateOrganization(
  orgId: string,
  patch: OrganizationUpdate,
): Promise<Result<number>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('organizations')
    .update(patch)
    .eq('id', orgId)
    .select('id');
  if (error) return failure(error);
  return requireChanged(data);
}

export async function updateOrganizationSettings(
  orgId: string,
  patch: OrganizationSettingsUpdate,
): Promise<Result<number>> {
  const supabase = await createClient();
  const { settings, ...rest } = patch;
  const { data, error } = await supabase
    .from('organization_settings')
    .update({
      ...rest,
      ...(settings === undefined
        ? {}
        : { settings: settings as Tables<'organization_settings'>['settings'] }),
    })
    .eq('organization_id', orgId)
    .select('id');
  if (error) return failure(error);
  return requireChanged(data);
}

/** The two staffing switches kept in organization_settings.settings.staffing (both default to off). */
export type StaffingSwitches = { auto_approve_swaps: boolean; first_come_open_shifts: boolean };

export async function getStaffingSwitches(orgId: string): Promise<Result<StaffingSwitches>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('organization_settings')
    .select('settings')
    .eq('organization_id', orgId)
    .maybeSingle();
  if (error) return failure(error);
  const raw = (data?.settings ?? {}) as Record<string, unknown>;
  const staffing = (raw.staffing ?? {}) as Record<string, unknown>;
  return ok({
    auto_approve_swaps: staffing.auto_approve_swaps === true,
    first_come_open_shifts: staffing.first_come_open_shifts === true,
  });
}

/** Changes only the two staffing switches, in one database call (other settings are untouched). */
export async function updateStaffingSwitches(
  orgId: string,
  switches: StaffingSwitches,
): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_staffing_switches', {
    p_organization_id: orgId,
    p_auto_approve_swaps: switches.auto_approve_swaps,
    p_first_come_open_shifts: switches.first_come_open_shifts,
  });
  return error ? failure(error) : ok(null);
}

/** Modules turned off at a location. No row means on, so only the rows that say off matter. */
export async function listDisabledModules(
  orgId: string,
  locationId: string,
): Promise<Result<string[]>> {
  const supabase = await createClient();
  const rows = await fetchAllRows<{ module_key: string }>((from, to) =>
    supabase
      .from('location_modules')
      .select('module_key')
      .eq('organization_id', orgId)
      .eq('location_id', locationId)
      .eq('enabled', false)
      .order('module_key')
      .range(from, to),
  );
  return rows.ok ? ok(rows.data.map((r) => r.module_key)) : rows;
}

/** Turns a module on or off at one location. Turning one off hides its data and refuses writes; it deletes nothing. */
export async function setLocationModule(input: LocationModuleInput): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_location_module', {
    p_location_id: input.location_id,
    p_module_key: input.module_key,
    p_enabled: input.enabled,
  });
  return error ? failure(error) : ok(null);
}

/**
 * What needs attention at one location, for the admin home. One RPC (`admin_attention`) that
 * counts rows of several domains for the caller; each count is null when the caller lacks the
 * level to see it. It lives here because it is about a location and it never reads another
 * domain's tables from this code: the database does the counting. Counts only, never text.
 */
export type AdminAttention = {
  overdue_tasks: number | null;
  uncovered_shifts_48h: number | null;
  missed_checklists_today: number | null;
  open_checklists_now: number | null;
  incidents_waiting: number | null;
  accidents_waiting: number | null;
  pending_time_off: number | null;
  pending_swaps_and_claims: number | null;
  handoffs_unread_by_me: number | null;
  over_capacity_today: number | null;
  coverage_gaps_48h: number | null;
  open_urgent_requests: number | null;
  overdue_work_orders: number | null;
  no_shows_today: number | null;
  open_punches_over_16h: number | null;
  audit_destruction_pending: number | null;
  qualifications_expiring_30d: number | null;
  documents_expiring_30d: number | null;
  overdue_invoices: number | null;
  unpriced_bookings: number | null;
  import_sources_failing: number | null;
  out_of_range_readings_today: number | null;
  missed_readings_today: number | null;
  lost_items_past_hold: number | null;
  checkouts_overdue: number | null;
};

export async function getAdminAttention(locationId: string): Promise<Result<AdminAttention>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('admin_attention', { p_location_id: locationId });
  if (error) return failure(error);
  const row = data?.[0];
  if (!row) return ok(emptyAttention());
  // bigint counts arrive as numbers; anything else is treated as "not visible".
  const num = (v: unknown) => (typeof v === 'number' ? v : null);
  return ok({
    overdue_tasks: num(row.overdue_tasks),
    uncovered_shifts_48h: num(row.uncovered_shifts_48h),
    missed_checklists_today: num(row.missed_checklists_today),
    open_checklists_now: num(row.open_checklists_now),
    incidents_waiting: num(row.incidents_waiting),
    accidents_waiting: num(row.accidents_waiting),
    pending_time_off: num(row.pending_time_off),
    pending_swaps_and_claims: num(row.pending_swaps_and_claims),
    handoffs_unread_by_me: num(row.handoffs_unread_by_me),
    over_capacity_today: num(row.over_capacity_today),
    coverage_gaps_48h: num(row.coverage_gaps_48h),
    open_urgent_requests: num(row.open_urgent_requests),
    overdue_work_orders: num(row.overdue_work_orders),
    no_shows_today: num(row.no_shows_today),
    open_punches_over_16h: num(row.open_punches_over_16h),
    audit_destruction_pending: num(row.audit_destruction_pending),
    qualifications_expiring_30d: num(row.qualifications_expiring_30d),
    documents_expiring_30d: num(row.documents_expiring_30d),
    overdue_invoices: num(row.overdue_invoices),
    unpriced_bookings: num(row.unpriced_bookings),
    import_sources_failing: num(row.import_sources_failing),
    out_of_range_readings_today: num(row.out_of_range_readings_today),
    missed_readings_today: num(row.missed_readings_today),
    lost_items_past_hold: num(row.lost_items_past_hold),
    checkouts_overdue: num(row.checkouts_overdue),
  });
}

export function emptyAttention(): AdminAttention {
  return {
    overdue_tasks: null,
    uncovered_shifts_48h: null,
    missed_checklists_today: null,
    open_checklists_now: null,
    incidents_waiting: null,
    accidents_waiting: null,
    pending_time_off: null,
    pending_swaps_and_claims: null,
    handoffs_unread_by_me: null,
    over_capacity_today: null,
    coverage_gaps_48h: null,
    open_urgent_requests: null,
    overdue_work_orders: null,
    no_shows_today: null,
    open_punches_over_16h: null,
    audit_destruction_pending: null,
    qualifications_expiring_30d: null,
    documents_expiring_30d: null,
    overdue_invoices: null,
    unpriced_bookings: null,
    import_sources_failing: null,
    out_of_range_readings_today: null,
    missed_readings_today: null,
    lost_items_past_hold: null,
    checkouts_overdue: null,
  };
}
