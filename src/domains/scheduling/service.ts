// Scheduling services: bookings, weekly series, free spaces, booking task templates, coverage
// rules and coverage gaps. Reads go through the caller's session client, so RLS decides what is
// visible. Every change is a database RPC (no table write exists for tenants). A contact name and
// note are personal free text: no tenant can select those columns (20261211000200); they are read
// only through booking_contact (facility_schedule edit) for the booking detail page, never logged.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows } from '@/lib/paging';
import type {
  BookingCreate,
  BookingUpdate,
  CoverageRuleSave,
  FreeSpacesQuery,
  SeriesCancel,
  SeriesCreate,
  TaskTemplateSave,
} from './schemas';
import type { SeriesOutcome } from './logic';
import type {
  BookingPublicTitle,
  PublicLinkKind,
  PublicLinkOptions,
  PublicLinkTarget,
  SeriesPublicTitle,
} from './public-links';
import type { BookingMove } from './schemas';

export type BookingRow = Pick<
  Tables<'bookings'>,
  | 'id'
  | 'location_id'
  | 'space_id'
  | 'series_id'
  | 'title'
  | 'kind'
  | 'start_at'
  | 'end_at'
  | 'setup_minutes'
  | 'cleanup_minutes'
  | 'status'
  | 'source'
  | 'import_clash'
>;
/**
 * The detail page also reads whether hours were overridden, when it was cancelled and, for an
 * imported booking, the source it came from (the name comes from import_schedule_status).
 */
export type BookingDetail = BookingRow &
  Pick<Tables<'bookings'>, 'hours_override' | 'cancelled_at' | 'import_source_id' | 'public_title'>;
/** A booking's contact: only for facility_schedule editors, through booking_contact. */
export type BookingContact = { contact_name: string | null; contact_note: string | null };
export type SeriesRow = Pick<
  Tables<'booking_series'>,
  | 'id'
  | 'location_id'
  | 'space_id'
  | 'title'
  | 'kind'
  | 'days_of_week'
  | 'start_time'
  | 'duration_minutes'
  | 'starts_on'
  | 'ends_on'
  | 'booking_count'
  | 'cancelled_from'
>;
export type TaskTemplateRow = Pick<
  Tables<'booking_task_templates'>,
  | 'id'
  | 'location_id'
  | 'booking_kind'
  | 'task_template_id'
  | 'anchor'
  | 'offset_minutes'
  | 'archived_at'
>;
export type CoverageRuleRow = Pick<
  Tables<'coverage_rules'>,
  | 'id'
  | 'location_id'
  | 'position_id'
  | 'min_staff'
  | 'booking_kind'
  | 'space_id'
  | 'space_kind_id'
  | 'archived_at'
>;
export type FreeSpace = {
  space_id: string;
  space_name: string;
  parent_space_id: string | null;
  space_kind_id: string;
  capacity: number | null;
};
export type CoverageGap = {
  booking_id: string;
  space_id: string;
  kind: string;
  start_at: string;
  end_at: string;
  position_id: string;
  required: number;
  scheduled: number;
};

const BOOKING_COLUMNS =
  'id, location_id, space_id, series_id, title, kind, start_at, end_at, setup_minutes, cleanup_minutes, status, source, import_clash';
// Never contact_name or contact_note (and never *): authenticated cannot select those columns.
const DETAIL_COLUMNS = `${BOOKING_COLUMNS}, hours_override, cancelled_at, import_source_id, public_title`;
const SERIES_COLUMNS =
  'id, location_id, space_id, title, kind, days_of_week, start_time, duration_minutes, starts_on, ends_on, booking_count, cancelled_from';
const TEMPLATE_COLUMNS =
  'id, location_id, booking_kind, task_template_id, anchor, offset_minutes, archived_at';
const RULE_COLUMNS =
  'id, location_id, position_id, min_staff, booking_kind, space_id, space_kind_id, archived_at';

