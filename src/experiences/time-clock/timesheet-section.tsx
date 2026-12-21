import 'server-only';
// "Timesheet" on My time: the pay period picker, hours by day, totals per location, the status
// and, once the period has ended, "These hours are right". Reads only the caller's own hours
// (my_timesheets and my_punches).
import { ActionForm } from '@/experiences/admin/action-form';
import { ErrorMessage } from '@/experiences/admin/ui';
import { confirmTimesheetAction } from '@/experiences/employee/actions/timesheets';
import { Chip } from '@/experiences/ui/chip';
import {
  dayHeading,
  decimalHours,
  formatMinutes,
  listMyPunches,
  listMyTimesheets,
  localDateOf,
  periodLabel,
  timesheetStatusLabel,
  workedMinutes,
  type MyPunchRow,
} from '@/domains/time-clock';
import { choosePeriod } from './period';
import { PeriodLinks } from './period-links';

export async function TimesheetSection({
  orgId,
  zone,
  asked,
}: {
  orgId: string;
  zone: string;
  asked: string | undefined;
}) {
  const chosen = await choosePeriod(orgId, zone, asked);
  if (!chosen.ok) return <ErrorMessage message={chosen.message} />;
  if (!chosen.data) return null;
  const { periods, selected } = chosen.data;
  const [sheets, punches] = await Promise.all([
    listMyTimesheets(selected.starts_on),
    listMyPunches({ from: selected.starts_on, to: selected.ends_on }),
  ]);
  return (
    <section aria-labelledby="my-timesheet">
      <h2 id="my-timesheet">Timesheet</h2>
      <PeriodLinks periods={periods} selected={selected.starts_on} path="/app/time" />
      <p className="text-sm text-muted">{periodLabel(selected.starts_on, selected.ends_on)}</p>
      {!sheets.ok ? <ErrorMessage message={sheets.message} /> : null}
      {sheets.ok && sheets.data.length === 0 ? <p>No hours in this pay period.</p> : null}
      {sheets.ok
        ? sheets.data.map((s) => (
            <div key={s.location_id} className="card my-3 p-4">
              <p className="flex flex-wrap items-baseline justify-between gap-2">
                <strong>{s.location_name}</strong>
                <Chip
                  tone={
                    s.status === 'approved' ? 'ok' : s.status === 'confirmed' ? 'brand' : 'neutral'
                  }
                >
                  {timesheetStatusLabel(s.status)}
                </Chip>
              </p>
              <p className="mt-1 flex flex-wrap items-baseline justify-between gap-2">
                <span className="text-sm text-muted">
                  Worked ({decimalHours(s.worked_minutes)} hours)
                  {s.overtime_minutes > 0 ? `, overtime ${formatMinutes(s.overtime_minutes)}` : ''}
                </span>
                <strong className="text-2xl tracking-tight tabular-nums">
                  {formatMinutes(s.worked_minutes)}
                </strong>
              </p>
              {s.can_confirm ? (
                <ActionForm action={confirmTimesheetAction} submitLabel="These hours are right">
                  <input type="hidden" name="location_id" value={s.location_id} />
                  <input type="hidden" name="period_start" value={selected.starts_on} />
                </ActionForm>
              ) : null}
            </div>
          ))
        : null}
      {punches.ok ? <DayTotals rows={punches.data} /> : <ErrorMessage message={punches.message} />}
      <p className="text-sm text-muted">
        Something wrong? Ask a manager to fix it before you confirm. An approved timesheet cannot
        change unless a manager reopens it.
      </p>
    </section>
  );
}

function DayTotals({ rows }: { rows: MyPunchRow[] }) {
  if (rows.length === 0) return null;
  const days = new Map<string, number>();
  for (const r of rows) {
    const day = localDateOf(Date.parse(r.clock_in_at), r.location_timezone) ?? r.clock_in_at;
    days.set(
      day,
      (days.get(day) ?? 0) + (workedMinutes(r.clock_in_at, r.clock_out_at, r.break_minutes) ?? 0),
    );
  }
  return (
    <ul aria-label="Hours by day">
      {[...days.entries()]
        .sort((a, b) => (a[0] < b[0] ? 1 : -1))
        .map(([day, minutes]) => (
          <li key={day}>
            <p className="flex items-baseline justify-between gap-2">
              <span>{dayHeading(day)}</span>
              <strong className="tabular-nums">{formatMinutes(minutes)}</strong>
            </p>
          </li>
        ))}
    </ul>
  );
}
