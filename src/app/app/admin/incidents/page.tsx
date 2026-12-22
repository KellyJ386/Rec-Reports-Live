import { ModuleConsole } from '@/experiences/admin/module-console';
import { z } from 'zod';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { Filters, ReportList } from '@/experiences/incidents/admin-views';
import { REPORT_STATUSES, listLookups, listReports } from '@/domains/incidents';
import { firstParam, parsePage } from '@/lib/paging';

export const metadata = { title: 'Incidents | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/incidents';

export default async function AdminIncidentsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canIncidents');
  const query = await searchParams;
  const page = parsePage(query.page);
  const places = await getLocationsWithPermission(orgId, 'incidents', 'admin');
  if (!places.ok) return <ErrorMessage message={places.message} />;
  const status = REPORT_STATUSES.find((s) => s === firstParam(query.status));
  const asked = z.guid().safeParse(firstParam(query.location));
  const location = asked.success ? places.data.find((l) => l.id === asked.data) : undefined;
  const locationIds = location ? [location.id] : places.data.map((l) => l.id);
  const [reports, lookups] = await Promise.all([
    listReports(orgId, { kind: 'incident', status, locationIds }, page),
    listLookups(orgId, true),
  ]);
  return (
    <main>
      <ModuleConsole name="incidents" />
      <p>Reports from staff at the locations you manage.</p>
      <Filters path={PATH} status={status} locationId={location?.id} places={places.data} />
      {!reports.ok ? <ErrorMessage message={reports.message} /> : null}
      {reports.ok && reports.data.rows.length === 0 ? <p>No reports match.</p> : null}
      {reports.ok ? (
        <>
          <ReportList
            basePath={PATH}
            rows={reports.data.rows}
            places={new Map(places.data.map((l) => [l.id, l]))}
            lookups={lookups.ok ? lookups.data : []}
          />
          <Pager
            path={PATH}
            page={reports.data.page}
            total={reports.data.total}
            pageSize={reports.data.pageSize}
            params={{ status, location: location?.id }}
          />
        </>
      ) : null}
    </main>
  );
}
