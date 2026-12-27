import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { hasPermission, requireAdminArea } from '@/experiences/admin/access';
import { ErrorMessage } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { choosePlace } from '@/experiences/maintenance/places';
import { choosePeriod } from '@/experiences/time-clock/period';
import { PeriodLinks } from '@/experiences/time-clock/period-links';
import { PrintButton } from '@/experiences/time-clock/print-button';
import {
  decimalHours,
  getPayrollReport,
  idSchema,
  localDateOf,
  payrollHours,
  periodLabel,
  personLabel,
  shortDate,
  timesheetStatusLabel,
} from '@/domains/time-clock';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Payroll report | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/time/payroll';

export default async function PayrollPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, orgName } = await requireAdminArea('canTimeClock');
  const sp = await searchParams;
  // "All locations" is for organization-scope time clock admins; the database checks it again.
  const orgWide = await hasPermission(orgId, null, 'time_clock', 'admin');
  const wantsAll = orgWide && firstParam(sp.location) === 'all';
  const choice = await choosePlace(
    orgId,
    'time_clock',
    'admin',
    wantsAll ? undefined : firstParam(sp.location),
  );
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage the time clock at any location.</p>;
  const { location, places } = choice;
  const chosen = await choosePeriod(orgId, location.timezone, firstParam(sp.period));
  if (!chosen.ok) return <ErrorMessage message={chosen.message} />;
  if (!chosen.data) return <p>No pay periods to show.</p>;
  const { periods, selected } = chosen.data;
  const scope = wantsAll ? null : location.id;
  const locationId = scope === null ? null : idSchema.parse(scope);
  const report = await getPayrollReport(orgId, {
    location_id: locationId,
    period_start: selected.starts_on,
  });
  const printed = localDateOf(currentTimeMs(), location.timezone);
  const rows = report.ok ? report.data : [];
  const sum = (pick: (r: (typeof rows)[number]) => number) => rows.reduce((t, r) => t + pick(r), 0);
  const notApproved = rows.filter((r) => r.status !== 'approved').length;
  const noNumber = rows.filter((r) => !r.employee_number?.trim()).length;
  const choices = [
    ...(orgWide ? [{ id: 'all', name: 'All locations' }] : []),
    ...places.map((p) => ({ id: p.id, name: p.name })),
  ];
  const current = wantsAll ? 'all' : location.id;

  return (
    <main>
      <div className="no-print">
        <ModuleConsole name="time" />
        <p>
          <Link
            href={buildHref('/app/admin/time/timesheets', {
              location: location.id,
              period: selected.starts_on,
            })}
          >
            Timesheets
          </Link>
        </p>
        <nav aria-label="Location" className="-mx-4 mb-4 overflow-x-auto px-4">
          <ul className="flex gap-2">
            {choices.map((c) => (
              <li key={c.id} className="shrink-0">
                {c.id === current ? (
                  <span
                    aria-current="page"
                    className="flex min-h-9 items-center rounded-full bg-ink px-3.5 text-sm font-semibold text-surface"
                  >
                    {c.name}
                  </span>
                ) : (
                  <Link
                    href={buildHref(PATH, { location: c.id, period: selected.starts_on })}
                    className="flex min-h-9 items-center rounded-full border border-line bg-surface px-3.5 text-sm font-semibold text-ink no-underline hover:bg-surface-2"
                  >
                    {c.name}
                  </Link>
                )}
              </li>
            ))}
          </ul>
        </nav>
        <div className="no-print">
          <PeriodLinks
            periods={periods}
            selected={selected.starts_on}
            path={PATH}
            params={{ location: current }}
          />
        </div>
        <PrintButton />
        {rows.length > 0 ? (
          <form
            method="get"
            action="/app/admin/time/payroll/file"
            className="card p-4"
            style={{ marginTop: '1rem' }}
          >
            <h2>File for payroll</h2>
            <input type="hidden" name="location" value={current} />
            <input type="hidden" name="period" value={selected.starts_on} />
            <p>
              <label>
                Each line is{' '}
                <select name="layout" defaultValue="people">
                  <option value="people">one person, with regular and overtime hours</option>
                  <option value="pay_codes">one pay code (REG or OT) for a person</option>
                </select>
              </label>
            </p>
            <p>
              <label>
                File type{' '}
                <select name="format" defaultValue="csv">
                  <option value="csv">CSV</option>
                  <option value="xlsx">Excel</option>
                </select>
              </label>
            </p>
            {notApproved > 0 ? (
              <p>
                <label>
                  <input type="checkbox" name="unapproved" value="yes" /> Include hours that are not
                  approved yet (left out otherwise)
                </label>
              </p>
            ) : null}
            {noNumber > 0 ? (
              <p role="status">
                {noNumber} {noNumber === 1 ? 'line has' : 'lines have'} no employee number. Most
                payroll companies match people by it. Add it on the person&apos;s page.
              </p>
            ) : null}
            <button type="submit" className="btn btn-secondary">
              Download file
            </button>
          </form>
        ) : null}
      </div>

      <section aria-labelledby="payroll-title">
        <h2 id="payroll-title">
          {orgName}: payroll, {periodLabel(selected.starts_on, selected.ends_on)}
        </h2>
        <p>
          {wantsAll ? 'All locations' : location.name}
          {printed ? `. Printed ${shortDate(printed, true)}.` : ''}
        </p>
        {!report.ok ? <ErrorMessage message={report.message} /> : null}
        {report.ok && rows.length === 0 ? <p>Nobody has hours in this pay period.</p> : null}
        {notApproved > 0 ? (
          <p role="status">
            <strong>
              {notApproved} {notApproved === 1 ? 'line is' : 'lines are'} not approved yet.
            </strong>{' '}
            They are marked below. Hours may still change.
          </p>
        ) : null}
        {rows.length > 0 ? (
          <div className="payroll-wrap">
            <table className="payroll-table">
              <thead>
                <tr>
                  {wantsAll ? <th scope="col">Location</th> : null}
                  <th scope="col">Person</th>
                  <th scope="col">Emp #</th>
                  <th scope="col" className="num">
                    Regular (h)
                  </th>
                  <th scope="col" className="num">
                    Overtime (h)
                  </th>
                  <th scope="col" className="num">
                    Breaks (h)
                  </th>
                  <th scope="col" className="num">
                    Worked (h)
                  </th>
                  <th scope="col">Status</th>
                </tr>
              </thead>
              <tbody>
                {rows.map((r, i) => (
                  <tr
                    key={`${r.location_id ?? r.location_name}-${r.person_id ?? i}`}
                    className={r.status === 'approved' ? undefined : 'not-approved'}
                  >
                    {wantsAll ? <td>{r.location_name}</td> : null}
                    <td>{personLabel(r)}</td>
                    <td>{r.employee_number ?? ''}</td>
                    <td className="num">{payrollHours(r).regular}</td>
                    <td className="num">{decimalHours(r.overtime_minutes)}</td>
                    <td className="num">{decimalHours(r.break_minutes)}</td>
                    <td className="num">{decimalHours(r.worked_minutes)}</td>
                    <td>
                      {r.status === 'approved' ? (
                        <>
                          Approved
                          {r.approved_by_name ? ` by ${r.approved_by_name}` : ''}
                        </>
                      ) : (
                        <strong>
                          Not approved ({timesheetStatusLabel(r.status).toLowerCase()})
                        </strong>
                      )}
                      {r.open_punches > 0 ? <> Still clocked in.</> : null}
                    </td>
                  </tr>
                ))}
              </tbody>
              <tfoot>
                <tr>
                  <td colSpan={wantsAll ? 3 : 2}>Total</td>
                  <td className="num">{decimalHours(sum((r) => r.regular_minutes))}</td>
                  <td className="num">{decimalHours(sum((r) => r.overtime_minutes))}</td>
                  <td className="num">{decimalHours(sum((r) => r.break_minutes))}</td>
                  <td className="num">{decimalHours(sum((r) => r.worked_minutes))}</td>
                  <td />
                </tr>
              </tfoot>
            </table>
          </div>
        ) : null}
      </section>
    </main>
  );
}
