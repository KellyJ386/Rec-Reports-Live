import Link from 'next/link';
import { Chip } from '@/experiences/ui/chip';
import { LocationLinks } from '@/experiences/facility/ui';
import { notFound } from 'next/navigation';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { chooseStaffPlace } from '@/experiences/employee/places';
import { Paragraphs } from '@/experiences/employee/ui';
import { markReadAction, postEntryAction } from '@/experiences/employee/actions/log';
import { hasPermission } from '@/experiences/admin/access';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { FillForm } from '@/experiences/checklists/fill-form';
import { OfflineFillForm } from '@/experiences/offline/offline-fill-form';
import { OfflineSetup } from '@/experiences/offline/offline-setup';
import { QueuePanel } from '@/experiences/offline/queue-panel';
import { getSessionContext } from '@/lib/auth';
import { loadNames, nameOf } from '@/experiences/schedule/lookups';
import {
  canCorrectEntry,
  listCategories,
  listEntries,
  listMyReadEntryIds,
  localDateAt,
  unreadHandoffIds,
  getEntry,
} from '@/domains/daily-log';
import { listSpaces } from '@/domains/resources';
import { buildHref, firstParam, parsePage } from '@/lib/paging';
import { formatInZone } from '@/lib/time';
import { z } from 'zod';

export const metadata = { title: 'Log | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function LogPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, personId, access } = await requireStaffArea();
  if (!access.log) notFound();
  const { userId } = await getSessionContext();
  const sp = await searchParams;
  const choice = await chooseStaffPlace(orgId, 'daily_log', firstParam(sp.location));
  return (
    <main>
      <h1>Log</h1>
      {!choice.ok ? <ErrorMessage message={choice.message} /> : null}
      {choice.ok && choice.none ? <p>You cannot see the log at any location.</p> : null}
      {choice.ok && !choice.none ? (
        <LogBody
          userId={userId}
          orgId={orgId}
          personId={personId}
          choice={choice}
          page={parsePage(sp.page)}
          added={firstParam(sp.added) === '1'}
          correct={firstParam(sp.correct)}
        />
      ) : null}
    </main>
  );
}

