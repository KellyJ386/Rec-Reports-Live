import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { z } from 'zod';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import {
  confirmRemovalAction,
  saveSourceAction,
  setDaysmartKeysAction,
  setFeedLinkAction,
  setSourceStatusAction,
} from '@/experiences/admin/actions/imports';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { SyncNowForm, TestConnectionForm } from '@/experiences/admin/imports-forms';
import { ErrorMessage } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { KindSelect, LocationLinks, SpaceSelect } from '@/experiences/facility/ui';
import { listSpaces } from '@/domains/resources';
import { kindLabel } from '@/domains/scheduling';
import {
  RUNS_SHOWN,
  listRuns,
  listSources,
  sourceState,
  timeAgo,
  type RunRow,
  type SourceRow,
} from '@/domains/schedule-imports';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Schedule imports | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/facility/imports';

const PROVIDER_LABEL: Record<string, string> = {
  ical_feed: 'Calendar feed',
  file: 'File upload',
  daysmart: 'DaySmart',
};
const STATE_LABEL = {
  archived: 'Archived',
  paused: 'Paused',
  failing: 'Needs attention',
  stale: 'Out of date',
  ok: 'Working',
  new: 'Not run yet',
} as const;

export default async function ImportSourcesPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canFacility');
  const places = await getLocationsWithPermission(orgId, 'facility_schedule', 'admin');
  if (!places.ok) return <ErrorMessage message={places.message} />;
  const asked = z.guid().safeParse(firstParam((await searchParams).location));
  const location =
    (asked.success ? places.data.find((l) => l.id === asked.data) : undefined) ?? places.data[0];
  if (!location) return <p>You do not manage the facility schedule at any location.</p>;

  const [sources, spaces] = await Promise.all([
    listSources(orgId, location.id),
    listSpaces(orgId, location.id),
  ]);
  if (!sources.ok) return <ErrorMessage message={sources.message} />;
  const spaceList = spaces.ok ? spaces.data : [];
  const spaceName = new Map(spaceList.map((s) => [s.id, s.name]));
  const runs = await Promise.all(sources.data.map((s) => listRuns(orgId, s.id, RUNS_SHOWN)));
  const now = currentTimeMs();

  return (
    <main>
      <ModuleConsole name="facility" />
      <LocationLinks places={places.data} currentId={location.id} path={PATH} />
      <p>
        <Link href={buildHref('/app/admin/facility', { location: location.id })}>
          Back to facility bookings
        </Link>
      </p>
      <p>
        Read the schedule of another system into {location.name}. Imported bookings are read only
        here: change them in the other system. Spaces that get their schedule from a source cannot
        be booked here. At most 10 sources per location.
      </p>

      {sources.data.length === 0 ? <p>No sources yet.</p> : null}
      <ul>
        {sources.data.map((s, i) => {
          const r = runs[i];
          return (
            <li key={s.id}>
              <SourceBlock
                source={s}
                runs={r && r.ok ? r.data : []}
                runsError={r && !r.ok ? r.message : null}
                locationId={location.id}
                timeZone={location.timezone}
                spaces={spaceList}
                spaceName={spaceName}
                now={now}
              />
            </li>
          );
        })}
      </ul>

      <section>
        <h2>Add a source</h2>
        <ActionForm action={saveSourceAction} submitLabel="Add source">
          <input type="hidden" name="location_id" value={location.id} />
          <input type="hidden" name="source_id" value="" />
          <p>
            <label>
              Name <input name="name" required maxLength={100} />
            </label>
          </p>
          <p>
            <label>
              Where it comes from{' '}
              <select name="provider" defaultValue="ical_feed">
                <option value="ical_feed">Calendar feed (a link)</option>
                <option value="file">File upload (.ics or .csv)</option>
                <option value="daysmart">DaySmart</option>
              </select>
            </label>
          </p>
          <SourceFields spaces={spaceList} showCompany />
        </ActionForm>
      </section>

      <section>
        <h2>Test a feed link</h2>
        <p>Reads the link and shows what it holds. Nothing is saved.</p>
        <TestConnectionForm locationId={location.id} timeZone={location.timezone} />
      </section>
    </main>
  );
}

