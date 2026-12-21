import { notFound } from 'next/navigation';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { chooseStaffPlace } from '@/experiences/employee/places';
import { nowInDay } from '@/experiences/facility/day-window';
import { FacilityView, type FacilityViewMode } from '@/experiences/facility/facility-view';
import { AlertNote, PageHeader } from '@/experiences/ui/shell';
import { getOrganizationSettings } from '@/domains/organizations';
import { listSpaces } from '@/domains/resources';
import { importBanner, importScheduleStatus } from '@/domains/schedule-imports';
import {
  dateRun,
  layoutDay,
  layoutMonth,
  listBookings,
  localDateOf,
  localDayBounds,
  monthBounds,
  monthGrid,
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
  const { orgId, access } = await requireStaffArea();
  if (!access.facility) notFound();
  const sp = await searchParams;
  const choice = await chooseStaffPlace(orgId, 'facility_schedule', firstParam(sp.location));
  return (
    <main>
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
          view={viewOf(firstParam(sp.view))}
          added={firstParam(sp.added) === '1'}
          cancelled={firstParam(sp.cancelled)}
        />
      ) : null}
    </main>
  );
}

function viewOf(value: string | undefined): FacilityViewMode {
  return value === 'week' || value === 'month' ? value : 'day';
}

async function FacilityBody({
  orgId,
  choice,
  dateParam,
  view,
  added,
  cancelled,
}: {
  orgId: string;
  choice: Extract<Awaited<ReturnType<typeof chooseStaffPlace>>, { none: false }>;
  dateParam: string | undefined;
  view: FacilityViewMode;
  added: boolean;
  cancelled: string | undefined;
}) {
  const { location, places, canEdit } = choice;
  const zone = location.timezone;
  const now = currentTimeMs();
  const today = localDateOf(now, zone);
  const date = parseDateParam(dateParam) ?? today;
  const week = view === 'week';
  const settings = view === 'month' ? await getOrganizationSettings(orgId) : null;
  const weekStartsOn = settings && settings.ok && settings.data ? settings.data.week_starts_on : 0;
  const grid = view === 'month' ? monthGrid(date, weekStartsOn) : null;
  const dates = dateRun(date, week ? 7 : 1);
  const first = localDayBounds(date, zone);
  const last = localDayBounds(dates[dates.length - 1] ?? date, zone);
  const monthRange = grid ? monthBounds(grid, zone) : null;
  if (!first || !last || (view === 'month' && !monthRange)) {
    return (
      <>
        <PageHeader title="Facility" />
        <AlertNote>Could not work out that date. Try again.</AlertNote>
      </>
    );
  }
  const bounds = monthRange ?? { start: first.start, end: last.end };

  const [spacesRes, bookingsRes, importRes] = await Promise.all([
    listSpaces(orgId, location.id),
    listBookings(orgId, location.id, bounds),
    importScheduleStatus(location.id),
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
      view={view}
      added={added}
      cancelled={cancelled}
      bookings={bookings}
      spaceName={spaceName}
      layout={view === 'day' ? layoutDay(spaces, bookings, first, zone) : null}
      importBanner={importRes.ok ? importBanner(importRes.data, now) : null}
      nowPct={view === 'day' && date === today ? nowInDay(now, first) : null}
      month={grid ? layoutMonth(grid, bookings, zone) : null}
      weekStartsOn={weekStartsOn}
      drag={
        view === 'day' && canEdit
          ? {
              bounds: first,
              // Imported bookings are read only (changed in the other system), so never dragged.
              bookings: bookings.filter(
                (b) => b.source !== 'imported' && Date.parse(b.end_at) > now,
              ),
            }
          : null
      }
    />
  );
}
