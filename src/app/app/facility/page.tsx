import { notFound } from 'next/navigation';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { chooseStaffPlace } from '@/experiences/employee/places';
import { nowInDay } from '@/experiences/facility/day-window';
import { FacilityView } from '@/experiences/facility/facility-view';
import { AlertNote, AppShell, PageHeader } from '@/experiences/ui/shell';
import { getShellData } from '@/experiences/ui/shell-data';
import { listSpaces } from '@/domains/resources';
import {
  dateRun,
  layoutDay,
  listBookings,
  localDateOf,
  localDayBounds,
  parseDateParam,
} from '@/domains/scheduling';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Facility | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function FacilityPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, orgName, personId, access } = await requireStaffArea();
  if (!access.facility) notFound();
  const sp = await searchParams;
  const [choice, shell] = await Promise.all([
    chooseStaffPlace(orgId, 'facility_schedule', firstParam(sp.location)),
    getShellData(orgId, personId),
  ]);
  return (
    <AppShell
      access={access}
      isAdmin={shell.isAdmin}
      active="facility"
      orgName={orgName}
      unreadNotifications={shell.unread}
    >
      {!choice.ok ? (
        <>
          <PageHeader title="Facility" />
          <AlertNote>{choice.message}</AlertNote>
        </>
      ) : null}
      {choice.ok && choice.none ? (
        <>
          <PageHeader title="Facility" />
          <p className="card p-4">You cannot see the facility schedule at any location.</p>
        </>
      ) : null}
      {choice.ok && !choice.none ? (
        <FacilityBody
          orgId={orgId}
          choice={choice}
          dateParam={firstParam(sp.date)}
          week={firstParam(sp.view) === 'week'}
          added={firstParam(sp.added) === '1'}
          cancelled={firstParam(sp.cancelled)}
        />
      ) : null}
    </AppShell>
  );
}

async function FacilityBody({
  orgId,
  choice,
  dateParam,
  week,
  added,
  cancelled,
}: {
  orgId: string;
  choice: Extract<Awaited<ReturnType<typeof chooseStaffPlace>>, { none: false }>;
  dateParam: string | undefined;
  week: boolean;
  added: boolean;
  cancelled: string | undefined;
}) {
  const { location, places, canEdit } = choice;
  const zone = location.timezone;
  const now = currentTimeMs();
  const today = localDateOf(now, zone);
  const date = parseDateParam(dateParam) ?? today;
  const dates = dateRun(date, week ? 7 : 1);
  const first = localDayBounds(date, zone);
  const last = localDayBounds(dates[dates.length - 1] ?? date, zone);
  if (!first || !last) {
    return (
      <>
        <PageHeader title="Facility" />
        <AlertNote>Could not work out that date. Try again.</AlertNote>
      </>
    );
  }
  const bounds = { start: first.start, end: last.end };

  const [spacesRes, bookingsRes] = await Promise.all([
    listSpaces(orgId, location.id),
    listBookings(orgId, location.id, bounds),
  ]);
  const failed = !spacesRes.ok ? spacesRes.message : !bookingsRes.ok ? bookingsRes.message : null;
  if (failed || !spacesRes.ok || !bookingsRes.ok) {
    return (
      <>
        <PageHeader title="Facility" />
        <AlertNote>{failed}</AlertNote>
      </>
    );
  }
  const spaces = spacesRes.data;
  const spaceName = (id: string) => spaces.find((s) => s.id === id)?.name ?? 'A space';
  // Bookings that touch the window by their own time (the list leaves out buffer-only hits).
  const bookings = bookingsRes.data.filter(
    (b) =>
      Date.parse(b.end_at) > Date.parse(bounds.start) &&
      Date.parse(b.start_at) < Date.parse(bounds.end),
  );

  return (
    <FacilityView
      location={location}
      places={places}
      canEdit={canEdit}
      date={date}
      today={today}
      week={week}
      added={added}
      cancelled={cancelled}
      bookings={bookings}
      spaceName={spaceName}
      layout={week ? null : layoutDay(spaces, bookings, first, zone)}
      nowPct={!week && date === today ? nowInDay(now, first) : null}
    />
  );
}
