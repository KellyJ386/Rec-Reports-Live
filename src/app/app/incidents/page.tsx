import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { getLocationMap, requireStaffArea } from '@/experiences/employee/access';
import { StaffNav } from '@/experiences/employee/ui';
import { listLookups, listReports, kindLabel, statusLabel } from '@/domains/incidents';
import { formatInZone } from '@/lib/time';
import { parsePage } from '@/lib/paging';

export const metadata = { title: 'My reports | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function MyReportsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, personId, access } = await requireStaffArea();
  if (!access.report || !personId) notFound();
  const page = parsePage((await searchParams).page);
  const [reports, places, lookups] = await Promise.all([
    listReports(orgId, { reporterId: personId }, page),
    getLocationMap(orgId),
    listLookups(orgId, true),
  ]);
  const typeName = new Map(lookups.ok ? lookups.data.map((l) => [l.id, l.label]) : []);
  return (
    <main>
      <h1>My reports</h1>
      <StaffNav access={access} />
      <p>
        <Link href="/app/report">Make a new report</Link>
      </p>
      {!reports.ok ? <ErrorMessage message={reports.message} /> : null}
      {reports.ok && reports.data.rows.length === 0 ? <p>You have not sent any reports.</p> : null}
      <ul>
        {(reports.ok ? reports.data.rows : []).map((r) => {
          const place = places.get(r.location_id);
          return (
            <li key={r.id}>
              <p>
                <Link href={`/app/incidents/${r.id}`}>
                  {kindLabel(r.kind)}
                  {r.incident_type_id && typeName.get(r.incident_type_id)
                    ? `: ${typeName.get(r.incident_type_id)}`
                    : ''}
                </Link>
                <br />
                {place?.name ?? 'A location'},{' '}
                {formatInZone(r.occurred_at, place?.timezone ?? 'UTC')}
                <br />
                Status: {statusLabel(r.status)}
              </p>
            </li>
          );
        })}
      </ul>
      {reports.ok ? (
        <Pager
          path="/app/incidents"
          page={reports.data.page}
          total={reports.data.total}
          pageSize={reports.data.pageSize}
        />
      ) : null}
    </main>
  );
}
