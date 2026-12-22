import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import {
  applyStartersAction,
  archiveReadingTypeAction,
  saveReadingTypeAction,
  setReadingTypeStatusAction,
} from '@/experiences/admin/actions/readings';
import { ArchivedMark, ErrorMessage } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { DAY_CHOICES, EVERY_CHOICES } from '@/experiences/readings/form';
import { Chip } from '@/experiences/ui/chip';
import {
  MAX_NAME,
  MAX_UNIT,
  STARTER_KEYS,
  STARTER_LABELS,
  clockText,
  dayParamSchema,
  listReadingTypes,
  localDateOf,
  missedLogsDay,
  rangeText,
  readingsDay,
  scheduleText,
  valueText,
  type ReadingTypeRow,
} from '@/domains/readings';
import { listSpaces } from '@/domains/resources';
import { addDays } from '@/lib/time';
import { buildHref, firstParam } from '@/lib/paging';

export const metadata = { title: 'Readings | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/readings';
type View = 'day' | 'missed' | 'setup';
const VIEWS: readonly { key: View; label: string }[] = [
  { key: 'day', label: 'Readings' },
  { key: 'missed', label: 'Missed' },
  { key: 'setup', label: 'Set up' },
];

export default async function AdminReadingsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canReadings');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'readings', 'admin', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage readings at any location.</p>;
  const { location, places } = choice;
  const zone = location.timezone;
  const today = localDateOf(currentTimeMs(), zone) ?? '';
  const asked = dayParamSchema.safeParse(firstParam(sp.date));
  const date = asked.success ? asked.data : today;
  const askedView = firstParam(sp.view);
  const view: View = askedView === 'missed' || askedView === 'setup' ? askedView : 'day';

  return (
    <main>
      <ModuleConsole name="readings" />
      <p>
        Pool, spa and food safety readings. Times are in the time zone of the location ({zone}).
      </p>
      <LocationLinks
        places={places}
        currentId={location.id}
        path={PATH}
        params={view === 'setup' ? { view } : { view, date }}
      />
      <p>
        {VIEWS.map((v, i) => (
          <span key={v.key}>
            {i > 0 ? ' | ' : ''}
            {v.key === view ? (
              <strong>{v.label}</strong>
            ) : (
              <Link
                href={buildHref(PATH, {
                  location: location.id,
                  view: v.key === 'day' ? undefined : v.key,
                  date: v.key === 'setup' ? undefined : date,
                })}
              >
                {v.label}
              </Link>
            )}
          </span>
        ))}
      </p>
      {view === 'setup' ? (
        <SetupView orgId={orgId} locationId={location.id} />
      ) : (
        <>
          <DayLinks locationId={location.id} view={view} date={date} today={today} />
          {view === 'day' ? (
            <DayView locationId={location.id} zone={zone} date={date} />
          ) : (
            <MissedView locationId={location.id} zone={zone} date={date} />
          )}
        </>
      )}
    </main>
  );
}

function DayLinks({
  locationId,
  view,
  date,
  today,
}: {
  locationId: string;
  view: View;
  date: string;
  today: string;
}) {
  const before = addDays(date, -1);
  const after = addDays(date, 1);
  const v = view === 'day' ? undefined : view;
  return (
    <p>
      <strong>{date}</strong>{' '}
      {before ? (
        <Link href={buildHref(PATH, { location: locationId, view: v, date: before })}>
          Day before
        </Link>
      ) : null}
      {after && after <= today ? (
        <>
          {' | '}
          <Link href={buildHref(PATH, { location: locationId, view: v, date: after })}>
            Day after
          </Link>
        </>
      ) : null}
      {date !== today ? (
        <>
          {' | '}
          <Link href={buildHref(PATH, { location: locationId, view: v })}>Today</Link>
        </>
      ) : null}
    </p>
  );
}

async function DayView({
  locationId,
  zone,
  date,
}: {
  locationId: string;
  zone: string;
  date: string;
}) {
  const day = await readingsDay(locationId, date);
  if (!day.ok) return <ErrorMessage message={day.message} />;
  if (day.data.length === 0) return <p>No readings on this day.</p>;
  return (
    <ul>
      {day.data.map((r) => (
        <li key={r.reading_id} className="card p-4">
          <p className="flex flex-wrap items-center gap-1.5 font-semibold">
            {r.reading_type_name}: {String(r.value)}
            {r.unit ? ` ${r.unit}` : ''}
            {r.out_of_range ? <Chip tone="danger">Out of range</Chip> : null}
            {r.corrected ? <Chip>Fixed</Chip> : null}
            {r.corrects_reading_id ? <Chip>A fix</Chip> : null}
          </p>
          <p className="text-sm text-muted">
            Safe:{' '}
            {rangeText(
              { min: r.min_value, max: r.max_value },
              r.unit,
              decimalsOf(r.min_value, r.max_value),
            )}{' '}
            · {r.taken_by_name ?? 'Someone'}, {clockText(r.taken_at, zone)}
            {r.events_capped ? ' · No alert sent (too many this hour)' : ''}
          </p>
          {r.action_note ? <p className="mt-1 text-sm">What was done: {r.action_note}</p> : null}
        </li>
      ))}
    </ul>
  );
}

