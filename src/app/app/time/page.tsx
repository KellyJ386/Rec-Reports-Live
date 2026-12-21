import { Chip } from '@/experiences/ui/chip';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { getLocationsWithPermission } from '@/experiences/admin/access';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { ClockCard } from '@/experiences/time-clock/clock-card';
import { PinSection } from '@/experiences/time-clock/pin-section';
import { TimesheetSection } from '@/experiences/time-clock/timesheet-section';
import {
  MY_TIME_DAYS,
  clockText,
  dayHeading,
  flagLabels,
  formatMinutes,
  listMyPunches,
  localDateOf,
  myTimeRange,
  workedMinutes,
  type MyPunchRow,
} from '@/domains/time-clock';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'My time | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function MyTimePage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, personId, access } = await requireStaffArea();
  if (!access.timeClock) notFound();
  const sp = await searchParams;
  // The days are counted in the zone of the first location where the person uses the time clock.
  const places = await getLocationsWithPermission(orgId, 'time_clock', 'view');
  const zone = places.ok ? (places.data[0]?.timezone ?? 'UTC') : 'UTC';
  const range = myTimeRange(currentTimeMs(), zone);
  const punches = range ? await listMyPunches(range) : null;
  return (
    <main>
      <h1>My time</h1>
      <ClockCard orgId={orgId} personId={personId} back="/app/time" status={firstParam(sp.clock)} />
      <TimesheetSection orgId={orgId} zone={zone} asked={firstParam(sp.period)} />
      <PinSection orgId={orgId} zone={zone} />
      <h2>The last {MY_TIME_DAYS} days</h2>
      {!punches ? <ErrorMessage message="Could not work out today's date. Try again." /> : null}
      {punches && !punches.ok ? <ErrorMessage message={punches.message} /> : null}
      {punches && punches.ok ? <PunchList rows={punches.data} /> : null}
      <p>
        Something wrong? Ask a manager to fix it. Fixed punches are marked &quot;Fixed by a
        manager&quot;.
      </p>
    </main>
  );
}

function PunchList({ rows }: { rows: MyPunchRow[] }) {
  if (rows.length === 0) return <p>No punches in these days.</p>;
  const total = rows.reduce(
    (sum, r) => sum + (workedMinutes(r.clock_in_at, r.clock_out_at, r.break_minutes) ?? 0),
    0,
  );
  const days = new Map<string, MyPunchRow[]>();
  for (const r of rows) {
    const day = localDateOf(Date.parse(r.clock_in_at), r.location_timezone) ?? r.clock_in_at;
    days.set(day, [...(days.get(day) ?? []), r]);
  }
  return (
    <>
      <p className="card my-3 flex items-center justify-between gap-3 p-4">
        <span className="text-sm text-muted">
          Worked in these days (closed punches, breaks taken off)
        </span>
        <strong className="text-2xl tracking-tight tabular-nums">{formatMinutes(total)}</strong>
      </p>
      {[...days.entries()].map(([day, list]) => (
        <section key={day}>
          <h3>{dayHeading(day)}</h3>
          <ul>
            {list.map((r) => {
              const worked = workedMinutes(r.clock_in_at, r.clock_out_at, r.break_minutes);
              const flags = flagLabels(r);
              return (
                <li key={r.punch_id}>
                  <p className="flex flex-wrap items-baseline justify-between gap-2">
                    <strong className="tabular-nums">
                      {clockText(r.clock_in_at, r.location_timezone)} to{' '}
                      {r.clock_out_at
                        ? clockText(r.clock_out_at, r.location_timezone)
                        : 'now (open)'}
                    </strong>
                    {worked !== null ? (
                      <span className="font-semibold tabular-nums">{formatMinutes(worked)}</span>
                    ) : null}
                  </p>
                  <p className="mt-0.5 text-sm text-muted">
                    {r.location_name}
                    {r.break_minutes > 0 ? ` · break ${formatMinutes(r.break_minutes)}` : ''}
                    {r.shift_starts_at && r.shift_ends_at
                      ? ` · shift ${clockText(r.shift_starts_at, r.location_timezone)} to ${clockText(r.shift_ends_at, r.location_timezone)}`
                      : ''}
                  </p>
                  {flags.length > 0 || r.edited ? (
                    <p className="mt-1.5 flex flex-wrap gap-1.5">
                      {flags.map((f) => (
                        <Chip key={f} tone="warn">
                          {f}
                        </Chip>
                      ))}
                      {r.edited ? <Chip>Fixed by a manager</Chip> : null}
                    </p>
                  ) : null}
                </li>
              );
            })}
          </ul>
        </section>
      ))}
    </>
  );
}
