import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { submitIncidentAction } from '@/experiences/employee/actions/reports';
import { StaffNav } from '@/experiences/employee/ui';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { OfflineFillForm } from '@/experiences/offline/offline-fill-form';
import { OfflineSetup } from '@/experiences/offline/offline-setup';
import { IncidentDrafts } from '@/experiences/offline/incident-drafts';
import { QueuePanel } from '@/experiences/offline/queue-panel';
import { getSessionContext } from '@/lib/auth';
import { CommonFields, SummaryField } from '@/experiences/incidents/common-fields';
import { loadReportFormContext } from '@/experiences/incidents/context';
import { PartiesEditor } from '@/experiences/incidents/parties-editor';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Report an incident | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function NewIncidentPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.incidentsEdit) notFound();
  const { userId } = await getSessionContext();
  const ctx = await loadReportFormContext(
    orgId,
    'incidents',
    firstParam((await searchParams).location),
  );
  return (
    <main>
      <h1>Report an incident</h1>
      <StaffNav access={access} />
      <OfflineSetup owner={userId} />
      <QueuePanel owner={userId} />
      <IncidentDrafts owner={userId} orgId={orgId} />
      {ctx.kind === 'error' ? <ErrorMessage message={ctx.message} /> : null}
      {ctx.kind === 'none' ? <p>You cannot report an incident at any location.</p> : null}
      {ctx.kind === 'pick' ? (
        <>
          <p>Where did it happen?</p>
          <ul>
            {ctx.places.map((l) => (
              <li key={l.id}>
                <Link href={buildHref('/app/incidents/new', { location: l.id })}>{l.name}</Link>
              </li>
            ))}
          </ul>
        </>
      ) : null}
      {ctx.kind === 'ready' ? (
        <OfflineFillForm
          action={submitIncidentAction}
          submitLabel="Send report"
          owner={userId}
          orgId={orgId}
          kind="incident"
          draftLocationId={ctx.location.id}
        >
          <input type="hidden" name="location_id" value={ctx.location.id} />
          <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
          {ctx.moreThanOnePlace ? (
            <p>
              <Link href="/app/incidents/new">Pick another location</Link>
            </p>
          ) : null}
          <CommonFields
            locationName={ctx.location.name}
            timezone={ctx.location.timezone}
            nowLocal={ctx.nowLocal}
            spaces={ctx.spaces}
            activities={ctx.activities}
          />
          <p>
            <label>
              Type{' '}
              <select name="incident_type_id" required defaultValue="">
                <option value="" disabled>
                  Choose one
                </option>
                {ctx.types.map((t) => (
                  <option key={t.id} value={t.id}>
                    {t.label}
                  </option>
                ))}
              </select>
            </label>
          </p>
          <p>
            <label>
              How serious{' '}
              <select name="severity_id" required defaultValue="">
                <option value="" disabled>
                  Choose one
                </option>
                {ctx.severities.map((t) => (
                  <option key={t.id} value={t.id}>
                    {t.label}
                  </option>
                ))}
              </select>
            </label>
          </p>
          <SummaryField />
          <PartiesEditor />
        </OfflineFillForm>
      ) : null}
    </main>
  );
}