/** The decimals to show a stored range with: as many as the range has. */
function decimalsOf(...values: (number | null)[]): number {
  let d = 0;
  for (const v of values) {
    if (v === null) continue;
    const s = String(v);
    const dot = s.indexOf('.');
    if (dot >= 0) d = Math.max(d, Math.min(3, s.length - dot - 1));
  }
  return d;
}

async function MissedView({
  locationId,
  zone,
  date,
}: {
  locationId: string;
  zone: string;
  date: string;
}) {
  const missed = await missedLogsDay(locationId, date);
  if (!missed.ok) return <ErrorMessage message={missed.message} />;
  return (
    <>
      <p className="text-sm text-muted">
        A reading not taken by its due time plus the grace time is missed, and the readings managers
        get an alert. A missed checklist is listed here too, and the checklist managers get an
        alert. Who was on duty comes from the published schedule.
      </p>
      {missed.data.length === 0 ? <p>Nothing missed on this day.</p> : null}
      <ul>
        {missed.data.map((m) => (
          <li key={`${m.kind}:${m.item_id}`} className="card p-4">
            <p className="flex flex-wrap items-center gap-1.5 font-semibold">
              {m.kind === 'checklist' ? 'Checklist: ' : ''}
              {m.subject_name}, due {clockText(m.due_at, zone)}
              {m.covered ? <Chip>Taken late</Chip> : <Chip tone="danger">Missed</Chip>}
              {m.flagged ? null : <Chip>No alert sent</Chip>}
            </p>
            <p className="text-sm text-muted">
              Who was on duty:{' '}
              {m.on_duty_names === null
                ? 'Not shown (you need to see the staff schedule here)'
                : m.on_duty_names.length > 0
                  ? m.on_duty_names.join(', ')
                  : 'No one on the schedule'}
            </p>
          </li>
        ))}
      </ul>
    </>
  );
}

async function SetupView({ orgId, locationId }: { orgId: string; locationId: string }) {
  const [types, spaces] = await Promise.all([
    listReadingTypes(orgId, locationId, { includeArchived: true }),
    listSpaces(orgId, locationId),
  ]);
  if (!types.ok) return <ErrorMessage message={types.message} />;
  const allSpaces = spaces.ok ? spaces.data : [];
  const spaceName = new Map(allSpaces.map((s) => [s.id, s.name]));
  const taken = new Set(types.data.map((t) => t.starter_key).filter(Boolean));
  const starters = STARTER_KEYS.filter((k) => !taken.has(k));
  return (
    <>
      <h2>Reading types</h2>
      {types.data.length === 0 ? (
        <p>No readings set up yet. Add one or start from the list below.</p>
      ) : null}
      <ul>
        {types.data.map((t) => (
          <li key={t.id} className="card p-4">
            <p className="flex flex-wrap items-center gap-1.5 font-semibold">
              {t.name}
              {t.space_id ? ` (${spaceName.get(t.space_id) ?? 'a space'})` : ''}
              {t.status === 'draft' ? <Chip>Draft</Chip> : <Chip tone="ok">In use</Chip>}
              <ArchivedMark archivedAt={t.archived_at} />
            </p>
            <p className="text-sm text-muted">
              Safe: {rangeText({ min: t.min_value, max: t.max_value }, t.unit, t.decimals)} · Due:{' '}
              {scheduleText(t)}
              {t.schedule_kind !== 'none' ? ` · Grace ${t.grace_minutes} min` : ''}
            </p>
            {!t.archived_at ? (
              <>
                <ActionForm
                  action={setReadingTypeStatusAction}
                  submitLabel={t.status === 'draft' ? 'Turn on' : 'Make a draft'}
                >
                  <input type="hidden" name="location_id" value={locationId} />
                  <input type="hidden" name="reading_type_id" value={t.id} />
                  <input
                    type="hidden"
                    name="status"
                    value={t.status === 'draft' ? 'active' : 'draft'}
                  />
                </ActionForm>
                <details>
                  <summary>Edit</summary>
                  <ActionForm action={saveReadingTypeAction} submitLabel="Save">
                    <input type="hidden" name="location_id" value={locationId} />
                    <input type="hidden" name="reading_type_id" value={t.id} />
                    <TypeFields t={t} />
                  </ActionForm>
                </details>
              </>
            ) : null}
            <ActionForm
              action={archiveReadingTypeAction}
              submitLabel={t.archived_at ? 'Restore' : 'Archive'}
            >
              <input type="hidden" name="location_id" value={locationId} />
              <input type="hidden" name="reading_type_id" value={t.id} />
              <input type="hidden" name="archived" value={t.archived_at ? 'no' : 'yes'} />
            </ActionForm>
          </li>
        ))}
      </ul>

      <section className="card my-4 p-4">
        <h2 className="text-lg font-bold">Add a reading</h2>
        <p className="text-sm text-muted">It is in use as soon as you add it.</p>
        <ActionForm action={saveReadingTypeAction} submitLabel="Add reading">
          <input type="hidden" name="location_id" value={locationId} />
          <p>
            <label>
              Space (optional){' '}
              <select name="space_id" defaultValue="">
                <option value="">The whole location</option>
                {allSpaces
                  .filter((s) => !s.archived_at)
                  .map((s) => (
                    <option key={s.id} value={s.id}>
                      {s.name}
                    </option>
                  ))}
              </select>
            </label>
          </p>
          <TypeFields t={null} />
        </ActionForm>
      </section>

      {starters.length > 0 ? (
        <section className="card my-4 p-4">
          <h2 className="text-lg font-bold">Starter readings</h2>
          <p className="text-sm text-muted">
            Common pool and food safety readings. They arrive as drafts: check the safe ranges
            against your local health code, then tap &quot;Turn on&quot;.
          </p>
          <ActionForm action={applyStartersAction} submitLabel="Add starters">
            <input type="hidden" name="location_id" value={locationId} />
            {starters.map((k) => (
              <p key={k}>
                <label>
                  <input type="checkbox" name="keys" value={k} /> {STARTER_LABELS[k]}
                </label>
              </p>
            ))}
          </ActionForm>
        </section>
      ) : null}
    </>
  );
}

