import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { getMyScheduleLocations } from '@/experiences/schedule/locations';
import { loadNames, loadScheduleLookups, nameOf } from '@/experiences/schedule/lookups';
import {
  teamDay,
  teamDayBounds,
  teamHourMarks,
  teamWeek,
} from '@/experiences/schedule/team-layout';
import { ScheduleNav } from '@/experiences/schedule/ui';
import { addDays } from '@/lib/time';
import { buildHref, firstParam } from '@/lib/paging';
import {
  dayLabel,
  getSchedule,
  listScheduleShifts,
  todayIn,
  weekDates,
  weekStartOf,
  type ShiftRow,
} from '@/domains/staffing';

export const metadata = { title: 'Team schedule | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/schedule/team';

/**
 * Who works at one location on a day or in a week, from published schedules only (a draft is
 * never shown here, even to a scheduler who could see it elsewhere). Read only. Everything comes
 * from the staffing domain's services under the viewer's own session, so RLS decides what shows:
 * the shift columns of the domain (never the override columns, never the shift note here).
 */
export default async function TeamSchedulePage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, personId, access } = await requireStaffArea();
  if (!access.schedule) notFound();
  const sp = await searchParams;
  const [lookups, places] = await Promise.all([
    loadScheduleLookups(orgId),
    getMyScheduleLocations(orgId),
  ]);
  const location = places.find((l) => l.id === firstParam(sp.location)) ?? places[0];
  const view = firstParam(sp.view) === 'week' ? 'week' : 'day';

  if (!location) {
    return (
      <main>
        <h1>Team schedule</h1>
        <ScheduleNav />
        <p>You have no location yet.</p>
      </main>
    );
  }
  const zone = location.timezone;
  const today = todayIn(zone);
  const dateParam = firstParam(sp.date);
  const date =
    dateParam && /^\d{4}-\d{2}-\d{2}$/.test(dateParam) && teamDayBounds(dateParam, zone)
      ? dateParam
      : today;
  const week = weekStartOf(date, lookups.weekStartsOn) ?? date;
  // A shift on the first day of the week can start the evening before, in last week's schedule.
  const weeks = view === 'day' && date === week ? [addDays(week, -7) ?? week, week] : [week];

  const loaded = await Promise.all(
    weeks.map(async (w) => {
      const schedule = await getSchedule(orgId, location.id, w);
      if (!schedule.ok) return { ok: false as const, message: schedule.message };
      if (!schedule.data || schedule.data.status !== 'published')
        return { ok: true as const, shifts: [] };
      const shifts = await listScheduleShifts(orgId, schedule.data.id);
      if (!shifts.ok) return { ok: false as const, message: shifts.message };
      return { ok: true as const, shifts: shifts.data.filter((s) => s.status === 'scheduled') };
    }),
  );
  const failed = loaded.find((l) => !l.ok);
  const shifts: ShiftRow[] = loaded.flatMap((l) => (l.ok ? l.shifts : []));
  const names = await loadNames(
    orgId,
    shifts.map((s) => s.assigned_person_id),
  );
  const who = (id: string | null) => (id !== null && id === personId ? 'You' : nameOf(names, id));
  const position = (id: string) => lookups.positions.get(id) ?? 'Shift';

  const step = view === 'week' ? 7 : 1;
  const link = (d: string, v: string = view) =>
    buildHref(PATH, { location: location.id, date: d, view: v });
  const clock = clockIn(zone);
  const bounds = teamDayBounds(date, zone);

  return (
    <main>
      <h1>Team schedule</h1>
      <ScheduleNav />
      {places.length > 1 ? (
        <form method="get" action={PATH}>
          <label>
            Location{' '}
            <select name="location" defaultValue={location.id}>
              {places.map((l) => (
                <option key={l.id} value={l.id}>
                  {l.name}
                </option>
              ))}
            </select>
          </label>{' '}
          <input type="hidden" name="date" value={date} />
          <input type="hidden" name="view" value={view} />
          <button type="submit">Show</button>
        </form>
      ) : null}
      <p>
        {view === 'week' ? `Week of ${dayLabel(week)}` : dayLabel(date)} at {location.name}. Times
        are in {zone}.
      </p>
      <p className="flex flex-wrap gap-2">
        <Link href={link(addDays(view === 'week' ? week : date, -step) ?? date)}>
          {view === 'week' ? 'Earlier week' : 'Day before'}
        </Link>
        <span aria-hidden="true">|</span>
        <Link href={link(addDays(view === 'week' ? week : date, step) ?? date)}>
          {view === 'week' ? 'Later week' : 'Next day'}
        </Link>
        <span aria-hidden="true">|</span>
        {view === 'week' ? (
          <Link href={link(date, 'day')}>Show one day</Link>
        ) : (
          <Link href={link(date, 'week')}>Show the week</Link>
        )}
        {date !== today ? (
          <>
            <span aria-hidden="true">|</span>
            <Link href={link(today)}>Today</Link>
          </>
        ) : null}
      </p>
      {failed && !failed.ok ? <ErrorMessage message={failed.message} /> : null}
      {!failed && shifts.length === 0 ? (
        <p>No published shifts for this {view === 'week' ? 'week' : 'day'}.</p>
      ) : null}

      {view === 'day' && bounds && shifts.length > 0 ? (
        <DayList
          rows={teamDay(shifts, bounds)}
          marks={teamHourMarks(bounds, zone)}
          who={who}
          position={position}
          clock={clock}
        />
      ) : null}

      {view === 'week' && shifts.length > 0 ? (
        <WeekTable
          rows={teamWeek(shifts, weekDates(week), zone, (id) => who(id))}
          dates={weekDates(week)}
          today={today}
          dayHref={(d) => link(d, 'day')}
          position={position}
          clock={clock}
        />
      ) : null}
    </main>
  );
}