function SourceFields({
  spaces,
  source,
  showCompany,
}: {
  spaces: Parameters<typeof SpaceSelect>[0]['spaces'];
  source?: SourceRow;
  showCompany?: boolean;
}) {
  const num = (name: string, label: string, value: number) => (
    <p>
      <label>
        {label}{' '}
        <input
          name={name}
          type="text"
          inputMode="numeric"
          pattern="[0-9]*"
          required
          maxLength={3}
          size={4}
          defaultValue={String(value)}
        />
      </label>
    </p>
  );
  return (
    <>
      <p>
        <label>
          Space for events with no place rule{' '}
          <SpaceSelect
            spaces={spaces}
            name="default_space_id"
            value={source?.default_space_id ?? undefined}
            required={false}
          />
        </label>
      </p>
      <p>
        <label>
          Kind of booking <KindSelect name="default_kind" value={source?.default_kind ?? 'other'} />
        </label>
      </p>
      {num('window_past_days', 'Days back to read (0 to 31)', source?.window_past_days ?? 7)}
      {num(
        'window_future_days',
        'Days ahead to read (1 to 400)',
        source?.window_future_days ?? 180,
      )}
      {showCompany ? (
        <p>
          <label>
            DaySmart company code (DaySmart only){' '}
            <input
              name="daysmart_company"
              maxLength={100}
              defaultValue={source?.daysmart_company ?? ''}
            />
          </label>
        </p>
      ) : null}
    </>
  );
}

function runLine(r: RunRow, zone: string): string {
  const when = new Intl.DateTimeFormat('en-US', {
    timeZone: zone,
    month: 'short',
    day: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
  }).format(new Date(r.started_at));
  const status =
    r.status === 'ok'
      ? 'Done'
      : r.status === 'refused'
        ? 'Stopped'
        : r.status === 'running'
          ? 'Running'
          : 'Failed';
  const how = r.trigger === 'cron' ? 'automatic' : r.trigger === 'file' ? 'file' : 'by hand';
  const counts = `${r.events_seen} read, ${r.inserted} new, ${r.updated} changed, ${r.removed} removed, ${r.skipped} skipped, ${r.clashes} clashes`;
  return `${when} (${how}): ${status}. ${counts}.`;
}

