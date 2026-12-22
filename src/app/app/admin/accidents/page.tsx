import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { z } from 'zod';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { Filters, ReportList } from '@/experiences/incidents/admin-views';
import {
  ALERT_HELD_BACK,
  REPORT_STATUSES,
  listAccidentSummaries,
  listLookups,
  listReports,
  statusLabel,
} from '@/domains/incidents';
import { firstParam, parsePage } from '@/lib/paging';
import { formatInZone } from '@/lib/time';

export const metadata = { title: 'Accidents | Rec Reports' };
// Lists of accidents are never cached.
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/accidents';

export default async function AdminAccidentsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canAccidents');
  const query = await searchParams;
  const page = parsePage(query.page);
  const [admins, viewers] = await Promise.all([
    getLocationsWithPermission(orgId, 'accidents', 'admin'),
    getLocationsWithPermission(orgId, 'accidents', 'view'),
  ]);
  if (!admins.ok) return <ErrorMessage message={admins.message} />;
  if (!viewers.ok) return <ErrorMessage message={viewers.message} />;
  const adminIds = new Set(admins.data.map((l) => l.id));
  const summaryPlaces = viewers.data.filter((l) => !adminIds.has(l.id));
  const status = REPORT_STATUSES.find((s) => s === firstParam(query.status));
  const asked = z.guid().safeParse(firstParam(query.location));
  const location = asked.success ? admins.data.find((l) => l.id === asked.data) : undefined;
  const locationIds = location ? [location.id] : admins.data.map((l) => l.id);
  const [reports, lookups, summaries] = await Promise.all([
    admins.data.length > 0
      ? listReports(orgId, { kind: 'accident', status, locationIds }, page)
      : null,
    listLookups(orgId, true),
    Promise.all(
      summaryPlaces.map(async (l) => ({
        place: l,
        result: await listAccidentSummaries(l.id, 100),
      })),
    ),
  ]);
  return (
    <main>
      <ModuleConsole name="accidents" />
      {admins.data.length > 0 ? (
        <>
          <p>Accident reports at the locations you manage.</p>
          <Filters path={PATH} status={status} locationId={location?.id} places={admins.data} />
          {reports && !reports.ok ? <ErrorMessage message={reports.message} /> : null}
          {reports && reports.ok && reports.data.rows.length === 0 ? (
            <p>No reports match.</p>
          ) : null}
          {reports && reports.ok ? (
            <>
              <ReportList
                basePath={PATH}
                rows={reports.data.rows}
                places={new Map(admins.data.map((l) => [l.id, l]))}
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
        </>
      ) : null}
      {summaryPlaces.length > 0 ? (
        <>
          <h2>Accidents you can see without details</h2>
          <p>You can see that an accident happened: when, where and its status.</p>
          {summaries.map(({ place, result }) => (
            <section key={place.id}>
              <h3>{place.name}</h3>
              {!result.ok ? <ErrorMessage message={result.message} /> : null}
              {result.ok && result.data.length === 0 ? <p>None.</p> : null}
              <ul>
                {(result.ok ? result.data : []).map((s) => (
                  <li key={s.incident_id}>
                    {formatInZone(s.occurred_at, place.timezone)}. Status: {statusLabel(s.status)}
                    {s.events_capped ? `. ${ALERT_HELD_BACK}` : ''}
                  </li>
                ))}
              </ul>
            </section>
          ))}
        </>
      ) : null}
      <p>
        <Link href="/app/admin">Back to admin</Link>
      </p>
    </main>
  );
}
