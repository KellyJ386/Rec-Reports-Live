import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ActionForm } from '@/experiences/admin/action-form';
import { ErrorMessage } from '@/experiences/admin/ui';
import { getLocationMap, requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import {
  leaveWaitlistAction,
  withdrawBookingRequestAction,
} from '@/experiences/employee/actions/facility-requests';
import { Chip, type ChipTone } from '@/experiences/ui/chip';
import { StatusNote } from '@/experiences/ui/shell';
import { listSpaces } from '@/domains/resources';
import {
  bookingRequestIsOpen,
  bookingRequestStatusLabel,
  formatBookingSpan,
  kindLabel,
  listMyBookingRequests,
  listMyWaitlist,
  waitlistIsOpen,
  waitlistStatusLabel,
} from '@/domains/scheduling';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'My requests | Rec Reports' };
export const dynamic = 'force-dynamic';

const TONE: Record<string, ChipTone> = {
  Waiting: 'brand',
  Approved: 'ok',
  Declined: 'danger',
  Withdrawn: 'neutral',
  Ended: 'neutral',
  Left: 'neutral',
};

/** The person's own space requests (status and decline reason) and waitlist entries. */
export default async function MyRequestsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, personId, access } = await requireStaffArea();
  if (!access.facility || !personId) notFound();
  const sp = await searchParams;
  const now = currentTimeMs();
  const [locations, requests, waits] = await Promise.all([
    getLocationMap(orgId),
    listMyBookingRequests(orgId, personId, now),
    listMyWaitlist(orgId, personId, now),
  ]);
  if (!requests.ok) return <ErrorMessage message={requests.message} />;
  if (!waits.ok) return <ErrorMessage message={waits.message} />;
  // Space names of the locations these rows are at (a handful of locations at most).
  const locationIds = [
    ...new Set([...requests.data, ...waits.data].map((r) => r.location_id)),
  ].slice(0, 50);
  const spaceLists = await Promise.all(locationIds.map((id) => listSpaces(orgId, id)));
  const spaceName = new Map(
    spaceLists.flatMap((r) => (r.ok ? r.data.map((s) => [s.id, s.name] as const) : [])),
  );
  const zoneOf = (id: string) => locations.get(id)?.timezone ?? 'UTC';
  const placeOf = (id: string) => locations.get(id)?.name ?? 'A location';

  return (
    <main>
      <h1>My requests</h1>
      {firstParam(sp.sent) === '1' ? <StatusNote>Request sent.</StatusNote> : null}
      {firstParam(sp.waiting) === '1' ? <StatusNote>You are on the waitlist.</StatusNote> : null}
      <p>
        <Link href="/app/facility/request" className="btn btn-primary">
          Ask for a space
        </Link>{' '}
        <Link href="/app/facility/request?mode=wait" className="btn btn-secondary">
          Wait for a space
        </Link>
      </p>

      <h2>Space requests</h2>
      {requests.data.length === 0 ? <p>You have not asked for a space yet.</p> : null}
      <ul>
        {requests.data.map((r) => {
          const label = bookingRequestStatusLabel(r.status, r.end_at, now);
          return (
            <li key={r.id}>
              <p className="font-bold">{r.title}</p>
              <p>
                {spaceName.get(r.space_id) ?? 'A space'}, {placeOf(r.location_id)},{' '}
                {formatBookingSpan(r.start_at, r.end_at, zoneOf(r.location_id))}.{' '}
                {kindLabel(r.kind)}.
              </p>
              <p className="mt-1.5 flex flex-wrap items-center gap-1.5 text-sm">
                <Chip tone={TONE[label] ?? 'neutral'}>{label}</Chip>
                {r.status === 'approved' && r.booking_id ? (
                  <Link href={`/app/facility/bookings/${r.booking_id}`}>See the booking</Link>
                ) : null}
              </p>
              {r.status === 'declined' && r.decline_reason ? (
                <p>Reason: {r.decline_reason}</p>
              ) : null}
              {bookingRequestIsOpen(r.status, r.end_at, now) ? (
                <ActionForm action={withdrawBookingRequestAction} submitLabel="Withdraw">
                  <input type="hidden" name="request_id" value={r.id} />
                </ActionForm>
              ) : null}
            </li>
          );
        })}
      </ul>

      <h2>Waitlists</h2>
      {waits.data.length === 0 ? <p>You are not waiting for any space.</p> : null}
      <ul>
        {waits.data.map((w) => {
          const label = waitlistStatusLabel(w.status, w.window_end, now);
          return (
            <li key={w.id}>
              <p>
                {spaceName.get(w.space_id) ?? 'A space'}, {placeOf(w.location_id)},{' '}
                {formatBookingSpan(w.window_start, w.window_end, zoneOf(w.location_id))}
              </p>
              <p className="mt-1.5 text-sm">
                <Chip tone={TONE[label] ?? 'neutral'}>{label}</Chip>
              </p>
              {waitlistIsOpen(w.status, w.window_end, now) ? (
                <ActionForm action={leaveWaitlistAction} submitLabel="Leave">
                  <input type="hidden" name="entry_id" value={w.id} />
                </ActionForm>
              ) : null}
            </li>
          );
        })}
      </ul>
    </main>
  );
}
