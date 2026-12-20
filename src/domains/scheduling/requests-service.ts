// Booking request and waitlist services (Phase 8, 20261225000200). Reads go through the caller's
// session client, so RLS decides what is visible: the requester sees their own rows, a
// facility_schedule editor every row at their locations. Every change is an RPC. A request's
// contact name and note cannot be selected by any tenant: they are read only through
// booking_request_contact (editors), never logged. A decline reason is shown to the requester and
// to editors, never logged either.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows } from '@/lib/paging';
import type {
  BookingRequestApprove,
  BookingRequestCreate,
  BookingRequestDecline,
  WaitlistJoin,
} from './requests';

export type BookingRequestRow = Pick<
  Tables<'booking_requests'>,
  | 'id'
  | 'location_id'
  | 'space_id'
  | 'title'
  | 'kind'
  | 'start_at'
  | 'end_at'
  | 'status'
  | 'requested_by_person_id'
  | 'booking_id'
  | 'decided_at'
  | 'decline_reason'
  | 'created_at'
>;
export type WaitlistRow = Pick<
  Tables<'booking_waitlist_entries'>,
  | 'id'
  | 'location_id'
  | 'space_id'
  | 'person_id'
  | 'window_start'
  | 'window_end'
  | 'status'
  | 'created_at'
>;
export type BookingRequestContact = { contact_name: string | null; contact_note: string | null };

// Never contact_name or contact_note (and never *): authenticated cannot select those columns.
const REQUEST_COLUMNS =
  'id, location_id, space_id, title, kind, start_at, end_at, status, requested_by_person_id, booking_id, decided_at, decline_reason, created_at';
const WAITLIST_COLUMNS =
  'id, location_id, space_id, person_id, window_start, window_end, status, created_at';

/** How far back "my requests" looks (older ones stay in the database, not on the page). */
const MY_HISTORY_MS = 60 * 86_400_000;

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

function clean(value: string | null | undefined): string | null {
  const t = (value ?? '').trim();
  return t === '' ? null : t;
}

// ---- reads ----

/** The person's own requests that end after (now - 60 days), newest first. */
export async function listMyBookingRequests(
  orgId: string,
  personId: string,
  nowMs: number,
): Promise<Result<BookingRequestRow[]>> {
  const supabase = await createClient();
  const since = new Date(nowMs - MY_HISTORY_MS).toISOString();
  return fetchAllRows<BookingRequestRow>((from, to) =>
    supabase
      .from('booking_requests')
      .select(REQUEST_COLUMNS)
      .eq('organization_id', orgId)
      .eq('requested_by_person_id', personId)
      .gt('end_at', since)
      .order('start_at', { ascending: false })
      .order('id')
      .range(from, to),
  );
}

/** Requests at a location still waiting and not ended (the editors' queue), soonest first. */
export async function listPendingBookingRequests(
  orgId: string,
  locationId: string,
  nowMs: number,
): Promise<Result<BookingRequestRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<BookingRequestRow>((from, to) =>
    supabase
      .from('booking_requests')
      .select(REQUEST_COLUMNS)
      .eq('organization_id', orgId)
      .eq('location_id', locationId)
      .eq('status', 'pending')
      .gt('end_at', new Date(nowMs).toISOString())
      .order('start_at')
      .order('id')
      .range(from, to),
  );
}

/** The person's own waitlist entries whose window has not ended, soonest first. */
export async function listMyWaitlist(
  orgId: string,
  personId: string,
  nowMs: number,
): Promise<Result<WaitlistRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<WaitlistRow>((from, to) =>
    supabase
      .from('booking_waitlist_entries')
      .select(WAITLIST_COLUMNS)
      .eq('organization_id', orgId)
      .eq('person_id', personId)
      .eq('status', 'waiting')
      .gt('window_end', new Date(nowMs).toISOString())
      .order('window_start')
      .order('id')
      .range(from, to),
  );
}

/** One request, or null when the caller cannot see it (the requester, or an editor there). */
export async function getBookingRequest(
  orgId: string,
  id: string,
): Promise<Result<BookingRequestRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('booking_requests')
    .select(REQUEST_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, (data as BookingRequestRow | null) ?? null);
}

/** A request's contact. Editors only: the database refuses anyone else (42501). */
export async function getBookingRequestContact(
  requestId: string,
): Promise<Result<BookingRequestContact>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('booking_request_contact', {
    p_request_id: requestId,
  });
  if (error) return failure(error);
  const row = data?.[0];
  return ok({ contact_name: row?.contact_name ?? null, contact_note: row?.contact_note ?? null });
}

// ---- changes ----

/** Ask for a space. The same submission id again returns the first request's id. */
export async function requestBooking(input: BookingRequestCreate): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('request_booking', {
    p_location_id: input.location_id,
    p_space_id: input.space_id,
    p_title: input.title.trim(),
    p_kind: input.kind,
    p_start_at: input.start_at,
    p_end_at: input.end_at,
    p_client_submission_id: input.client_submission_id,
    p_contact_name: clean(input.contact_name),
    p_contact_note: clean(input.contact_note),
  });
  return done(error, data as string);
}

/** Approve: books it through create_booking. Returns the booking id (the same one if run twice). */
export async function approveBookingRequest(input: BookingRequestApprove): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('approve_booking_request', {
    p_request_id: input.request_id,
    p_override: input.override === true,
  });
  return done(error, data as string);
}

export async function declineBookingRequest(input: BookingRequestDecline): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('decline_booking_request', {
    p_request_id: input.request_id,
    p_reason: input.reason.trim(),
  });
  return done(error, null);
}

export async function withdrawBookingRequest(requestId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('withdraw_booking_request', { p_request_id: requestId });
  return done(error, null);
}

/** Wait for a space and time that is taken. A retry with the same submission id returns the entry. */
export async function joinWaitlist(input: WaitlistJoin): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('join_booking_waitlist', {
    p_location_id: input.location_id,
    p_space_id: input.space_id,
    p_window_start: input.window_start,
    p_window_end: input.window_end,
    p_client_submission_id: input.client_submission_id,
  });
  return done(error, data as string);
}

export async function leaveWaitlist(entryId: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('leave_booking_waitlist', { p_entry_id: entryId });
  return done(error, null);
}
