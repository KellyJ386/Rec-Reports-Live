import Link from 'next/link';
import { notFound } from 'next/navigation';
import { requireAdminArea, getLocationsWithPermission } from '@/experiences/admin/access';
import { guidParam } from '@/experiences/admin/page-params';
import { ErrorMessage } from '@/experiences/admin/ui';
import { ReportDetailView } from '@/experiences/incidents/admin-views';
import { ReportPhotos } from '@/experiences/incidents/report-photos';
import { getReport, listHistory, listLookups, listParties } from '@/domains/incidents';
import { getPersonNames } from '@/domains/identity';
import { requireModulePermission } from '@/lib/auth';

export const metadata = { title: 'Incident | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function AdminIncidentPage({ params }: { params: Promise<{ id: string }> }) {
  const id = guidParam((await params).id);
  const { orgId } = await requireAdminArea('canIncidents');
  const report = await getReport(orgId, id);
  if (!report.ok) return <ErrorMessage message={report.message} />;
  if (!report.data || report.data.kind !== 'incident') notFound();
  await requireModulePermission(orgId, report.data.location_id, 'incidents', 'admin');
  const [places, parties, history, lookups] = await Promise.all([
    getLocationsWithPermission(orgId, 'incidents', 'admin'),
    listParties(orgId, id),
    listHistory(orgId, id),
    listLookups(orgId, true),
  ]);
  const people = [
    report.data.reported_by_person_id,
    ...(history.ok ? history.data.map((h) => h.actor_person_id) : []),
  ].filter((p): p is string => !!p);
  const names = await getPersonNames(orgId, people);
  const place = places.ok ? places.data.find((l) => l.id === report.data?.location_id) : undefined;
  return (
    <main>
      <h1>Incident</h1>
      <p>
        <Link href="/app/admin/incidents">All incidents</Link> |{' '}
        <a href={`/app/admin/incidents/${id}/pdf`}>Download PDF</a>
      </p>
      {!history.ok ? <ErrorMessage message={history.message} /> : null}
      <ReportDetailView
        report={report.data}
        place={place}
        parties={parties.ok ? parties.data : []}
        history={history.ok ? history.data : []}
        lookups={lookups.ok ? lookups.data : []}
        names={names.ok ? names.data : {}}
        reporterName={names.ok ? names.data[report.data.reported_by_person_id] : undefined}
        canAct
      >
        <ReportPhotos
          orgId={orgId}
          incidentId={id}
          kind="incident"
          status={report.data.status}
          admin
        />
      </ReportDetailView>
    </main>
  );
}
