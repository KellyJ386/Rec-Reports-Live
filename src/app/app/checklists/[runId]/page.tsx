import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { guidParam } from '@/experiences/admin/page-params';
import { requireStaffArea } from '@/experiences/employee/access';
import { submitRunAction } from '@/experiences/employee/actions/checklists';
import { StaffNav } from '@/experiences/employee/ui';
import { AnswerList, FieldInputs } from '@/experiences/checklists/fields';
import { OfflineFillForm } from '@/experiences/offline/offline-fill-form';
import { OfflineSetup } from '@/experiences/offline/offline-setup';
import { getSessionContext } from '@/lib/auth';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { loadRunLookups, placeName, zoneName } from '@/experiences/checklists/lookups';
import { firstParam } from '@/lib/paging';
import {
  canFillIn,
  formatRunTime,
  failedItemLabels,
  getRun,
  LATE_MINUTES,
  runTiming,
} from '@/domains/checklists';

export const metadata = { title: 'Checklist | Rec Reports' };

export default async function RunPage({
  params,
  searchParams,
}: {
  params: Promise<{ runId: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const runId = guidParam((await params).runId);
  const { orgId, access } = await requireStaffArea();
  if (!access.checklists) notFound();
  const { userId } = await getSessionContext();
  const saved = firstParam((await searchParams).saved) === '1';
  const res = await getRun(orgId, runId);
  if (!res.ok) return <ErrorMessage message={res.message} />;
  const run = res.data;
  if (!run) notFound();
  const lookups = await loadRunLookups(orgId, [run]);
  const version = lookups.versions.get(run.template_version_id);
  const zone = zoneName(lookups, run.location_id);
  const space = run.space_id ? lookups.spaces.get(run.space_id) : null;
  const timing = runTiming(run, new Date());
  const fields = version?.fields ?? [];
  const failed = failedItemLabels(fields, run.failed_keys);

  return (
    <main>
      <h1>{version?.template_name ?? 'Checklist'}</h1>
      <StaffNav access={access} />
      {/* Kept for offline use only when the run and its form loaded (no error render). */}
      <OfflineSetup owner={userId} keep={version !== undefined} />
      <p>
        <Link href="/app/checklists">All checklists</Link>
      </p>
      <p>
        {placeName(lookups, run.location_id)}
        {space ? `, ${space}` : ''}
        {run.due_at ? `. Due ${formatRunTime(run.due_at, zone)}` : '. Done on the spot'}
      </p>

      {timing === 'done' ? (
        <>
          {saved ? (
            <p role="status">Saved.</p>
          ) : (
            <p>
              {run.completed_late ? 'Late. Done' : 'Done'} {formatRunTime(run.completed_at, zone)}.
            </p>
          )}
          {failed.length > 0 ? (
            <>
              <h2>Failed items</h2>
              <ul>
                {failed.map((label, i) => (
                  <li key={`${label}-${i}`}>{label}</li>
                ))}
              </ul>
            </>
          ) : (
            <p>No failed items.</p>
          )}
          <h2>Answers</h2>
          <AnswerList fields={fields} answers={run.answers ?? {}} failed={run.failed_keys} />
        </>
      ) : null}

      {timing === 'missed' ? <p>This checklist was missed. It cannot be filled in now.</p> : null}
      {timing === 'past_due' ? (
        <p>This checklist ran out of time. It cannot be filled in now.</p>
      ) : null}
      {timing === 'upcoming' ? (
        <p>This checklist opens {formatRunTime(run.opens_at, zone)}.</p>
      ) : null}

      {timing === 'late' ? (
        <p>
          Late. It was due {formatRunTime(run.due_at, zone)}. You can still send it for up to{' '}
          {LATE_MINUTES} minutes after that.
        </p>
      ) : null}

      {canFillIn(timing) && !access.checklistsEdit ? (
        <p>You can look at this but not fill it in.</p>
      ) : null}
      {canFillIn(timing) && access.checklistsEdit ? (
        version ? (
          <OfflineFillForm
            action={submitRunAction}
            submitLabel="Submit"
            owner={userId}
            orgId={orgId}
            kind="checklist"
            run={{ id: run.id, name: version.template_name, fields: [...fields] }}
          >
            <input type="hidden" name="run_id" value={run.id} />
            <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
            <FieldInputs fields={fields} />
          </OfflineFillForm>
        ) : (
          <p>This checklist could not be loaded. Try again.</p>
        )
      ) : null}
    </main>
  );
}
