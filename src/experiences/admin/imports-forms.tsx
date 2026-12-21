'use client';

// The three imports forms that show more than a message: "Sync now", "Test connection" and the
// file upload. Server Actions do the work; these only show the plain result. A link or key typed
// here goes to the action and is never put back into the form.
import { useActionState } from 'react';
import {
  syncNowAction,
  testConnectionAction,
  uploadFileAction,
  type SyncState,
  type TestState,
} from './actions/imports';

/** "Sync now" for a feed or DaySmart source. */
export function SyncNowForm({ locationId, sourceId }: { locationId: string; sourceId: string }) {
  const [state, action, pending] = useActionState<SyncState, FormData>(syncNowAction, {});
  return (
    <form action={action}>
      <input type="hidden" name="location_id" value={locationId} />
      <input type="hidden" name="source_id" value={sourceId} />
      {state.message ? <p role={state.ok ? 'status' : 'alert'}>{state.message}</p> : null}
      <button type="submit" disabled={pending}>
        {pending ? 'Syncing...' : 'Sync now'}
      </button>
    </form>
  );
}

/** Upload an .ics or .csv for a file source. */
export function UploadFileForm({ locationId, sourceId }: { locationId: string; sourceId: string }) {
  const [state, action, pending] = useActionState<SyncState, FormData>(uploadFileAction, {});
  return (
    <form action={action}>
      <input type="hidden" name="location_id" value={locationId} />
      <input type="hidden" name="source_id" value={sourceId} />
      <p>
        <label>
          File (.ics or .csv, up to 2.9 MB){' '}
          <input type="file" name="file" accept=".ics,.csv,text/calendar,text/csv" required />
        </label>
      </p>
      {state.message ? <p role={state.ok ? 'status' : 'alert'}>{state.message}</p> : null}
      <button type="submit" disabled={pending}>
        {pending ? 'Importing...' : 'Import this file'}
      </button>
    </form>
  );
}

/** "Test connection": reads a typed link, shows what it found, saves nothing. */
export function TestConnectionForm({
  locationId,
  sourceId,
  timeZone,
}: {
  locationId: string;
  sourceId?: string;
  timeZone: string;
}) {
  const [state, action, pending] = useActionState<TestState, FormData>(testConnectionAction, {});
  const when = (iso: string) =>
    new Intl.DateTimeFormat('en-US', {
      timeZone,
      weekday: 'short',
      month: 'short',
      day: 'numeric',
      hour: 'numeric',
      minute: '2-digit',
    }).format(new Date(iso));
  return (
    <form action={action}>
      <input type="hidden" name="location_id" value={locationId} />
      <input type="hidden" name="source_id" value={sourceId ?? ''} />
      <p>
        <label>
          Feed link{' '}
          <input
            type="password"
            name="feed_url"
            autoComplete="off"
            required
            maxLength={2000}
            size={40}
          />
        </label>
      </p>
      {state.message ? <p role={state.ok ? 'status' : 'alert'}>{state.message}</p> : null}
      {state.preview ? (
        <div>
          <p>
            {state.preview.total} events in the time window
            {state.preview.unmatched > 0
              ? `; ${state.preview.unmatched} have a place that matches no rule`
              : ''}
            . Times are in {timeZone}.
          </p>
          {state.preview.events.length > 0 ? (
            <ul>
              {state.preview.events.map((e) => (
                <li key={`${e.uid}:${e.start}`}>
                  {e.title}: {when(e.start)}
                  {e.place ? `, ${e.place}` : ''}
                  {e.spaceId ? '' : ' (no space yet)'}
                </li>
              ))}
            </ul>
          ) : null}
          {state.preview.places.length > 0 ? (
            <>
              <p>Place names found:</p>
              <ul>
                {state.preview.places.map((p) => (
                  <li key={p.name}>
                    {p.name} ({p.count})
                  </li>
                ))}
              </ul>
            </>
          ) : null}
          {state.preview.warnings.length > 0 ? (
            <ul>
              {state.preview.warnings.map((w) => (
                <li key={w}>{w}</li>
              ))}
            </ul>
          ) : null}
        </div>
      ) : null}
      <button type="submit" disabled={pending}>
        {pending ? 'Testing...' : 'Test connection'}
      </button>
    </form>
  );
}
