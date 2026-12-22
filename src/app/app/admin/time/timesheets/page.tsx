import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import { approveSelectedAction } from '@/experiences/admin/actions/timesheets';
import { ErrorMessage } from '@/experiences/admin/ui';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { choosePeriod } from '@/experiences/time-clock/period';
import { PeriodLinks } from '@/experiences/time-clock/period-links';
import { Chip } from '@/experiences/ui/chip';
import {
  decimalHours,
  formatMinutes,
  getTimesheetSummary,
  periodLabel,
  personLabel,
  timesheetStatusLabel,
} from '@/domains/time-clock';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Timesheets | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/time/timesheets';

export default async function TimesheetsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canTimeClock');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'time_clock', 'admin', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage the time clock at any location.</p>;
  const { location, places } = choice;
  const chosen = await choosePeriod(orgId, location.timezone, firstParam(sp.period));
  if (!chosen.ok) return <ErrorMessage message={chosen.message} />;
  if (!chosen.data) return <p>No pay periods to show.</p>;
  const { periods, selected } = chosen.data;
  const rows = await getTimesheetSummary({
    location_id: location.id,
    period_start: selected.starts_on,
  });

  return (
    <main>
      <ModuleConsole name="time" />
      <p>
        <Link href={buildHref('/app/admin/time', { location: location.id })}>
          Back to the time clock
        </Link>{' '}
        |{' '}
        <Link
          href={buildHref('/app/admin/time/payroll', {
            location: location.id,
            period: selected.starts_on,
          })}
        >
          Payroll report
        </Link>
      </p>
      <LocationLinks
        places={places}
        currentId={location.id}
        path={PATH}
        params={{ period: selected.starts_on }}
      />
      <PeriodLinks
        periods={periods}
        selected={selected.starts_on}
        path={PATH}
        params={{ location: location.id }}
      />
      <h2>{periodLabel(selected.starts_on, selected.ends_on)}</h2>
      {!rows.ok ? <ErrorMessage message={rows.message} /> : null}
      {rows.ok && rows.data.length === 0 ? <p>Nobody has hours in this pay period.</p> : null}
      {rows.ok && rows.data.length > 0 ? (
        <ActionForm action={approveSelectedAction} submitLabel="Approve selected">
          <input type="hidden" name="location_id" value={location.id} />
          <input type="hidden" name="period_start" value={selected.starts_on} />
          <table>
            <thead>
              <tr>
                <th scope="col">
                  <span className="sr-only">Pick</span>
                </th>
                <th scope="col">Person</th>
                <th scope="col">Worked</th>
                <th scope="col">Overtime</th>
                <th scope="col">Status</th>
                <th scope="col">Check</th>
              </tr>
            </thead>
            <tbody>
              {rows.data.map((r) => {
                const name = personLabel(r);
                const notes = [
                  r.open_punches > 0 ? 'Still clocked in' : null,
                  r.edited_count > 0 ? `${r.edited_count} fixed` : null,
                  r.off_site_count > 0 ? `${r.off_site_count} outside` : null,
                ].filter((x): x is string => x !== null);
                return (
                  <tr key={r.person_id}>
                    <td>
                      {r.status === 'approved' ? null : (
                        <input
                          type="checkbox"
                          name="person_id"
                          value={r.person_id}
                          aria-label={`Select ${name}`}
                        />
                      )}
                    </td>
                    <td>
                      <Link
                        href={buildHref(`${PATH}/${r.person_id}`, {
                          location: location.id,
                          period: selected.starts_on,
                        })}
                      >
                        {name}
                      </Link>
                      {r.employee_number ? <small> #{r.employee_number}</small> : null}
                    </td>
                    <td>
                      {formatMinutes(r.worked_minutes)}{' '}
                      <small>({decimalHours(r.worked_minutes)})</small>
                    </td>
                    <td>{r.overtime_minutes > 0 ? formatMinutes(r.overtime_minutes) : 'None'}</td>
                    <td>
                      <Chip
                        tone={
                          r.status === 'approved'
                            ? 'ok'
                            : r.status === 'confirmed'
                              ? 'brand'
                              : 'neutral'
                        }
                      >
                        {timesheetStatusLabel(r.status)}
                      </Chip>
                    </td>
                    <td>
                      {notes.map((n) => (
                        <Chip key={n} tone="warn">
                          {n}
                        </Chip>
                      ))}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
          {rows.data.length >= 2000 ? <p>Only the first 2,000 people are shown.</p> : null}
        </ActionForm>
      ) : null}
      <p className="text-sm text-muted">
        You cannot approve your own hours, or the hours of people at your level or above. Approving
        needs everyone clocked out and the pay period over.
      </p>
    </main>
  );
}
