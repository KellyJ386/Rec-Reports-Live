import { notFound } from 'next/navigation';
import { Chip } from '@/experiences/ui/chip';
import { LocationLinks } from '@/experiences/facility/ui';
import { OfflineFillForm } from '@/experiences/offline/offline-fill-form';
import { OfflineSetup } from '@/experiences/offline/offline-setup';
import { QueuePanel } from '@/experiences/offline/queue-panel';
import { getSessionContext } from '@/lib/auth';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { chooseStaffPlace } from '@/experiences/employee/places';
import { recordReadingAction } from '@/experiences/employee/actions/readings';
import { newSubmissionId } from '@/experiences/checklists/ids';
import {
  MAX_NOTE,
  clockText,
  listReadingTypes,
  listReadings,
  localDateOf,
  localToInstantMs,
  rangeText,
  scheduleText,
  valueText,
} from '@/domains/readings';
import { listSpaces } from '@/domains/resources';
import { firstParam, parsePage } from '@/lib/paging';
import { addDays } from '@/lib/time';

export const metadata = { title: 'Readings | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function ReadingsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.readings) notFound();
  const { userId } = await getSessionContext();
  const sp = await searchParams;
  const choice = await chooseStaffPlace(orgId, 'readings', firstParam(sp.location));
  const saved = firstParam(sp.saved);
  return (
    <main>
      <h1>Readings</h1>
      {!choice.ok ? <ErrorMessage message={choice.message} /> : null}
      {choice.ok && choice.none ? <p>You cannot see readings at any location.</p> : null}
      {choice.ok && !choice.none ? (
        <ReadingsBody
          userId={userId}
          orgId={orgId}
          choice={choice}
          page={parsePage(sp.page)}
          saved={saved === 'out' ? 'out' : saved === '1' ? 'ok' : null}
          chosenType={firstParam(sp.type)}
        />
      ) : null}
    </main>
  );
}

