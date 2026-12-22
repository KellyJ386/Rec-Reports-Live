import { ModuleConsole } from '@/experiences/admin/module-console';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import { saveReportEmailsAction } from '@/experiences/admin/actions/report-emails';
import { ErrorMessage } from '@/experiences/admin/ui';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { PERIODS, PERIOD_LABELS, listPeriodReportPeople } from '@/domains/reports';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Report emails | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/report-emails';

export default async function ReportEmailsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canReportEmails');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'reports', 'admin', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage reports at any location.</p>;
  const { location, places } = choice;
  const people = await listPeriodReportPeople(location.id);

  return (
    <main>
      <ModuleConsole name="system" />
      <LocationLinks places={places} currentId={location.id} path={PATH} />
      <p>
        A summary of {location.name} is emailed after each week, month, quarter and year. Everyone
        who manages reports here gets every one unless you turn it off. Anyone else who can see
        reports here can be turned on. Each email only counts the parts that person can see.
      </p>
      {!people.ok ? <ErrorMessage message={people.message} /> : null}
      {people.ok && people.data.length === 0 ? <p>No one can see reports here yet.</p> : null}
      {people.ok && people.data.length > 0 ? (
        <ul className="grid gap-3">
          {people.data.map((p) => (
            <li key={p.person_id} className="card p-4">
              <p className="mt-0 font-semibold">
                {p.name}
                {p.is_default_recipient ? (
                  <span className="ml-2 text-sm font-normal text-muted">Manages reports</span>
                ) : null}
              </p>
              <ActionForm action={saveReportEmailsAction} submitLabel="Save">
                <input type="hidden" name="location_id" value={location.id} />
                <input type="hidden" name="person_id" value={p.person_id} />
                <fieldset className="flex flex-wrap gap-4">
                  <legend className="sr-only">Emails for {p.name}</legend>
                  {PERIODS.map((period) => (
                    <label key={period} className="inline-flex items-center gap-2">
                      <input type="hidden" name={`was_${period}`} value={String(p[period])} />
                      <input type="checkbox" name={period} defaultChecked={p[period]} />
                      {PERIOD_LABELS[period]}
                    </label>
                  ))}
                </fieldset>
              </ActionForm>
            </li>
          ))}
        </ul>
      ) : null}
      <p className="text-sm text-muted">
        Weekly emails start on the organization&apos;s first day of the week. Monthly on the 1st,
        quarterly on Jan 1, Apr 1, Jul 1 and Oct 1, year-end on Jan 1, in this location&apos;s time
        zone.
      </p>
    </main>
  );
}