/** The longest setup or cleanup (240 minutes): a booking this far outside a window may still hold it. */
const BUFFER_SLACK_MS = 240 * 60_000;

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

/** Text a person typed, trimmed; blank means none. */
function clean(value: string | null | undefined): string | null {
  const t = (value ?? '').trim();
  return t === '' ? null : t;
}

// ---- reads ----

/**
 * Confirmed bookings of one location whose booked time or buffers touch [start, end), by start
 * time. Cancelled bookings are left out. Paged in chunks, so nothing is truncated at 1000 rows.
 */
export async function listBookings(
  orgId: string,
  locationId: string,
  range: { start: string; end: string },
): Promise<Result<BookingRow[]>> {
  const supabase = await createClient();
  const from = new Date(Date.parse(range.start) - BUFFER_SLACK_MS).toISOString();
  const to = new Date(Date.parse(range.end) + BUFFER_SLACK_MS).toISOString();
  return fetchAllRows<BookingRow>((lo, hi) =>
    supabase
      .from('bookings')
      .select(BOOKING_COLUMNS)
      .eq('organization_id', orgId)
      .eq('location_id', locationId)
      .eq('status', 'confirmed')
      .lt('start_at', to)
      .gt('end_at', from)
      .order('start_at')
      .order('id')
      .range(lo, hi),
  );
}

/** One booking (without its contact), or null when it is not visible to the caller. */
export async function getBooking(orgId: string, id: string): Promise<Result<BookingDetail | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('bookings')
    .select(DETAIL_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, (data as BookingDetail | null) ?? null);
}

/**
 * The contact name and note of a booking. Only for facility_schedule >= edit at its location: the
 * database refuses anyone else (42501), so call it only for people who can edit the booking.
 */
export async function getBookingContact(bookingId: string): Promise<Result<BookingContact>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('booking_contact', { p_booking_id: bookingId });
  if (error) return failure(error);
  const row = data?.[0];
  return ok({ contact_name: row?.contact_name ?? null, contact_note: row?.contact_note ?? null });
}

export async function getSeries(orgId: string, id: string): Promise<Result<SeriesRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('booking_series')
    .select(SERIES_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, (data as SeriesRow | null) ?? null);
}

/** Booking task templates of a location (facility schedule admins only; RLS decides). */
export async function listBookingTaskTemplates(
  orgId: string,
  locationId: string,
  includeArchived = false,
): Promise<Result<TaskTemplateRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<TaskTemplateRow>((from, to) => {
    let q = supabase
      .from('booking_task_templates')
      .select(TEMPLATE_COLUMNS)
      .eq('organization_id', orgId)
      .eq('location_id', locationId);
    if (!includeArchived) q = q.is('archived_at', null);
    return q.order('booking_kind').order('created_at').order('id').range(from, to);
  });
}

export async function listCoverageRules(
  orgId: string,
  locationId: string,
  includeArchived = false,
): Promise<Result<CoverageRuleRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<CoverageRuleRow>((from, to) => {
    let q = supabase
      .from('coverage_rules')
      .select(RULE_COLUMNS)
      .eq('organization_id', orgId)
      .eq('location_id', locationId);
    if (!includeArchived) q = q.is('archived_at', null);
    return q.order('created_at').order('id').range(from, to);
  });
}

/** Active spaces free for the whole time (setup and cleanup included), from find_free_spaces. */
export async function findFreeSpaces(input: FreeSpacesQuery): Promise<Result<FreeSpace[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('find_free_spaces', {
    p_location_id: input.location_id,
    p_start: input.start_at,
    p_end: input.end_at,
    p_setup_minutes: input.setup_minutes ?? 0,
    p_cleanup_minutes: input.cleanup_minutes ?? 0,
  });
  return done(error, (data ?? []) as FreeSpace[]);
}