async function LogBody({
  userId,
  orgId,
  personId,
  choice,
  page,
  added,
  correct,
}: {
  /** The signed-in account: an entry kept on this phone while offline is tagged with it. */
  userId: string;
  orgId: string;
  personId: string | null;
  choice: Extract<Awaited<ReturnType<typeof chooseStaffPlace>>, { none: false }>;
  page: number;
  added: boolean;
  correct: string | undefined;
}) {
  const { location, places, canEdit } = choice;
  const today = localDateAt(currentTimeMs(), location.timezone);
  const [entries, categories, spaces, isLogAdmin] = await Promise.all([
    listEntries(orgId, location.id, today, page),
    listCategories(orgId, true),
    listSpaces(orgId, location.id),
    hasPermission(orgId, location.id, 'daily_log', 'admin'),
  ]);
  if (!entries.ok) return <ErrorMessage message={entries.message} />;
  const rows = entries.data.rows;
  const [reads, names] = await Promise.all([
    personId
      ? listMyReadEntryIds(
          orgId,
          personId,
          rows.map((r) => r.id),
        )
      : null,
    loadNames(
      orgId,
      rows.map((r) => r.author_person_id),
    ),
  ]);
  const unread = unreadHandoffIds(rows, reads && reads.ok ? reads.data : new Set(), personId);
  const categoryName = new Map(categories.ok ? categories.data.map((c) => [c.id, c.label]) : []);
  const spaceName = new Map(spaces.ok ? spaces.data.map((s) => [s.id, s.name]) : []);
  // Who corrected each entry on this page (the original stays; a correction is a newer entry).
  const correctedBy = new Map<string, string[]>();
  for (const r of rows) {
    if (!r.corrects_entry_id) continue;
    correctedBy.set(r.corrects_entry_id, [
      ...(correctedBy.get(r.corrects_entry_id) ?? []),
      r.author_person_id,
    ]);
  }
  // Only the author of an entry or a log admin may correct it (the database checks this too).
  const mayCorrect = (e: { author_person_id: string }) =>
    canEdit && canCorrectEntry(e, personId, isLogAdmin);
  const correctId = z.guid().safeParse(correct);
  const target = canEdit && correctId.success ? await getEntry(orgId, correctId.data) : null;
  const correcting =
    target && target.ok && target.data?.location_id === location.id && mayCorrect(target.data)
      ? target.data
      : null;
  const active = categories.ok ? categories.data.filter((c) => !c.archived_at) : [];
  const fields = (
    <>
      <input type="hidden" name="location_id" value={location.id} />
      <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
      {correcting ? <input type="hidden" name="corrects_entry_id" value={correcting.id} /> : null}
      <p>
        <label>
          Category{' '}
          <select name="category_id" required defaultValue={correcting?.category_id ?? ''}>
            <option value="" disabled>
              Choose one
            </option>
            {active.map((c) => (
              <option key={c.id} value={c.id}>
                {c.label}
              </option>
            ))}
          </select>
        </label>
      </p>
      <p>
        <label>
          Space (optional){' '}
          <select name="space_id" defaultValue={correcting?.space_id ?? ''}>
            <option value="">Not a particular space</option>
            {(spaces.ok ? spaces.data.filter((s) => !s.archived_at) : []).map((s) => (
              <option key={s.id} value={s.id}>
                {s.name}
              </option>
            ))}
          </select>
        </label>
      </p>
      <p>
        <label>
          What happened <textarea name="body" required maxLength={2000} rows={4} />
        </label>
      </p>
      <p>
        <label>
          <input type="checkbox" name="is_handoff" value="yes" /> This is a handoff for the next
          shift
        </label>
      </p>
      <p className="text-sm text-muted">
        Do not write injury or medical details here. Use an accident report.
      </p>
    </>
  );

  return (
    <>
      <OfflineSetup owner={userId} />
      <QueuePanel
        owner={userId}
        offlineText="Offline. New log entries will send when you're back online."
      />
      <LocationLinks places={places} currentId={location.id} path="/app/log" />
      <p className="-mt-2 mb-4 text-sm text-muted">Today, {today}</p>
      {added ? <p role="status">Added to the log.</p> : null}

      {canEdit ? (
        <section id="add" className="card my-4 p-4">
          <h2 className="text-lg font-bold">{correcting ? 'Correct an entry' : 'Add to log'}</h2>
          {correcting ? (
            <p>
              This adds a new entry that corrects an earlier one. The earlier entry stays.{' '}
              <Link href={buildHref('/app/log', { location: location.id })}>Cancel</Link>
            </p>
          ) : null}
          {correcting ? (
            // A correction names an entry as it is now: online only, never kept on the phone.
            <FillForm action={postEntryAction} submitLabel="Add to log">
              {fields}
            </FillForm>
          ) : (
            // A new entry or handoff is kept on this phone when there is no connection (Phase 14).
            <OfflineFillForm
              action={postEntryAction}
              submitLabel="Add to log"
              owner={userId}
              orgId={orgId}
              kind="log_entry"
              freshAfterQueue
            >
              {fields}
            </OfflineFillForm>
          )}
        </section>
      ) : null}

      <h2>Today&apos;s log</h2>
      {rows.length === 0 ? <p>Nothing has been logged today.</p> : null}
      <ul>
        {rows.map((e) => (
          <li key={e.id}>
            <p className="flex flex-wrap items-center gap-1.5">
              <strong>{categoryName.get(e.category_id) ?? 'Entry'}</strong>
              {e.space_id && spaceName.get(e.space_id) ? (
                <span className="text-muted">· {spaceName.get(e.space_id)}</span>
              ) : null}
              {unread.has(e.id) ? <Chip tone="brand">Handoff, not read yet</Chip> : null}
              {e.is_handoff && !unread.has(e.id) ? <Chip>Handoff</Chip> : null}
              {isLogAdmin && e.is_handoff && e.events_capped ? (
                <Chip tone="warn">Alert held back</Chip>
              ) : null}
              {e.corrects_entry_id ? <Chip>Correction</Chip> : null}
            </p>
            <p className="mt-0.5 text-xs text-muted">
              {nameOf(names, e.author_person_id)}, {formatInZone(e.created_at, location.timezone)}
            </p>
            {e.corrects_entry_id ? (
              <p className="text-sm text-muted">This corrects an earlier entry.</p>
            ) : null}
            {correctedBy.has(e.id) ? (
              <p>
                Corrected by{' '}
                {[...new Set(correctedBy.get(e.id))].map((p) => nameOf(names, p)).join(', ')} in a
                newer entry.
              </p>
            ) : null}
            <Paragraphs text={e.body} />
            {unread.has(e.id) ? (
              <ActionForm action={markReadAction} submitLabel="Mark read">
                <input type="hidden" name="entry_id" value={e.id} />
              </ActionForm>
            ) : null}
            {mayCorrect(e) && !correctedBy.has(e.id) ? (
              <p>
                <Link
                  href={`${buildHref('/app/log', { location: location.id, correct: e.id })}#add`}
                >
                  Correct this
                </Link>
              </p>
            ) : null}
          </li>
        ))}
      </ul>
      <Pager
        path="/app/log"
        page={entries.data.page}
        total={entries.data.total}
        pageSize={entries.data.pageSize}
        params={{ location: location.id }}
      />
    </>
  );
}
