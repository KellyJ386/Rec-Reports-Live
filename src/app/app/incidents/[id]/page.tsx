import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ActionForm } from '@/experiences/admin/action-form';
import { guidParam } from '@/experiences/admin/page-params';
import { ErrorMessage } from '@/experiences/admin/ui';
import { getLocationMap, requireStaffArea } from '@/experiences/employee/access';
import { addMyNoteAction } from '@/experiences/employee/actions/reports';
import { Paragraphs, StaffNav } from '@/experiences/employee/ui';
import {
  getReport,
  historyLine,
  kindLabel,
  listHistory,
  listLookups,
  listParties,
  statusLabel,
} from '@/domains/incidents';
import { getPersonNames } from '@/domains/identity';
import { ReportPhotos } from '@/experiences/incidents/report-photos';
import { formatInZone } from '@/lib/time';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'My report | Rec Reports' };
export const dynamic = 'force-dynamic';

/**
 * One of your own reports: when, where, the status and what has happened to it. For an accident
 * this never shows the injury details (the database will not give them to the person who wrote
 * the report, and this page never asks), and its photos only as a count (only accident admins
 * see accident photos).
 */
export default async function MyReportPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const id = guidParam((await params).id);
  const sent = firstParam((await searchParams).sent) === '1';
  const { orgId, personId, access } = await requireStaffArea();
  if (!access.report || !personId) notFound();
  const report = await getReport(orgId, id);
  if (!report.ok) return <ErrorMessage message={report.message} />;
  if (!report.data || report.data.reported_by_person_id !== personId) notFound();
  const r = report.data;
  const [places, parties, history, lookups] = await Promise.all([
    getLocationMap(orgId),
    listParties(orgId, id),
    listHistory(orgId, id),
    listLookups(orgId, true),
  ]);
  const names = await getPersonNames(
    orgId,
    history.ok ? history.data.map((h) => h.actor_person_id).filter((p): p is string => !!p) : [],
  );
  const place = places.get(r.location_id);
  const zone = place?.timezone ?? 'UTC';
  const label = (lid: string | null) =>
    lid ? (lookups.ok ? lookups.data.find((l) => l.id === lid)?.label : undefined) : undefined;
  return (
    <main>
      <h1>{kindLabel(r.kind)} report</h1>
      <StaffNav access={access} />
      {sent ? <p role="status">Report sent. Status: {statusLabel(r.status)}.</p> : null}
      <p>
        <Link href="/app/incidents">My reports</Link>
      </p>
      <p>
        {place?.name ?? 'A location'}. {formatInZone(r.occurred_at, zone)}
        <br />
        Status: {statusLabel(r.status)}
        {label(r.incident_type_id) ? (
          <>
            <br />
            Type: {label(r.incident_type_id)}
          </>
        ) : null}
        {label(r.severity_id) ? (
          <>
            <br />
            How serious: {label(r.severity_id)}
          </>
        ) : null}
        {label(r.activity_id) ? (
          <>
            <br />
            Activity: {label(r.activity_id)}
          </>
        ) : null}
      </p>
      <h2>What happened</h2>
      <Paragraphs text={r.summary} />
      {parties.ok && parties.data.length > 0 ? (
        <>
          <h2>People</h2>
          <ul>
            {parties.data.map((p) => (
              <li key={p.id}>
                {p.name} ({p.role === 'witness' ? 'saw it' : 'involved'})
              </li>
            ))}
          </ul>
        </>
      ) : null}
      <ReportPhotos orgId={orgId} incidentId={r.id} kind={r.kind} status={r.status} admin={false} />
      <h2>History</h2>
      {!history.ok ? <ErrorMessage message={history.message} /> : null}
      <ul>
        <li>Sent {formatInZone(r.created_at, zone)}</li>
        {(history.ok ? history.data : []).map((h) => (
          <li key={h.id}>
            {historyLine(h)}, {formatInZone(h.created_at, zone)}
            {h.actor_person_id && names.ok && names.data[h.actor_person_id]
              ? ` by ${names.data[h.actor_person_id]}`
              : ''}
            {h.kind === 'note' && h.body ? <Paragraphs text={h.body} /> : null}
          </li>
        ))}
      </ul>
      {r.kind === 'incident' && r.status !== 'archived' ? (
        <ActionForm action={addMyNoteAction} submitLabel="Add a note">
          <input type="hidden" name="incident_id" value={r.id} />
          <p>
            <label>
              Add something you forgot <textarea name="body" required maxLength={2000} rows={3} />
            </label>
          </p>
        </ActionForm>
      ) : null}
    </main>
  );
}
