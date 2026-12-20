import Link from 'next/link';
import { Chip } from '@/experiences/ui/chip';
import { notFound } from 'next/navigation';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { getLocationMap, requireStaffArea } from '@/experiences/employee/access';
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
      <p>
        <Link href="/app/report" className="btn btn-primary">
          Make a new report
        </Link>
      </p>
      {!reports.ok ? <ErrorMessage message={reports.message} /> : null}
      {reports.ok && reports.data.rows.length === 0 ? <p>You have not sent any reports.</p> : null}
      <ul>
        {(reports.ok ? reports.data.rows : []).map((r) => {
          const place = places.get(r.location_id);
          return (
            <li key={r.id}>
              <p className="flex flex-wrap items-center gap-2 font-bold">
                <Link
                  href={`/app/incidents/${r.id}`}
                  className="text-ink no-underline hover:underline"
                >
                  {kindLabel(r.kind)}
                  {r.incident_type_id && typeName.get(r.incident_type_id)
                    ? `: ${typeName.get(r.incident_type_id)}`
                    : ''}
                </Link>
                <Chip>{statusLabel(r.status)}</Chip>
              </p>
              <p className="mt-0.5 text-sm text-muted">
                {place?.name ?? 'A location'},{' '}
                {formatInZone(r.occurred_at, place?.timezone ?? 'UTC')}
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
