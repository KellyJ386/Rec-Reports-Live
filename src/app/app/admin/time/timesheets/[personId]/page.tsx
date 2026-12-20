import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { guidParam } from '@/experiences/admin/page-params';
import { requireAdminArea } from '@/experiences/admin/access';
import { approveOneAction, reopenAction } from '@/experiences/admin/actions/timesheets';
import { ErrorMessage } from '@/experiences/admin/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { choosePeriod } from '@/experiences/time-clock/period';
import { Chip } from '@/experiences/ui/chip';
import { getPersonNames } from '@/domains/identity';
import {
  MAX_REASON,
  clockText,
  dayHeading,
  decimalHours,
  flagLabels,
  formatMinutes,
  geoBadges,
  getTimesheetDetail,
  getTimesheetStatus,
  periodLabel,
  timesheetStatusLabel,
} from '@/domains/time-clock';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Timesheet | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function PersonTimesheetPage({
  params,
  searchParams,
}: {
  params: Promise<{ personId: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canTimeClock');
  const personId = guidParam((await params).personId);
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'time_clock', 'admin', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage the time clock at any location.</p>;
  const { location } = choice;
  const zone = location.timezone;
  const chosen = await choosePeriod(orgId, zone, firstParam(sp.period));
  if (!chosen.ok) return <ErrorMessage message={chosen.message} />;
  if (!chosen.data) return <p>No pay periods to show.</p>;
  const { selected } = chosen.data;
  const q = { location_id: location.id, person_id: personId, period_start: selected.starts_on };
  const [header, punches, names] = await Promise.all([
    getTimesheetStatus(q),
    getTimesheetDetail(q),
    getPersonNames(orgId, [personId]),
  ]);
  const name = (names.ok ? names.data[personId] : undefined) ?? 'Team member';
  const back = buildHref('/app/admin/time/timesheets', {
    location: location.id,
    period: selected.starts_on,
  });
  const status = header.ok && header.data ? header.data.status : 'open';

  return (
    <main>
      <h1>{name}</h1>
      <p>
        <Link href={back}>Back to timesheets</Link>
      </p>
      <p>
        {location.name}, {periodLabel(selected.starts_on, selected.ends_on)}{' '}
        <Chip tone={status === 'approved' ? 'ok' : status === 'confirmed' ? 'brand' : 'neutral'}>
          {timesheetStatusLabel(status)}
        </Chip>
      </p>
      {!header.ok ? <ErrorMessage message={header.message} /> : null}
      {header.ok && header.data ? (
        <p className="card p-4">
          Worked <strong>{formatMinutes(header.data.worked_minutes)}</strong> (
          {decimalHours(header.data.worked_minutes)} h). Regular{' '}
          {formatMinutes(header.data.regular_minutes)}, overtime{' '}
          {formatMinutes(header.data.overtime_minutes)}, breaks{' '}
          {formatMinutes(header.data.break_minutes)}.
          {header.data.open_punches > 0 ? ' Still clocked in: clock them out first.' : ''}
          {header.data.approved_at && header.data.approved_by_name
            ? ` Approved by ${header.data.approved_by_name}.`
            : ''}
        </p>
      ) : null}

      {!punches.ok ? <ErrorMessage message={punches.message} /> : null}
      {punches.ok && punches.data.length === 0 ? <p>No punches in this pay period.</p> : null}
      {punches.ok && punches.data.length > 0 ? (
        <ul>
          {punches.data.map((r) => {
            const flags = flagLabels({ ...r, no_show: false });
            const badges = geoBadges(r);
            return (
              <li key={r.punch_id}>
                <p>
                  <strong>{dayHeading(r.local_date)}</strong>: {clockText(r.clock_in_at, zone)} to{' '}
                  {r.clock_out_at ? clockText(r.clock_out_at, zone) : 'not clocked out'}
                  {r.break_minutes ? `, break ${formatMinutes(r.break_minutes)}` : ''}
                  {r.worked_minutes !== null ? `, worked ${formatMinutes(r.worked_minutes)}` : ''}
                  {r.overtime_minutes ? ` (overtime ${formatMinutes(r.overtime_minutes)})` : ''}
                </p>
                <p>
                  {[...flags, ...(r.edited ? ['Fixed'] : [])].map((f) => (
                    <Chip key={f} tone="warn">
                      {f}
                    </Chip>
                  ))}
                  {badges.map((b) => (
                    <Chip key={b} tone={b === 'Outside' ? 'warn' : 'neutral'}>
                      {b}
                    </Chip>
                  ))}{' '}
                  {status === 'approved' ? null : (
                    <Link
                      href={buildHref('/app/admin/time', {
                        location: location.id,
                        date: r.local_date,
                      })}
                    >
                      Fix
                    </Link>
                  )}
                </p>
              </li>
            );
          })}
        </ul>
      ) : null}

      {status === 'approved' ? (
        <section aria-labelledby="reopen">
          <h2 id="reopen">Reopen</h2>
          <p>
            Reopening lets you fix punches again. Say why: it is kept with the timesheet. The person
            confirms and you approve again afterward.
          </p>
          <ActionForm action={reopenAction} submitLabel="Reopen timesheet">
            <input type="hidden" name="location_id" value={location.id} />
            <input type="hidden" name="person_id" value={personId} />
            <input type="hidden" name="period_start" value={selected.starts_on} />
            <p>
              <label>
                Why (required){' '}
                <input name="reason" required maxLength={MAX_REASON} autoComplete="off" />
              </label>
            </p>
          </ActionForm>
        </section>
      ) : (
        <section aria-labelledby="approve">
          <h2 id="approve">Approve</h2>
          <p>
            Approving locks the hours. The pay period must be over and nobody still clocked in. You
            cannot approve your own hours.
          </p>
          <ActionForm action={approveOneAction} submitLabel="Approve">
            <input type="hidden" name="location_id" value={location.id} />
            <input type="hidden" name="person_id" value={personId} />
            <input type="hidden" name="period_start" value={selected.starts_on} />
          </ActionForm>
        </section>
      )}
    </main>
  );
}
