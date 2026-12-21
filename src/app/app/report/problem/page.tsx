import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { reportProblemAction } from '@/experiences/employee/actions/maintenance';
import { OfflineFillForm } from '@/experiences/offline/offline-fill-form';
import { OfflineSetup } from '@/experiences/offline/offline-setup';
import { QueuePanel } from '@/experiences/offline/queue-panel';
import { getSessionContext } from '@/lib/auth';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { LocationLinks, SpaceSelect } from '@/experiences/facility/ui';
import { loadLookups, pickableAssets } from '@/experiences/maintenance/lookups';
import { choosePlace } from '@/experiences/maintenance/places';
import { AssetSelect, UrgencySelect } from '@/experiences/maintenance/ui';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Report a problem | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/report/problem';

export default async function ReportProblemPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.maintenanceEdit) notFound();
  const { userId } = await getSessionContext();
  const choice = await choosePlace(
    orgId,
    'maintenance',
    'edit',
    firstParam((await searchParams).location),
  );
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You cannot report a problem at any location.</p>;
  const { location, places } = choice;
  const lookups = await loadLookups(orgId, location.id);
  const spaces = lookups.spaces.filter((s) => s.archived_at === null);
  return (
    <main>
      <h1>Report a problem</h1>
      <p>
        <Link href="/app/report">Back to Report</Link>
      </p>
      <OfflineSetup owner={userId} />
      <QueuePanel
        owner={userId}
        offlineText="Offline. Your report will send when you're back online."
      />
      <LocationLinks places={places} currentId={location.id} path={PATH} />
      {/* Kept on this phone when there is no connection (Phase 14). */}
      <OfflineFillForm
        key={location.id}
        action={reportProblemAction}
        submitLabel="Send report"
        owner={userId}
        orgId={orgId}
        kind="problem_report"
        freshAfterQueue
      >
        <input type="hidden" name="location_id" value={location.id} />
        <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
        <p>
          <label>
            What is wrong?
            <br />
            <textarea name="summary" required rows={4} maxLength={2000} />
          </label>
        </p>
        <p>
          <label>
            How urgent? <UrgencySelect />
          </label>
        </p>
        <p>
          <label>
            Where (optional) <SpaceSelect spaces={spaces} required={false} />
          </label>
        </p>
        <p>
          <label>
            Which equipment (optional) <AssetSelect assets={pickableAssets(lookups.assets)} />
          </label>
        </p>
      </OfflineFillForm>
    </main>
  );
}
