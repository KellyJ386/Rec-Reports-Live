import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { OfflineSetup } from '@/experiences/offline/offline-setup';
import { loadScheduleLookups, placeOf, zoneOf } from '@/experiences/schedule/lookups';
import { DayBadge } from '@/experiences/schedule/ui';
import { formatShiftRange, listMyUpcomingShifts } from '@/domains/staffing';
import { getSessionContext } from '@/lib/auth';
import { formatInZone } from '@/lib/time';

export const metadata = { title: 'My shifts | Rec Reports' };
export const dynamic = 'force-dynamic';

// The person's own next shifts, to read without a connection (the service worker keeps this page
// on the phone, public/sw.js). So it shows no coworker, no note, no open shift and no form, and it
// says how old it is: a kept copy does not know about a change made since.
export default async function MyShiftsPage() {
  const { orgId, personId, access } = await requireStaffArea();
  if (!access.schedule || !personId) notFound();
  const [{ userId, memberships }, lookups, mine] = await Promise.all([
    getSessionContext(),
    loadScheduleLookups(orgId),
    listMyUpcomingShifts(orgId, personId, 1),
  ]);
  const rows = mine.ok ? mine.data.rows : [];
  const zone = rows[0]
    ? zoneOf(lookups, rows[0].location_id)
    : ([...lookups.locations.values()][0]?.timezone ?? 'UTC');

  // A shift with no known location would show the wrong hours: say so, and do not keep the page.
  const complete =
    mine.ok &&
    lookups.locations.size > 0 &&
    rows.every((s) => lookups.locations.has(s.location_id));
  const organization = memberships.find((m) => m.organizationId === orgId)?.organizationName;
  const now = currentTimeMs();

  return (
    <main>
      <OfflineSetup owner={userId} keep={complete} scheduleOrg={orgId} scheduleShownAt={now} />
      <h1>My shifts</h1>
      {organization ? <p>Your shifts at {organization}.</p> : null}
      <p>
        <strong>As of {formatInZone(new Date(now).toISOString(), zone)}.</strong> Without a
        connection you see the last copy this phone kept. Check{' '}
        <Link href="/app/schedule">the schedule</Link> when you are back online.
      </p>
      {!mine.ok ? <ErrorMessage message={mine.message} /> : null}
      {mine.ok && !complete ? (
        <ErrorMessage message="Some shift details could not be loaded. Reload the page." />
      ) : null}
      {complete && rows.length === 0 ? <p>You have no upcoming shifts.</p> : null}
      <ul>
        {(complete ? rows : []).map((s) => (
          <li key={s.id} className="flex items-center gap-3">
            <DayBadge iso={s.starts_at} timeZone={zoneOf(lookups, s.location_id)} />
            <p className="m-0 min-w-0">
              <strong className="block">
                {formatShiftRange(s.starts_at, s.ends_at, zoneOf(lookups, s.location_id))}
              </strong>
              <span className="block text-sm text-muted">
                {lookups.positions.get(s.position_id) ?? 'Shift'} at{' '}
                {placeOf(lookups, s.location_id)}
              </span>
            </p>
          </li>
        ))}
      </ul>
      {mine.ok && mine.data.total > rows.length ? (
        <p>Only your next {rows.length} are here.</p>
      ) : null}
    </main>
  );
}