/** Bookings short of staff in a window (at most 31 days): ids, kind, times and counts, no title. */
export async function coverageGaps(
  locationId: string,
  window: { from: string; to: string },
): Promise<Result<CoverageGap[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('coverage_gaps', {
    p_location_id: locationId,
    p_from: window.from,
    p_to: window.to,
  });
  return done(error, (data ?? []) as CoverageGap[]);
}

// ---- bookings ----

/** Book a space. A repeat with the same submission id returns the first booking's id. */
export async function createBooking(input: BookingCreate): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('create_booking', {
    p_location_id: input.location_id,
    p_space_id: input.space_id,
    p_title: input.title.trim(),
    p_kind: input.kind,
    p_start_at: input.start_at,
    p_end_at: input.end_at,
    p_client_submission_id: input.client_submission_id,
    p_setup_minutes: input.setup_minutes,
    p_cleanup_minutes: input.cleanup_minutes,
    p_contact_name: clean(input.contact_name),
    p_contact_note: clean(input.contact_note),
    p_override: input.override === true,
  });
  return done(error, data as string);
}

/** Move, resize or retitle. A full replace: send every field (a blank contact clears it). */
export async function updateBooking(input: BookingUpdate): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('update_booking', {
    p_booking_id: input.booking_id,
    p_space_id: input.space_id,
    p_title: input.title.trim(),
    p_start_at: input.start_at,
    p_end_at: input.end_at,
    p_setup_minutes: input.setup_minutes,
    p_cleanup_minutes: input.cleanup_minutes,
    p_contact_name: clean(input.contact_name),
    p_contact_note: clean(input.contact_note),
    p_override: input.override === true,
  });
  return done(error, null);
}

export async function cancelBooking(bookingId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('cancel_booking', { p_booking_id: bookingId });
  return done(error, null);
}

/**
 * Book every date of a weekly pattern in one go. `series_id` is null when nothing was written
 * (a clash or a closed date without skip mode; no date left with it). Dates whose start time a
 * clock change skips or repeats are never booked and come back in `dst_dates`. Same submission id:
 * same answer.
 */
export async function createBookingSeries(input: SeriesCreate): Promise<Result<SeriesOutcome>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('create_booking_series', {
    p_location_id: input.location_id,
    p_space_id: input.space_id,
    p_title: input.title.trim(),
    p_kind: input.kind,
    p_days_of_week: input.days_of_week,
    p_start_time: input.start_time,
    p_duration_minutes: input.duration_minutes,
    p_starts_on: input.starts_on,
    p_ends_on: input.ends_on,
    p_client_submission_id: input.client_submission_id,
    p_setup_minutes: input.setup_minutes,
    p_cleanup_minutes: input.cleanup_minutes,
    p_contact_name: clean(input.contact_name),
    p_contact_note: clean(input.contact_note),
    p_skip_conflicts: input.skip_conflicts === true,
    p_override: input.override === true,
  });
  if (error) return failure(error);
  const row = data?.[0];
  if (!row) {
    return ok({
      series_id: null,
      booking_count: 0,
      clash_dates: [],
      closed_dates: [],
      dst_dates: [],
    });
  }
  return ok({
    series_id: row.series_id,
    booking_count: row.booking_count,
    clash_dates: row.clash_dates ?? [],
    closed_dates: row.closed_dates ?? [],
    dst_dates: row.dst_dates ?? [],
  });
}

/** Cancels the series' bookings that have not ended, from a local date on. Returns how many. */
export async function cancelBookingSeries(input: SeriesCancel): Promise<Result<number>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('cancel_booking_series', {
    p_series_id: input.series_id,
    p_from: input.from,
  });
  return done(error, typeof data === 'number' ? data : 0);
}

// ---- configuration (facility_schedule = admin) ----