async function ReadingsBody({
  userId,
  orgId,
  choice,
  page,
  saved,
  chosenType,
}: {
  /** The signed-in account: a reading kept on this phone while offline is tagged with it. */
  userId: string;
  orgId: string;
  choice: Extract<Awaited<ReturnType<typeof chooseStaffPlace>>, { none: false }>;
  page: number;
  saved: 'ok' | 'out' | null;
  chosenType: string | undefined;
}) {
  const { location, places, canEdit } = choice;
  const zone = location.timezone;
  const today = localDateOf(currentTimeMs(), zone);
  const tomorrow = today ? addDays(today, 1) : null;
  const start = today ? localToInstantMs(today, '00:00', zone) : null;
  const end = tomorrow ? localToInstantMs(tomorrow, '00:00', zone) : null;
  if (start === null || end === null) {
    return <ErrorMessage message="Could not work out today's date. Try again." />;
  }
  const [types, readings, spaces] = await Promise.all([
    listReadingTypes(orgId, location.id, { activeOnly: true }),
    listReadings(
      orgId,
      location.id,
      { start: new Date(start).toISOString(), end: new Date(end).toISOString() },
      page,
    ),
    listSpaces(orgId, location.id),
  ]);
  if (!types.ok) return <ErrorMessage message={types.message} />;
  if (!readings.ok) return <ErrorMessage message={readings.message} />;
  const spaceName = new Map((spaces.ok ? spaces.data : []).map((s) => [s.id, s.name]));
  const typeById = new Map(types.data.map((t) => [t.id, t]));
  const rows = readings.data.rows;
  const corrected = new Set(rows.map((r) => r.corrects_reading_id).filter(Boolean));
  const typeLabel = (id: string) => {
    const t = typeById.get(id);
    if (!t) return 'A reading';
    return t.space_id && spaceName.get(t.space_id)
      ? `${t.name} (${spaceName.get(t.space_id)})`
      : t.name;
  };

  return (
    <>
      <OfflineSetup owner={userId} />
      <QueuePanel
        owner={userId}
        offlineText="Offline. New readings will send when you're back online, within 4 hours."
      />
      <LocationLinks places={places} currentId={location.id} path="/app/readings" />
      {saved === 'ok' ? <p role="status">Reading saved.</p> : null}
      {saved === 'out' ? (
        <p role="status">Reading saved. It is out of range, so it is marked for the managers.</p>
      ) : null}

      {canEdit && types.data.length === 0 ? <p>No readings are set up here yet.</p> : null}
      {canEdit && types.data.length > 0 ? (
        <section className="card my-4 p-4">
          <h2 className="text-lg font-bold">Take a reading</h2>
          {/* Kept on this phone when there is no connection, with the time it was taken. */}
          <OfflineFillForm
            action={recordReadingAction}
            submitLabel="Save reading"
            owner={userId}
            orgId={orgId}
            kind="reading"
            freshAfterQueue
            readingTimeZone={zone}
            readingRanges={Object.fromEntries(
              types.data.map((t) => [
                t.id,
                { min: t.min_value, max: t.max_value, decimals: t.decimals, name: typeLabel(t.id) },
              ]),
            )}
          >
            <input type="hidden" name="location_id" value={location.id} />
            <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
            <p>
              <label>
                Reading{' '}
                <select
                  name="reading_type_id"
                  required
                  defaultValue={chosenType && typeById.has(chosenType) ? chosenType : ''}
                >
                  <option value="" disabled>
                    Choose one
                  </option>
                  {types.data.map((t) => (
                    <option key={t.id} value={t.id}>
                      {typeLabel(t.id)}:{' '}
                      {rangeText({ min: t.min_value, max: t.max_value }, t.unit, t.decimals)}
                    </option>
                  ))}
                </select>
              </label>
            </p>
            <p>
              <label>
                Value
                <br />
                <input
                  name="value"
                  type="text"
                  inputMode="decimal"
                  required
                  maxLength={12}
                  autoComplete="off"
                  style={{ fontSize: '2rem', width: '8ch' }}
                />
              </label>
            </p>
            <p>
              <label>
                What was done (needed if out of range)
                <br />
                <textarea name="action_note" maxLength={MAX_NOTE} rows={2} />
              </label>
            </p>
            <details>
              <summary>Taken earlier?</summary>
              <p>
                <label>
                  Time taken <input name="taken_time" type="time" />
                </label>
              </p>
              <p className="text-sm text-muted">Up to 4 hours back. Leave blank for now.</p>
            </details>
            {rows.length > 0 ? (
              <details>
                <summary>Fixing a wrong reading?</summary>
                <p>
                  <label>
                    This replaces{' '}
                    <select name="corrects_reading_id" defaultValue="">
                      <option value="">Nothing (a new reading)</option>
                      {rows
                        .filter((r) => !corrected.has(r.id))
                        .map((r) => (
                          <option key={r.id} value={r.id}>
                            {typeLabel(r.reading_type_id)}:{' '}
                            {valueText(
                              Number(r.value),
                              typeById.get(r.reading_type_id)?.decimals ?? 0,
                            )}{' '}
                            at {clockText(r.taken_at, zone)}
                          </option>
                        ))}
                    </select>
                  </label>
                </p>
                <p className="text-sm text-muted">
                  The wrong reading stays on the record, marked fixed.
                </p>
              </details>
            ) : null}
          </OfflineFillForm>
        </section>
      ) : null}

      {types.data.length > 0 ? (
        <>
          <h2>Due</h2>
          <ul>
            {types.data.map((t) => (
              <li key={t.id}>
                <strong>{typeLabel(t.id)}</strong>: {scheduleText(t)}
              </li>
            ))}
          </ul>
        </>
      ) : null}

      <h2>Today&apos;s readings</h2>
      {rows.length === 0 ? <p>No readings yet today.</p> : null}
      <ul>
        {rows.map((r) => {
          const t = typeById.get(r.reading_type_id);
          const value = Number(r.value);
          return (
            <li key={r.id} className="card flex items-center gap-4 p-4">
              <span
                className={`grid min-w-14 shrink-0 place-items-center rounded-2xl px-2 py-3 text-xl font-bold tabular-nums ${
                  r.out_of_range ? 'bg-danger-soft text-danger' : 'bg-brand-soft text-brand'
                }`}
              >
                {t ? valueText(value, t.decimals) : String(value)}
              </span>
              <div className="min-w-0 flex-1">
                <p className="flex flex-wrap items-center gap-1.5 font-semibold">
                  {typeLabel(r.reading_type_id)}
                  {r.out_of_range ? <Chip tone="danger">Out of range</Chip> : null}
                  {corrected.has(r.id) ? <Chip>Fixed</Chip> : null}
                </p>
                <p className="text-sm text-muted">
                  {rangeText(
                    {
                      min: r.min_value === null ? null : Number(r.min_value),
                      max: r.max_value === null ? null : Number(r.max_value),
                    },
                    r.unit,
                    t?.decimals ?? 0,
                  )}{' '}
                  · {clockText(r.taken_at, zone)}
                </p>
              </div>
            </li>
          );
        })}
      </ul>
      <Pager
        path="/app/readings"
        page={readings.data.page}
        total={readings.data.total}
        pageSize={readings.data.pageSize}
        params={{ location: location.id }}
      />
    </>
  );
}
