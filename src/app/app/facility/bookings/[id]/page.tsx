import Link from 'next/link';
import { notFound } from 'next/navigation';
import { z } from 'zod';
import { hasPermission } from '@/experiences/admin/access';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea, getLocationMap } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import {
  cancelBookingAction,
  cancelSeriesAction,
  updateBookingAction,
} from '@/experiences/employee/actions/facility';
import { FillForm } from '@/experiences/checklists/fill-form';
import { BookingFields } from '@/experiences/facility/ui';
import { BookingCustomerBox } from '@/experiences/billing/booking-customer';
import { SpaceWarnings } from '@/experiences/maintenance/space-warnings';
import { listSpaces } from '@/domains/resources';
import { importScheduleStatus } from '@/domains/schedule-imports';
import {
  formatBookingSpan,
  formatDateLong,
  getBooking,
  getBookingContact,
  getSeries,
  kindLabel,
  localDateOf,
} from '@/domains/scheduling';
import { formatClock, utcToZonedLocal, weekdayLabel } from '@/lib/time';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Booking | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function BookingPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { id } = await params;
  if (!z.guid().safeParse(id).success) notFound();
  const { orgId, access } = await requireStaffArea();
  if (!access.facility) notFound();
  const sp = await searchParams;
  const found = await getBooking(orgId, id);
  if (!found.ok) return <ErrorMessage message={found.message} />;
  const booking = found.data;
  if (!booking) notFound();

  const location = (await getLocationMap(orgId)).get(booking.location_id);
  const zone = location?.timezone ?? 'UTC';
  const [spacesRes, canEdit, canOverride, series] = await Promise.all([
    listSpaces(orgId, booking.location_id),
    hasPermission(orgId, booking.location_id, 'facility_schedule', 'edit'),
    hasPermission(orgId, booking.location_id, 'facility_schedule', 'admin'),
    booking.series_id ? getSeries(orgId, booking.series_id) : Promise.resolve(null),
  ]);
  const spaces = spacesRes.ok ? spacesRes.data : [];
  // An imported booking is read only: it is changed in the other system (the database refuses too).
  const imported = booking.source === 'imported';
  let sourceName = 'an outside schedule';
  if (imported && booking.import_source_id) {
    const status = await importScheduleStatus(booking.location_id);
    const match = status.ok
      ? status.data.find((r) => r.source_id === booking.import_source_id)
      : undefined;
    if (match) sourceName = match.name;
  }
  const space = spaces.find((s) => s.id === booking.space_id);
  const cancelled = booking.status === 'cancelled';
  const ended = Date.parse(booking.end_at) <= currentTimeMs();
  // The contact is for the people who can change the booking (facility_schedule edit): the
  // database gives it to nobody else, so it is not even asked for otherwise.
  const contactRes = canEdit && !imported ? await getBookingContact(booking.id) : null;
  const contact = contactRes && contactRes.ok ? contactRes.data : null;
  // The edit form replaces every field, contact included: without the contact it is not shown.
  const changeable = canEdit && !imported && contact !== null && !cancelled && !ended;
  const day = localDateOf(Date.parse(booking.start_at), zone);
  const back = buildHref('/app/facility', { location: booking.location_id, date: day });
  const seriesRow = series && series.ok ? series.data : null;

  return (
    <main>
      <h1>{booking.title}</h1>
      <p>
        <Link href={back}>Back to the day</Link>
      </p>
      {firstParam(sp.saved) === '1' ? <p role="status">Saved.</p> : null}
      <p>
        {cancelled ? <strong>Cancelled. </strong> : null}
        {kindLabel(booking.kind)} at {location?.name ?? 'a location'}.
        <br />
        Space: {space?.name ?? 'A space'}.
        <br />
        When: {formatBookingSpan(booking.start_at, booking.end_at, zone)} ({zone}).
        <br />
        Public name: {booking.public_title ?? 'none (shown as "Booked")'}.
        <br />
        Setup: {booking.setup_minutes} minutes before. Cleanup: {booking.cleanup_minutes} minutes
        after.
        {booking.hours_override ? (
          <>
            <br />
            Booked outside opening hours or in a closure.
          </>
        ) : null}
      </p>
      {cancelled || ended ? null : (
        <SpaceWarnings
          locationId={booking.location_id}
          spaceId={booking.space_id}
          startAt={booking.start_at}
          endAt={booking.end_at}
        />
      )}
      {seriesRow ? (
        <p>
          Part of a weekly booking: {seriesRow.days_of_week.map(weekdayLabel).join(', ')} at{' '}
          {formatClock(seriesRow.start_time)}, {seriesRow.duration_minutes} minutes, from{' '}
          {formatDateLong(seriesRow.starts_on)} to {formatDateLong(seriesRow.ends_on)}.
        </p>
      ) : null}
      {imported ? (
        <p>
          From {sourceName}. Change it there.
          {booking.import_clash ? (
            <>
              <br />
              <strong>Clash:</strong> this overlaps another booking, so it does not hold the space.
            </>
          ) : null}
        </p>
      ) : null}
      {contactRes && !contactRes.ok ? <ErrorMessage message={contactRes.message} /> : null}
      {contact && (contact.contact_name || contact.contact_note) ? (
        <p>
          Contact: {contact.contact_name ?? 'No name'}
          {contact.contact_note ? (
            <>
              <br />
              {contact.contact_note}
            </>
          ) : null}
        </p>
      ) : null}
      {ended && !cancelled ? <p>This booking has ended, so it cannot be changed.</p> : null}
      <BookingCustomerBox
        orgId={orgId}
        bookingId={booking.id}
        locationId={booking.location_id}
        seriesId={booking.series_id}
        cancelled={cancelled}
        imported={imported}
      />

      {changeable ? (
        <>
          <h2>Change this booking</h2>
          <p>Times are in the time zone of the location ({zone}).</p>
          <FillForm action={updateBookingAction} submitLabel="Save changes">
            <input type="hidden" name="booking_id" value={booking.id} />
            <BookingFields
              spaces={spaces}
              canOverride={canOverride}
              defaults={{
                title: booking.title,
                space_id: booking.space_id,
                setup_minutes: booking.setup_minutes,
                cleanup_minutes: booking.cleanup_minutes,
                contact_name: contact?.contact_name ?? null,
                contact_note: contact?.contact_note ?? null,
                public_title: booking.public_title,
              }}
            />
            <p>
              <label>
                Starts{' '}
                <input
                  type="datetime-local"
                  name="start"
                  required
                  defaultValue={utcToZonedLocal(booking.start_at, zone)}
                />
              </label>
            </p>
            <p>
              <label>
                Ends{' '}
                <input
                  type="datetime-local"
                  name="end"
                  required
                  defaultValue={utcToZonedLocal(booking.end_at, zone)}
                />
              </label>
            </p>
          </FillForm>

          <h2>Cancel</h2>
          <ConfirmAction
            action={cancelBookingAction}
            label="Cancel this booking"
            question="Yes, cancel this booking"
            fields={{ booking_id: booking.id }}
          />
          {booking.series_id ? (
            <ConfirmAction
              action={cancelSeriesAction}
              label="Cancel this and later"
              question="Yes, cancel this day and every later booking in this weekly booking"
              fields={{ booking_id: booking.id }}
            />
          ) : null}
        </>
      ) : null}
    </main>
  );
}
