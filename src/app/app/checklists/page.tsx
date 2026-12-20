import Link from 'next/link';
import { Chip, type ChipTone } from '@/experiences/ui/chip';
import { notFound } from 'next/navigation';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { OfflineSetup } from '@/experiences/offline/offline-setup';
import { QueuePanel } from '@/experiences/offline/queue-panel';
import { getSessionContext } from '@/lib/auth';
import {
  loadRunLookups,
  placeName,
  zoneName,
  type RunLookups,
} from '@/experiences/checklists/lookups';
import { parsePage } from '@/lib/paging';
import {
  canFillIn,
  formatRunTime,
  listFinishedRuns,
  listOpenRuns,
  runTiming,
  type RunRow,
} from '@/domains/checklists';

export const metadata = { title: 'Checklists | Rec Reports' };

const TIMING_LABEL: Record<string, string> = {
  open: 'Open',
  late: 'Late',
  past_due: 'Past due',
  upcoming: 'Later',
  done: 'Done',
  missed: 'Missed',
};
const TIMING_TONE: Record<string, ChipTone> = {
  open: 'brand',
  late: 'warn',
  past_due: 'danger',
  upcoming: 'neutral',
  done: 'ok',
  missed: 'danger',
};

function RunLine({
  run,
  lookups,
  canStart,
}: {
  run: RunRow;
  lookups: RunLookups;
  canStart: boolean;
}) {
  const version = lookups.versions.get(run.template_version_id);
  const zone = zoneName(lookups, run.location_id);
  const space = run.space_id ? lookups.spaces.get(run.space_id) : null;
  const timing = runTiming(run, new Date());
  return (
    <li className="card flex items-center gap-3 p-4">
      <div className="min-w-0 flex-1">
        <p className="flex flex-wrap items-center gap-2">
          <strong>{version?.template_name ?? 'Checklist'}</strong>
          <Chip tone={TIMING_TONE[timing] ?? 'neutral'}>{TIMING_LABEL[timing] ?? 'Open'}</Chip>
          {run.failed_keys.length > 0 ? (
            <Chip tone="danger">
              {run.failed_keys.length} {run.failed_keys.length === 1 ? 'item' : 'items'} failed
            </Chip>
          ) : null}
        </p>
        <p className="mt-1 text-sm text-muted">
          {placeName(lookups, run.location_id)}
          {space ? `, ${space}` : ''}
        </p>
        <p className="text-sm text-muted">
          {timing === 'done'
            ? `${run.completed_late ? 'Late. Done' : 'Done'} ${formatRunTime(run.completed_at, zone)}`
            : timing === 'late'
              ? `Late. It was due ${formatRunTime(run.due_at, zone)}`
              : timing === 'missed'
                ? `Missed. It was due ${formatRunTime(run.due_at, zone)}`
                : timing === 'upcoming'
                  ? `Opens ${formatRunTime(run.opens_at, zone)}, due ${formatRunTime(run.due_at, zone)}`
                  : timing === 'past_due'
                    ? `Past due. It was due ${formatRunTime(run.due_at, zone)}`
                    : `Due ${formatRunTime(run.due_at, zone)}`}
        </p>
      </div>
      {canFillIn(timing) && canStart ? (
        <Link href={`/app/checklists/${run.id}`} className="btn btn-primary shrink-0">
          Start
        </Link>
      ) : timing === 'done' || timing === 'missed' ? (
        <Link href={`/app/checklists/${run.id}`} className="btn btn-secondary shrink-0">
          Look
        </Link>
      ) : null}
    </li>
  );
}

export default async function ChecklistsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.checklists) notFound();
  const { userId } = await getSessionContext();
  const page = parsePage((await searchParams).page);
  const [open, finished] = await Promise.all([
    listOpenRuns(orgId),
    listFinishedRuns(orgId, 24, page),
  ]);
  const all = [...(open.ok ? open.data : []), ...(finished.ok ? finished.data.rows : [])];
  const lookups = await loadRunLookups(orgId, all);

  const now = new Date();
  const openRuns = open.ok ? open.data : [];
  const timed = (kind: string) => openRuns.filter((r) => runTiming(r, now) === kind);
  const openNow = openRuns.filter((r) => canFillIn(runTiming(r, now)));
  const pastDue = timed('past_due');
  const upcoming = timed('upcoming');

  return (
    <main>
      <h1>Checklists</h1>
      <OfflineSetup owner={userId} keep={open.ok && finished.ok} />
      <QueuePanel owner={userId} />
      {access.checklistsEdit ? (
        <p>
          <Link href="/app/checklists/now" className="btn btn-primary">
            Do a checklist now
          </Link>
        </p>
      ) : null}
      {!open.ok ? <ErrorMessage message={open.message} /> : null}

      <h2>Open now</h2>
      {open.ok && openNow.length === 0 ? <p>Nothing is open right now.</p> : null}
      <ul>
        {openNow.map((r) => (
          <RunLine key={r.id} run={r} lookups={lookups} canStart={access.checklistsEdit} />
        ))}
      </ul>

      {pastDue.length > 0 ? (
        <>
          <h2>Past due</h2>
          <p>These ran out of time, late window included. They will show as missed shortly.</p>
          <ul>
            {pastDue.map((r) => (
              <RunLine key={r.id} run={r} lookups={lookups} canStart={false} />
            ))}
          </ul>
        </>
      ) : null}

      <h2>Coming up</h2>
      {open.ok && upcoming.length === 0 ? <p>Nothing else is coming up today.</p> : null}
      <ul>
        {upcoming.map((r) => (
          <RunLine key={r.id} run={r} lookups={lookups} canStart={false} />
        ))}
      </ul>

      <h2>Done or missed in the last day</h2>
      {!finished.ok ? <ErrorMessage message={finished.message} /> : null}
      {finished.ok && finished.data.rows.length === 0 ? <p>Nothing yet.</p> : null}
      <ul>
        {(finished.ok ? finished.data.rows : []).map((r) => (
          <RunLine key={r.id} run={r} lookups={lookups} canStart={false} />
        ))}
      </ul>
      {finished.ok ? (
        <Pager
          path="/app/checklists"
          page={finished.data.page}
          total={finished.data.total}
          pageSize={finished.data.pageSize}
        />
      ) : null}
    </main>
  );
}
