import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { submitAccidentAction } from '@/experiences/employee/actions/reports';
import { StaffNav } from '@/experiences/employee/ui';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { FillForm } from '@/experiences/checklists/fill-form';
import { AccidentFields } from '@/experiences/incidents/accident-fields';
import { ConnectionNotice } from '@/experiences/incidents/connection-notice';
import { CommonFields, SummaryField } from '@/experiences/incidents/common-fields';
import { loadReportFormContext } from '@/experiences/incidents/context';
import { PartiesEditor } from '@/experiences/incidents/parties-editor';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Report an accident | Rec Reports' };
// The form is filled in with injury details: never cache it. Accidents keep nothing on the
// phone: no draft, no offline queue (src/lib/accident-offline-guard.test.ts).
export const dynamic = 'force-dynamic';

const ACCIDENT_NEEDS_CONNECTION = 'You need a connection to send an accident report.';

export default async function NewAccidentPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.accidentsEdit) notFound();
  const ctx = await loadReportFormContext(
    orgId,
    'accidents',
    firstParam((await searchParams).location),
  );
  return (
    <main>
      <h1>Report an accident</h1>
      <StaffNav access={access} />
      {ctx.kind === 'error' ? <ErrorMessage message={ctx.message} /> : null}
      {ctx.kind === 'none' ? <p>You cannot report an accident at any location.</p> : null}
      {ctx.kind === 'pick' ? (
        <>
          <p>Where did it happen?</p>
          <ul>
            {ctx.places.map((l) => (
              <li key={l.id}>
                <Link href={buildHref('/app/accidents/new', { location: l.id })}>{l.name}</Link>
              </li>
            ))}
          </ul>
        </>
      ) : null}
      {ctx.kind === 'ready' ? (
        <FillForm
          action={submitAccidentAction}
          submitLabel="Send report"
          offlineMessage={ACCIDENT_NEEDS_CONNECTION}
        >
          <ConnectionNotice message={ACCIDENT_NEEDS_CONNECTION} />
          <input type="hidden" name="location_id" value={ctx.location.id} />
          <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
          {ctx.moreThanOnePlace ? (
            <p>
              <Link href="/app/accidents/new">Pick another location</Link>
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
              How serious (optional){' '}
              <select name="severity_id" defaultValue="">
                <option value="">Not sure</option>
                {ctx.severities.map((t) => (
                  <option key={t.id} value={t.id}>
                    {t.label}
                  </option>
                ))}
              </select>
            </label>
          </p>
          <SummaryField />
          <AccidentFields />
          <PartiesEditor />
        </FillForm>
      ) : null}
    </main>
  );
}