function SourceBlock({
  source: s,
  runs,
  runsError,
  locationId,
  timeZone,
  spaces,
  spaceName,
  now,
}: {
  source: SourceRow;
  runs: RunRow[];
  runsError: string | null;
  locationId: string;
  timeZone: string;
  spaces: Parameters<typeof SpaceSelect>[0]['spaces'];
  spaceName: Map<string, string>;
  now: number;
}) {
  const state = sourceState(s, now);
  const last = runs[0];
  const refusedCount = last && last.status === 'refused' ? (last.refused_removals ?? 0) : 0;
  const hidden = (
    <>
      <input type="hidden" name="location_id" value={locationId} />
      <input type="hidden" name="source_id" value={s.id} />
    </>
  );
  return (
    <section>
      <h2>
        {s.name}
        {state === 'failing' || state === 'stale' ? <strong> ({STATE_LABEL[state]})</strong> : null}
        {state === 'paused' ? <em> (paused)</em> : null}
      </h2>
      <p>
        {PROVIDER_LABEL[s.provider] ?? s.provider}.{' '}
        {s.provider === 'file'
          ? 'Uploaded by a person.'
          : s.secret_masked
            ? `Link or key: ${s.secret_masked}`
            : 'No link or key saved yet.'}
        <br />
        Last tried: {timeAgo(s.last_attempt_at, now)}. Last worked: {timeAgo(s.last_synced_at, now)}
        . Status: {STATE_LABEL[state]}.
        {s.last_error && (state === 'failing' || state === 'stale') ? (
          <>
            <br />
            {s.last_error}
          </>
        ) : null}
        <br />
        {s.default_space_id
          ? `Space with no place rule: ${spaceName.get(s.default_space_id) ?? 'a space'}. `
          : 'No default space. '}
        Kind: {kindLabel(s.default_kind)}. Reads {s.window_past_days} days back and{' '}
        {s.window_future_days} days ahead.
      </p>
      <p>
        <Link href={`${PATH}/${s.id}`}>
          {s.provider === 'file'
            ? 'Place rules, kind rules and file upload'
            : 'Place rules and kind rules'}
        </Link>
      </p>

      {s.provider !== 'file' && s.status === 'active' ? (
        <SyncNowForm locationId={locationId} sourceId={s.id} />
      ) : null}

      {refusedCount > 0 ? (
        <div>
          <p role="alert">
            The last sync stopped before removing {refusedCount} bookings. {last?.error ?? ''}
          </p>
          <ActionForm
            action={confirmRemovalAction}
            submitLabel={`Confirm removal of ${refusedCount} bookings`}
          >
            {hidden}
            <input type="hidden" name="max_removals" value={String(refusedCount)} />
            <p>
              <label>
                <input type="checkbox" name="confirm" value="yes" required /> Yes, these bookings
                may be removed on the next sync
              </label>
            </p>
          </ActionForm>
        </div>
      ) : null}

      <details>
        <summary>Edit</summary>
        <ActionForm action={saveSourceAction} submitLabel="Save">
          {hidden}
          <input type="hidden" name="provider" value={s.provider} />
          <p>
            <label>
              Name <input name="name" required maxLength={100} defaultValue={s.name} />
            </label>
          </p>
          <SourceFields spaces={spaces} source={s} showCompany={s.provider === 'daysmart'} />
        </ActionForm>
      </details>

      {s.provider === 'ical_feed' ? (
        <details>
          <summary>{s.secret_masked ? 'Replace the feed link' : 'Set the feed link'}</summary>
          <ActionForm action={setFeedLinkAction} submitLabel="Save link">
            {hidden}
            <p>
              <label>
                Feed link (https:// or webcal://){' '}
                <input
                  type="password"
                  name="feed_url"
                  autoComplete="off"
                  required
                  maxLength={2000}
                  size={40}
                />
              </label>
              <br />
              <small>The link is kept private and is never shown again.</small>
            </p>
          </ActionForm>
          <TestConnectionForm locationId={locationId} sourceId={s.id} timeZone={timeZone} />
        </details>
      ) : null}
      {s.provider === 'daysmart' ? (
        <details>
          <summary>{s.secret_masked ? 'Replace the DaySmart key' : 'Set the DaySmart key'}</summary>
          <ActionForm action={setDaysmartKeysAction} submitLabel="Save keys">
            {hidden}
            <p>
              <label>
                API key{' '}
                <input type="password" name="api_key" autoComplete="off" required maxLength={500} />
              </label>
            </p>
            <p>
              <label>
                API secret{' '}
                <input
                  type="password"
                  name="api_secret"
                  autoComplete="off"
                  required
                  maxLength={500}
                />
              </label>
              <br />
              <small>They are kept private and are never shown again.</small>
            </p>
          </ActionForm>
        </details>
      ) : null}

      <ActionForm
        action={setSourceStatusAction}
        submitLabel={s.status === 'paused' ? 'Resume' : 'Pause'}
      >
        {hidden}
        <input type="hidden" name="status" value={s.status === 'paused' ? 'active' : 'paused'} />
      </ActionForm>
      <ConfirmAction
        action={setSourceStatusAction}
        label="Archive"
        question="Yes, archive this source. Its future imported bookings will be removed, and the link or key forgotten."
        fields={{ location_id: locationId, source_id: s.id, status: 'archived' }}
      />

      <h3>Last syncs</h3>
      {runsError ? <ErrorMessage message={runsError} /> : null}
      {runs.length === 0 && !runsError ? <p>No syncs yet.</p> : null}
      <ul>
        {runs.map((r) => (
          <li key={r.id}>
            {runLine(r, timeZone)}
            {r.error ? <> {r.error}</> : null}
            {r.warnings && r.warnings.length > 0 ? (
              <ul>
                {r.warnings.map((w, i) => (
                  <li key={`${r.id}:${i}`}>{w}</li>
                ))}
              </ul>
            ) : null}
          </li>
        ))}
      </ul>
    </section>
  );
}