function clockIn(zone: string): (iso: string) => string {
  let fmt: Intl.DateTimeFormat | null = null;
  try {
    fmt = new Intl.DateTimeFormat('en-US', { timeZone: zone, hour: 'numeric', minute: '2-digit' });
  } catch {
    fmt = null;
  }
  return (iso: string) => (fmt ? fmt.format(new Date(iso)) : iso);
}

function DayList({
  rows,
  marks,
  who,
  position,
  clock,
}: {
  rows: ReturnType<typeof teamDay<ShiftRow>>;
  marks: { label: string; leftPct: number }[];
  who: (id: string | null) => string;
  position: (id: string) => string;
  clock: (iso: string) => string;
}) {
  return (
    <section aria-labelledby="team-day">
      <h2 id="team-day">Working ({rows.length})</h2>
      <div
        className="relative mx-2 mb-1 h-4 text-[0.6875rem] text-muted sm:ml-50"
        aria-hidden="true"
      >
        {marks.map((m) => (
          <span
            key={m.leftPct}
            className="absolute -translate-x-1/2 first:translate-x-0"
            style={{ left: `${m.leftPct}%` }}
          >
            {m.label}
          </span>
        ))}
      </div>
      <ul className="space-y-2">
        {rows.map((r) => (
          <li key={r.shift.id} className="card p-2 sm:flex sm:items-center sm:gap-3">
            <p className="m-0 min-w-0 sm:w-45 sm:shrink-0">
              <strong
                className={`block truncate ${r.shift.assigned_person_id === null ? 'text-muted' : ''}`}
              >
                {who(r.shift.assigned_person_id)}
              </strong>
              <span className="block truncate text-sm text-muted">
                {position(r.shift.position_id)}, {r.fromBefore ? 'from the day before, ' : ''}
                {clock(r.shift.starts_at)} to {clock(r.shift.ends_at)}
                {r.intoAfter ? ' the next day' : ''}
              </span>
            </p>
            <div
              className="relative mt-1 h-3 flex-1 rounded-full bg-surface-2 sm:mt-0"
              aria-hidden="true"
            >
              <span
                className={`absolute inset-y-0 rounded-full ${r.shift.assigned_person_id === null ? 'bg-muted/50' : 'bg-brand'}`}
                style={{ left: `${r.leftPct}%`, width: `${r.widthPct}%` }}
              />
            </div>
          </li>
        ))}
      </ul>
    </section>
  );
}

function WeekTable({
  rows,
  dates,
  today,
  dayHref,
  position,
  clock,
}: {
  rows: ReturnType<typeof teamWeek<ShiftRow>>;
  dates: string[];
  today: string;
  dayHref: (date: string) => string;
  position: (id: string) => string;
  clock: (iso: string) => string;
}) {
  return (
    <div className="card overflow-x-auto">
      <table className="min-w-full text-sm">
        <caption className="sr-only">Who works each day of the week</caption>
        <thead>
          <tr>
            <th scope="col" className="sticky left-0 bg-surface px-2 py-2 text-left">
              Person
            </th>
            {dates.map((d) => (
              <th
                key={d}
                scope="col"
                className={`px-2 py-2 text-left whitespace-nowrap ${d === today ? 'text-brand' : ''}`}
              >
                <Link href={dayHref(d)}>{dayLabel(d)}</Link>
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {rows.map((r) => (
            <tr key={r.personId ?? 'open'} className="border-t border-line align-top">
              <th
                scope="row"
                className="sticky left-0 bg-surface px-2 py-2 text-left whitespace-nowrap"
              >
                {r.name}
              </th>
              {r.days.map((list, i) => (
                <td key={dates[i]} className="px-2 py-2 whitespace-nowrap">
                  {list.length === 0 ? (
                    <span className="text-muted" aria-label="Off">
                      -
                    </span>
                  ) : (
                    <ul className="space-y-1">
                      {list.map((s) => (
                        <li key={s.id}>
                          {clock(s.starts_at)} to {clock(s.ends_at)}
                          <span className="block text-xs text-muted">
                            {position(s.position_id)}
                          </span>
                        </li>
                      ))}
                    </ul>
                  )}
                </td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