export async function saveBookingTaskTemplate(input: TaskTemplateSave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_booking_task_template', {
    p_location_id: input.location_id,
    p_booking_kind: input.booking_kind,
    p_task_template_id: input.task_template_id,
    p_anchor: input.anchor,
    p_offset_minutes: input.offset_minutes,
    p_booking_task_template_id: input.booking_task_template_id ?? null,
  });
  return done(error, data as string);
}

export async function archiveBookingTaskTemplate(
  id: string,
  archived: boolean,
): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_booking_task_template', {
    p_booking_task_template_id: id,
    p_archived: archived,
  });
  return done(error, null);
}

export async function saveCoverageRule(input: CoverageRuleSave): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_coverage_rule', {
    p_location_id: input.location_id,
    p_position_id: input.position_id,
    p_min_staff: input.min_staff,
    p_booking_kind: input.booking_kind ?? null,
    p_space_id: input.space_id ?? null,
    p_space_kind_id: input.space_kind_id ?? null,
    p_rule_id: input.rule_id ?? null,
  });
  return done(error, data as string);
}

export async function archiveCoverageRule(id: string, archived: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_coverage_rule', {
    p_rule_id: id,
    p_archived: archived,
  });
  return done(error, null);
}

// ---- Phase 8: drag moves, public names, public links (20261225000100) ----

/**
 * A drag in the day view: the new space and time only. move_booking keeps every other field
 * (title, setup, cleanup, contact, public name) from the row it locks, then runs update_booking,
 * so every booking rule applies. The contact never passes through the app.
 */
export async function moveBooking(input: BookingMove): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('move_booking', {
    p_booking_id: input.booking_id,
    p_space_id: input.space_id,
    p_start_at: input.start_at,
    p_end_at: input.end_at,
  });
  return done(error, null);
}

/** The public name of one booking (null shows "Booked"). */
export async function setBookingPublicTitle(input: BookingPublicTitle): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_booking_public_title', {
    p_booking_id: input.booking_id,
    p_public_title: input.public_title,
  });
  return done(error, null);
}

/** The public name of a weekly booking and its confirmed bookings that have not ended. */
export async function setSeriesPublicTitle(input: SeriesPublicTitle): Promise<Result<number>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('set_booking_series_public_title', {
    p_series_id: input.series_id,
    p_public_title: input.public_title,
  });
  return done(error, (data as number | null) ?? 0);
}

export type PublicLinkRow = Pick<
  Tables<'facility_public_links'>,
  | 'id'
  | 'location_id'
  | 'kind'
  | 'turned_on'
  | 'show_public_titles'
  | 'days_ahead'
  | 'issued_at'
  | 'turned_off_at'
>;
// Never token_hash (no API role can select it) and never *.
const LINK_COLUMNS =
  'id, location_id, kind, turned_on, show_public_titles, days_ahead, issued_at, turned_off_at';

/** A location's public links (facility_schedule admins; RLS decides). */
export async function listPublicLinks(
  orgId: string,
  locationId: string,
): Promise<Result<PublicLinkRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('facility_public_links')
    .select(LINK_COLUMNS)
    .eq('organization_id', orgId)
    .eq('location_id', locationId)
    .order('kind');
  return done(error, (data ?? []) as PublicLinkRow[]);
}

/** Turns a link on with a new token, or rotates it. Returns the token: the only time it is shown. */
export async function issuePublicLink(input: PublicLinkTarget): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('issue_public_link', {
    p_location_id: input.location_id,
    p_kind: input.kind,
  });
  return done(error, data as string);
}

export async function turnOffPublicLink(input: PublicLinkTarget): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('turn_off_public_link', {
    p_location_id: input.location_id,
    p_kind: input.kind,
  });
  return done(error, null);
}

export async function setPublicLinkOptions(input: PublicLinkOptions): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_public_link_options', {
    p_location_id: input.location_id,
    p_kind: input.kind as PublicLinkKind,
    p_show_public_titles: input.show_public_titles,
    p_days_ahead: input.days_ahead,
  });
  return done(error, null);
}
