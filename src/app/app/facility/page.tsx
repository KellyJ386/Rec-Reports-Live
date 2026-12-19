import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { chooseStaffPlace } from '@/experiences/employee/places';
import { StaffNav } from '@/experiences/employee/ui';
import { DayGrid, LocationLinks, bookingLine } from '@/experiences/facility/ui';
import { listSpaces } from '@/domains/resources';
import {
  dateRun,
  formatDateLong,
  formatDateLabel,
  groupByLocalDay,
  kindLabel,
  layoutDay,
  listBookings,
  localDateOf,
  localDayBounds,
  parseDateParam,
  formatTimeSpan,
  type BookingRow,
} from '@/domains/scheduling';
import { buildHref, firstParam } from '@/lib/paging';
import { addDays } from '@/lib/time';

export const metadata = { title: 'Facility | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/facility';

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
      <h1>Facility</h1>
      <StaffNav access={access} />
      {!choice.ok ? <ErrorMessage message={choice.message} /> : null}
      {choice.ok && choice.none ? (
        <p>You cannot see the facility schedule at any location.</p>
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
    </main>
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
  const today = localDateOf(currentTimeMs(), zone);
  const date = parseDateParam(dateParam) ?? today;
  const view = week ? 'week' : 'day';
  const dates = dateRun(date, week ? 7 : 1);
  const first = localDayBounds(date, zone);
  const last = localDayBounds(dates[dates.length - 1] ?? date, zone);
  if (!first || !last) return <ErrorMessage message="Could not work out that date. Try again." />;
  const bounds = { start: first.start, end: last.end };

  const [spacesRes, bookingsRes] = await Promise.all([
    listSpaces(orgId, location.id),
    listBookings(orgId, location.id, bounds),
  ]);
  if (!spacesRes.ok) return <ErrorMessage message={spacesRes.message} />;
  if (!bookingsRes.ok) return <ErrorMessage message={bookingsRes.message} />;
  const spaces = spacesRes.data;
  const spaceName = (id: string) => spaces.find((s) => s.id === id)?.name ?? 'A space';
  // Bookings that touch the window by their own time (the list below leaves out buffer-only hits).
  const bookings = bookingsRes.data.filter(
    (b) =>
      Date.parse(b.end_at) > Date.parse(bounds.start) &&
      Date.parse(b.start_at) < Date.parse(bounds.end),
  );
  const step = week ? 7 : 1;
  const prev = addDays(date, -step) ?? date;
  const next = addDays(date, step) ?? date;
  const link = (d: string, v: string = view) =>
    buildHref(PATH, { location: location.id, date: d, view: v });

  return (
    <>
      <LocationLinks places={places} currentId={location.id} path={PATH} params={{ date, view }} />
      {added ? <p role="status">Booked.</p> : null}
      {cancelled !== undefined && /^\d{1,4}$/.test(cancelled) ? (
        <p role="status">{cancelled === '1' ? 'Cancelled.' : `Cancelled ${cancelled} bookings.`}</p>
      ) : null}

      <p>
        {canEdit ? (
          <>
            <Link href={buildHref(`${PATH}/book`, { location: location.id, date })}>
              Book a space
            </Link>{' '}
            |{' '}
          </>
        ) : null}
        <Link href={buildHref(`${PATH}/free`, { location: location.id, date })}>
          Find a free space
        </Link>
      </p>

      <form method="get" action={PATH}>
        <input type="hidden" name="location" value={location.id} />
        <label>
          Date <input type="date" name="date" defaultValue={date} required />
        </label>{' '}
        <label>
          Show{' '}
          <select name="view" defaultValue={view}>
            <option value="day">One day</option>
            <option value="week">Week list</option>
          </select>
        </label>{' '}
        <button type="submit">Go</button>
      </form>
      <p>
        <Link href={link(prev)}>{week ? 'Previous week' : 'Previous day'}</Link> |{' '}
        <Link href={link(today)}>Today</Link> |{' '}
        <Link href={link(next)}>{week ? 'Next week' : 'Next day'}</Link> |{' '}
        <Link href={link(date, week ? 'day' : 'week')}>{week ? 'Day view' : 'Week list'}</Link>
      </p>
      <p>
        Times are in the time zone of {location.name} ({zone}).
      </p>

      {week ? (
        <WeekList
          dates={dates}
          bookings={bookings}
          spaceName={spaceName}
          zone={zone}
          locationId={location.id}
        />
      ) : (
        <>
          <h2>{formatDateLong(date)}</h2>
          <DayGrid layout={layoutDay(spaces, bookings, first, zone)} timeZone={zone} />
          <h3>Bookings this day</h3>
          {bookings.length === 0 ? <p>Nothing is booked.</p> : null}
          <ul>
            {bookings.map((b) => (
              <li key={b.id}>
                <Link href={`${PATH}/bookings/${b.id}`}>{b.title}</Link>
                <br />
                {bookingLine(b, spaceName, zone)}
              </li>
            ))}
          </ul>
        </>
      )}
    </>
  );
}

function WeekList({
  dates,
  bookings,
  spaceName,
  zone,
  locationId,
}: {
  dates: string[];
  bookings: BookingRow[];
  spaceName: (id: string) => string;
  zone: string;
  locationId: string;
}) {
  const groups = groupByLocalDay(dates, bookings, zone);
  return (
    <>
      {groups.map((g) => (
        <section key={g.date}>
          <h2>
            <Link href={buildHref(PATH, { location: locationId, date: g.date, view: 'day' })}>
              {formatDateLabel(g.date)}
            </Link>
          </h2>
          {g.bookings.length === 0 ? <p>Nothing is booked.</p> : null}
          <ul>
            {g.bookings.map((b) => (
              <li key={b.id}>
                <Link href={`${PATH}/bookings/${b.id}`}>{b.title}</Link>
                <br />
                {kindLabel(b.kind)}, {spaceName(b.space_id)},{' '}
                {formatTimeSpan(b.start_at, b.end_at, zone)}
              </li>
            ))}
          </ul>
        </section>
      ))}
    </>
  );
}
