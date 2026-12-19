'use server';

// Booking a space, moving or cancelling a booking. The location is a hidden field that the server
// checks against the caller's facility_schedule level; the database checks it again (every change
// is an RPC that holds its own permission check, and a clash is refused there). A contact name and
// note are never logged and never put back in a message.
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import { firstIssue } from '@/lib/auth/schemas';
import {
  BAD_ID,
  NOT_CONFIRMED,
  activeOrgId,
  bad,
  confirmed,
  good,
  guid,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { getLocationMap } from '@/experiences/employee/access';
import { buildHref } from '@/lib/paging';
import {
  bookingCreateSchema,
  bookingUpdateSchema,
  cancelBooking,
  cancelBookingSeries,
  createBooking,
  createBookingSeries,
  describeSeriesOutcome,
  getBooking,
  localDateOf,
  seriesCreateSchema,
  updateBooking,
} from '@/domains/scheduling';
import { fieldsOf, readCommon, readOneOff, readWeekly } from '../facility-form';

const FACILITY = '/app/facility';

async function locationZone(orgId: string, locationId: string): Promise<string | null> {
  return (await getLocationMap(orgId)).get(locationId)?.timezone ?? null;
}

/** One booking at one time. */
export async function createBookingAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'edit');
  const zone = await locationZone(orgId, locationId);
  if (!zone) return bad(formData, BAD_ID);
  const f = fieldsOf(formData);
  const range = readOneOff(f, zone);
  if (!range.ok) return bad(formData, range.message);
  const parsed = bookingCreateSchema.safeParse({
    location_id: locationId,
    ...readCommon(f),
    kind: f.get('kind'),
    ...range.value,
    client_submission_id: f.get('client_submission_id').trim(),
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await createBooking(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(FACILITY);
  redirect(
    buildHref(FACILITY, {
      location: locationId,
      date: localDateOf(Date.parse(parsed.data.start_at), zone),
      added: 1,
    }),
  );
}

/**
 * A weekly booking. All or nothing unless "skip" is ticked. The answer lists the dates left out,
 * so a result with skipped, closed or clock-change dates stays on the form instead of redirecting.
 */
export async function createSeriesAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'edit');
  const f = fieldsOf(formData);
  const weekly = readWeekly(f);
  if (!weekly.ok) return bad(formData, weekly.message);
  const parsed = seriesCreateSchema.safeParse({
    location_id: locationId,
    ...readCommon(f),
    kind: f.get('kind'),
    ...weekly.value,
    client_submission_id: f.get('client_submission_id').trim(),
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await createBookingSeries(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  const outcome = describeSeriesOutcome(result.data, parsed.data.skip_conflicts === true);
  if (!outcome.written) return bad(formData, outcome.message);
  revalidatePath(FACILITY);
  if (
    result.data.clash_dates.length > 0 ||
    result.data.closed_dates.length > 0 ||
    result.data.dst_dates.length > 0
  ) {
    return good(outcome.message);
  }
  redirect(
    buildHref(FACILITY, {
      location: locationId,
      date: parsed.data.starts_on,
      view: 'week',
      added: 1,
    }),
  );
}

/** Move, resize, retitle or change the buffers and contact of a booking. A full replace. */
export async function updateBookingAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const bookingId = guid(formData, 'booking_id');
  if (!bookingId) return bad(formData, BAD_ID);
  const found = await getBooking(orgId, bookingId);
  if (!found.ok) return bad(formData, found.message);
  if (!found.data) return bad(formData, BAD_ID);
  const booking = found.data;
  await requireModulePermission(orgId, booking.location_id, 'facility_schedule', 'edit');
  const zone = await locationZone(orgId, booking.location_id);
  if (!zone) return bad(formData, BAD_ID);
  const f = fieldsOf(formData);
  const range = readOneOff(f, zone);
  if (!range.ok) return bad(formData, range.message);
  const parsed = bookingUpdateSchema.safeParse({
    booking_id: bookingId,
    ...readCommon(f),
    ...range.value,
  });
  if (!parsed.success) return bad(formData, firstIssue(parsed.error));
  const result = await updateBooking(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(FACILITY);
  redirect(`${FACILITY}/bookings/${bookingId}?saved=1`);
}

/** Cancel one booking. */
export async function cancelBookingAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const orgId = await activeOrgId();
  const bookingId = guid(formData, 'booking_id');
  if (!bookingId) return bad(formData, BAD_ID);
  const found = await getBooking(orgId, bookingId);
  if (!found.ok) return bad(formData, found.message);
  if (!found.data) return bad(formData, BAD_ID);
  const booking = found.data;
  await requireModulePermission(orgId, booking.location_id, 'facility_schedule', 'edit');
  const zone = await locationZone(orgId, booking.location_id);
  const result = await cancelBooking(bookingId);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(FACILITY);
  redirect(
    buildHref(FACILITY, {
      location: booking.location_id,
      date: zone ? localDateOf(Date.parse(booking.start_at), zone) : undefined,
      cancelled: 1,
    }),
  );
}

/** Cancel this booking's day and every later booking of its weekly series. */
export async function cancelSeriesAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const orgId = await activeOrgId();
  const bookingId = guid(formData, 'booking_id');
  if (!bookingId) return bad(formData, BAD_ID);
  const found = await getBooking(orgId, bookingId);
  if (!found.ok) return bad(formData, found.message);
  const booking = found.data;
  if (!booking || !booking.series_id) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, booking.location_id, 'facility_schedule', 'edit');
  const zone = await locationZone(orgId, booking.location_id);
  if (!zone) return bad(formData, BAD_ID);
  const from = localDateOf(Date.parse(booking.start_at), zone);
  const result = await cancelBookingSeries({ series_id: booking.series_id, from });
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(FACILITY);
  redirect(
    buildHref(FACILITY, {
      location: booking.location_id,
      date: from,
      view: 'week',
      cancelled: result.data,
    }),
  );
}
