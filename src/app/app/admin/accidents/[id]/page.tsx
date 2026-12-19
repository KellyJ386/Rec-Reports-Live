import Link from 'next/link';
import { notFound } from 'next/navigation';
import { connection } from 'next/server';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { guidParam } from '@/experiences/admin/page-params';
import { ErrorMessage } from '@/experiences/admin/ui';
import { ReportDetailView } from '@/experiences/incidents/admin-views';
import { RestrictedSection } from '@/experiences/incidents/restricted-section';
import { ReportPhotos } from '@/experiences/incidents/report-photos';
import {
  getReport,
  getSensitiveDetails,
  listHistory,
  listLookups,
  listParties,
} from '@/domains/incidents';
import { getPersonNames } from '@/domains/identity';
import { requireModulePermission } from '@/lib/auth';

// Restricted data (injury details): rendered for each request, never cached. The id is the only
// thing in the URL.
export const dynamic = 'force-dynamic';
export const metadata = { title: 'Accident | Rec Reports' };

export default async function AdminAccidentPage({ params }: { params: Promise<{ id: string }> }) {
  await connection();
  const id = guidParam((await params).id);
  const { orgId } = await requireAdminArea('canAccidents');
  const report = await getReport(orgId, id);
  if (!report.ok) return <ErrorMessage message={report.message} />;
  if (!report.data || report.data.kind !== 'accident') notFound();
  await requireModulePermission(orgId, report.data.location_id, 'accidents', 'admin');
  const [places, parties, history, lookups, details] = await Promise.all([
    getLocationsWithPermission(orgId, 'accidents', 'admin'),
    listParties(orgId, id),
    listHistory(orgId, id),
    listLookups(orgId, true),
    getSensitiveDetails(id),
  ]);
  const people = [
    report.data.reported_by_person_id,
    details.ok ? details.data?.employee_person_id : null,
    ...(history.ok ? history.data.map((h) => h.actor_person_id) : []),
  ].filter((p): p is string => !!p);
  const names = await getPersonNames(orgId, people);
  const place = places.ok ? places.data.find((l) => l.id === report.data?.location_id) : undefined;
  return (
    <main>
      <h1>Accident</h1>
      <p>
        <Link href="/app/admin/accidents">All accidents</Link> |{' '}
        <a href={`/app/admin/accidents/${id}/pdf`}>Download PDF</a> (includes the injury details and
        photos; the download is recorded)
      </p>
      {!history.ok ? <ErrorMessage message={history.message} /> : null}
      {!details.ok ? <ErrorMessage message={details.message} /> : null}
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
        {details.ok && details.data ? (
          <RestrictedSection
            details={details.data}
            zone={place?.timezone ?? 'UTC'}
            employeeName={
              names.ok && details.data.employee_person_id
                ? names.data[details.data.employee_person_id]
                : undefined
            }
          />
        ) : null}
        <ReportPhotos
          orgId={orgId}
          incidentId={id}
          kind="accident"
          status={report.data.status}
          admin
        />
      </ReportDetailView>
    </main>
  );
}
