import { getSessionContext } from '@/lib/auth';
import { currentTimeMs } from '@/experiences/employee/clock';
import { OfflineSetup } from '@/experiences/offline/offline-setup';
import { Icon } from '@/experiences/ui/icons';
import { getAdminAccess } from '@/experiences/admin/access';
import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ActionForm } from '@/experiences/admin/action-form';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { requestDropAction, requestSwapAction } from '@/experiences/employee/actions/schedule';
import { ClockCard } from '@/experiences/time-clock/clock-card';
import { getMyScheduleLocations } from '@/experiences/schedule/locations';
import {
  loadNames,
  loadScheduleLookups,
  nameOf,
  placeOf,
  zoneOf,
} from '@/experiences/schedule/lookups';
import { DayBadge, ScheduleNav } from '@/experiences/schedule/ui';
import { addDays } from '@/lib/time';
import { firstParam, parsePage } from '@/lib/paging';
import {
  formatShiftRange,
  getSchedule,
  groupShiftsByDay,
  listMyUpcomingShifts,
  listScheduleShifts,
  listSwapCandidates,
  notStarted,
  todayIn,
  weekStartOf,
} from '@/domains/staffing';

export const metadata = { title: 'Schedule | Rec Reports' };

export default async function SchedulePage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, personId, access } = await requireStaffArea();
  if (!access.schedule) notFound();
  const sp = await searchParams;
  const page = parsePage(sp.page);

  const [lookups, places] = await Promise.all([
    loadScheduleLookups(orgId),
    getMyScheduleLocations(orgId),
  ]);
  const location = places.find((l) => l.id === firstParam(sp.location)) ?? places[0];
  const zone = location?.timezone ?? 'UTC';
  const weekParam = firstParam(sp.week);
  const week =
    weekStartOf(
      weekParam && /^\d{4}-\d{2}-\d{2}$/.test(weekParam) ? weekParam : todayIn(zone),
      lookups.weekStartsOn,
    ) ?? todayIn(zone);

  const [mine, schedule] = await Promise.all([
    personId ? listMyUpcomingShifts(orgId, personId, page) : Promise.resolve(null),
    location ? getSchedule(orgId, location.id, week) : Promise.resolve(null),
  ]);
  const weekShifts =
    schedule && schedule.ok && schedule.data
      ? await listScheduleShifts(orgId, schedule.data.id)
      : null;
  const visibleWeek =
    weekShifts && weekShifts.ok ? weekShifts.data.filter((s) => s.status === 'scheduled') : [];
  const myRows = mine && mine.ok ? mine.data.rows : [];
  const names = await loadNames(orgId, [...visibleWeek.map((s) => s.assigned_person_id)]);

  // People the database lets this person offer each shift to (names only).
  const candidates = new Map<string, { person_id: string; display_name: string }[]>(
    personId
      ? await Promise.all(
          myRows
            .filter((s) => notStarted(s.starts_at))
            .map(async (s) => {
              const res = await listSwapCandidates(s.id);
              return [s.id, res.ok ? res.data : []] as const;
            }),
        )
      : [],
  );

  const { userId } = await getSessionContext();

  return (
    <main>
      <OfflineSetup
        owner={userId}
        scheduleOrg={personId ? orgId : undefined}
        scheduleShownAt={currentTimeMs()}
      />
      <h1>Schedule</h1>
      {access.timeClock ? (
        <ClockCard
          orgId={orgId}
          personId={personId}
          back="/app/schedule"
          status={firstParam(sp.clock)}
        />
      ) : null}
      <ScheduleNav />
      {(await getAdminAccess(orgId)).canSchedule ? (
        <Link
          href="/app/admin/schedule"
          className="card mb-5 flex items-center gap-3 p-4 text-ink no-underline hover:bg-surface-2"
        >
          <span className="grid size-10 shrink-0 place-items-center rounded-xl bg-brand-soft text-brand">
            <Icon name="calendar" />
          </span>
          <span className="flex-1">
            <span className="block font-semibold">Build the staff schedule</span>
            <span className="block text-sm text-muted">
              The week board, requests and setup, in Admin.
            </span>
          </span>
          <Icon name="chevronRight" className="size-5 text-muted" />
        </Link>
      ) : null}

      <h2>My next shifts</h2>
      <p>
        Your own shifts also open without a connection:{' '}
        <Link href="/app/schedule/mine">My shifts</Link>.
      </p>
      {mine && !mine.ok ? <ErrorMessage message={mine.message} /> : null}
      {mine && mine.ok && myRows.length === 0 ? <p>You have no upcoming shifts.</p> : null}
      <ul>
        {myRows.map((s) => (
          <li key={s.id}>
            <div className="flex items-center gap-3">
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
            </div>
            {notStarted(s.starts_at) ? (
              <details>
                <summary>Swap or drop this shift</summary>
                <ActionForm action={requestSwapAction} submitLabel="Offer swap">
                  <input type="hidden" name="shift_id" value={s.id} />
                  <p>
                    <label>
                      Offer it to{' '}
                      <select name="to_person_id" required defaultValue="">
                        <option value="" disabled>
                          Choose a person
                        </option>
                        {(candidates.get(s.id) ?? []).map((p) => (
                          <option key={p.person_id} value={p.person_id}>
                            {p.display_name}
                          </option>
                        ))}
                      </select>
                    </label>
                  </p>
                  <p>
                    <label>
                      Want a shift in return? (optional){' '}
                      <select name="counter_shift_id" defaultValue="">
                        <option value="">No, just give mine away</option>
                        {visibleWeek
                          .filter(
                            (c) =>
                              c.location_id === s.location_id &&
                              c.assigned_person_id !== null &&
                              c.assigned_person_id !== personId &&
                              notStarted(c.starts_at),
                          )
                          .map((c) => (
                            <option key={c.id} value={c.id}>
                              {nameOf(names, c.assigned_person_id)}:{' '}
                              {formatShiftRange(
                                c.starts_at,
                                c.ends_at,
                                zoneOf(lookups, c.location_id),
                              )}
                            </option>
                          ))}
                      </select>
                    </label>
                  </p>
                  <p>
                    A plain swap can be approved at once when your organization allows it. A swap
                    with a shift in return always goes to a manager. The shift must be theirs.
                  </p>
                  <p>
                    <label>
                      Note (optional) <input name="note" maxLength={500} />
                    </label>
                  </p>
                </ActionForm>
                <ActionForm action={requestDropAction} submitLabel="Ask to drop it">
                  <input type="hidden" name="shift_id" value={s.id} />
                  <p>A manager decides. Until then the shift is still yours.</p>
                  <p>
                    <label>
                      Note (optional) <input name="note" maxLength={500} />
                    </label>
                  </p>
                </ActionForm>
              </details>
            ) : null}
          </li>
        ))}
      </ul>
      {mine && mine.ok ? (
        <Pager
          path="/app/schedule"
          page={mine.data.page}
          total={mine.data.total}
          pageSize={mine.data.pageSize}
          params={{ location: location?.id, week }}
        />
      ) : null}

      <h2>The week at my location</h2>
      {places.length > 1 ? (
        <form method="get">
          <label>
            Location{' '}
            <select name="location" defaultValue={location?.id}>
              {places.map((l) => (
                <option key={l.id} value={l.id}>
                  {l.name}
                </option>
              ))}
            </select>
          </label>{' '}
          <input type="hidden" name="week" value={week} />
          <button type="submit">Show</button>
        </form>
      ) : null}
      {!location ? <p>You have no location yet.</p> : null}
      {location ? (
        <>
          <p>
            Week of {week}. Times are in {zone}.{' '}
            <Link href={`/app/schedule?location=${location.id}&week=${addDays(week, -7)}`}>
              Earlier week
            </Link>
            {' | '}
            <Link href={`/app/schedule?location=${location.id}&week=${addDays(week, 7)}`}>
              Later week
            </Link>
          </p>
          {schedule && !schedule.ok ? <ErrorMessage message={schedule.message} /> : null}
          {weekShifts && !weekShifts.ok ? <ErrorMessage message={weekShifts.message} /> : null}
          {!weekShifts ? <p>No schedule is published for this week yet.</p> : null}
          {weekShifts && weekShifts.ok
            ? groupShiftsByDay(visibleWeek, zone, week).map((day) => (
                <section key={day.date}>
                  <h3>{day.label}</h3>
                  {day.shifts.length === 0 ? <p>No shifts.</p> : null}
                  <ul>
                    {day.shifts.map((s) => (
                      <li key={s.id}>
                        {formatShiftRange(s.starts_at, s.ends_at, zone)}:{' '}
                        {lookups.positions.get(s.position_id) ?? 'Shift'},{' '}
                        {s.assigned_person_id === personId
                          ? 'you'
                          : nameOf(names, s.assigned_person_id)}
                        {s.assigned_person_id === null ? (
                          <>
                            {' '}
                            (<Link href="/app/schedule/open">ask for it</Link>)
                          </>
                        ) : null}
                      </li>
                    ))}
                  </ul>
                </section>
              ))
            : null}
        </>
      ) : null}
    </main>
  );
}