const hhmm = (t: string | null) => (t ? t.slice(0, 5) : '');

function TypeFields({ t }: { t: ReadingTypeRow | null }) {
  const days = new Set(t?.days_of_week ?? [1, 2, 3, 4, 5, 6, 7]);
  return (
    <>
      <p>
        <label>
          Name <input name="name" required maxLength={MAX_NAME} defaultValue={t?.name ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Unit (optional) <input name="unit" maxLength={MAX_UNIT} defaultValue={t?.unit ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Lowest safe value{' '}
          <input
            name="min_value"
            inputMode="decimal"
            maxLength={12}
            defaultValue={
              t?.min_value === null || t === null ? '' : valueText(t.min_value, t.decimals)
            }
          />
        </label>{' '}
        <label>
          Highest safe value{' '}
          <input
            name="max_value"
            inputMode="decimal"
            maxLength={12}
            defaultValue={
              t?.max_value === null || t === null ? '' : valueText(t.max_value, t.decimals)
            }
          />
        </label>
      </p>
      <p className="text-sm text-muted">Leave one blank for no limit on that side.</p>
      <p>
        <label>
          Decimals{' '}
          <select name="decimals" defaultValue={String(t?.decimals ?? 0)}>
            {[0, 1, 2, 3].map((d) => (
              <option key={d} value={d}>
                {d}
              </option>
            ))}
          </select>
        </label>
      </p>
      <p>
        <label>
          When due{' '}
          <select name="schedule_kind" defaultValue={t?.schedule_kind ?? 'times'}>
            <option value="times">At set times</option>
            <option value="every">Every few hours</option>
            <option value="none">No schedule</option>
          </select>
        </label>
      </p>
      <p>
        <label>
          Set times (like 08:00, 14:00){' '}
          <input
            name="times"
            maxLength={200}
            defaultValue={(t?.times ?? []).map(hhmm).join(', ')}
          />
        </label>
      </p>
      <p>
        <label>
          Every{' '}
          <select name="every_minutes" defaultValue={String(t?.every_minutes ?? 240)}>
            {EVERY_CHOICES.map((c) => (
              <option key={c.minutes} value={c.minutes}>
                {c.label}
              </option>
            ))}
          </select>
        </label>{' '}
        <label>
          from{' '}
          <input name="window_start" type="time" defaultValue={hhmm(t?.window_start ?? '08:00')} />
        </label>{' '}
        <label>
          to <input name="window_end" type="time" defaultValue={hhmm(t?.window_end ?? '20:00')} />
        </label>
      </p>
      <fieldset>
        <legend>Days</legend>
        {DAY_CHOICES.map((d) => (
          <label key={d.day} className="mr-3">
            <input type="checkbox" name="days" value={d.day} defaultChecked={days.has(d.day)} />{' '}
            {d.label}
          </label>
        ))}
      </fieldset>
      <p>
        <label>
          Grace time (minutes){' '}
          <input
            name="grace_minutes"
            inputMode="numeric"
            maxLength={3}
            defaultValue={String(t?.grace_minutes ?? 30)}
          />
        </label>
      </p>
      <p className="text-sm text-muted">
        A reading counts for a due time if it is taken within the grace time either side. Closed
        days and the hours of the space are skipped.
      </p>
    </>
  );
}
