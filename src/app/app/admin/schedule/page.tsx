import Link from 'next/link';
import { Chip } from '@/experiences/ui/chip';
import { Icon } from '@/experiences/ui/icons';
import { LocationLinks } from '@/experiences/facility/ui';
import { ScheduleConsole } from '@/experiences/schedule/admin-console';
import { WeekBoardView } from '@/experiences/schedule/week-board-view';
import { boardTotals, weekBoard } from '@/experiences/schedule/week-board';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import {
  addShiftAction,
  applyTemplateAction,
  assignShiftAction,
  cancelShiftAction,
  createScheduleAction,
  publishScheduleAction,
  updateShiftAction,
} from '@/experiences/admin/actions/schedule';
import { OverrideForm } from '@/experiences/admin/override-form';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { ErrorMessage } from '@/experiences/admin/ui';
import { loadNames, loadScheduleLookups, nameOf } from '@/experiences/schedule/lookups';
import { listLocationPeople } from '@/experiences/schedule/people';
import { addDays, utcToZonedLocal } from '@/lib/time';
import { displayName } from '@/domains/identity';
import { listSpaces } from '@/domains/resources';
import { buildHref, firstParam } from '@/lib/paging';
import {
  formatShiftRange,
  getSchedule,
  listPositions,
  listShiftOverrides,
  listScheduleShifts,
  listTemplates,
  todayIn,
  weekStartOf,
} from '@/domains/staffing';

export const metadata = { title: 'Schedule | Rec Reports' };

const PATH = '/app/admin/schedule';

export default async function AdminSchedulePage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireAdminArea('canSchedule');
  const sp = await searchParams;
  const [places, lookups] = await Promise.all([
    getLocationsWithPermission(orgId, 'staff_schedule', 'edit'),
    loadScheduleLookups(orgId),
  ]);
  if (!places.ok) return <ErrorMessage message={places.message} />;
  const location = places.data.find((l) => l.id === firstParam(sp.location)) ?? places.data[0];
  if (!location) {
    return (
      <main>
        <ScheduleConsole orgId={orgId} canRequests={access.canScheduleRequests} />
        <p>You cannot build a schedule at any location.</p>
      </main>
    );
  }
  const zone = location.timezone;
  const weekParam = firstParam(sp.week);
  const week =
    weekStartOf(
      weekParam && /^\d{4}-\d{2}-\d{2}$/.test(weekParam) ? weekParam : todayIn(zone),
      lookups.weekStartsOn,
    ) ?? todayIn(zone);

  const [scheduleRes, positions, templates, people, spacesRes] = await Promise.all([
    getSchedule(orgId, location.id, week),
    listPositions(orgId, { locationId: location.id }),
    listTemplates(orgId, location.id),
    listLocationPeople(orgId, location.id),
    listSpaces(orgId, location.id),
  ]);
  const allSpaces = spacesRes.ok ? spacesRes.data : [];
  const spaces = allSpaces.filter((x) => !x.archived_at);
  const spaceName = new Map(allSpaces.map((x) => [x.id, x.name]));
  const schedule = scheduleRes.ok ? scheduleRes.data : null;
  const shiftsRes = schedule ? await listScheduleShifts(orgId, schedule.id) : null;
  const shifts = shiftsRes && shiftsRes.ok ? shiftsRes.data : [];
  const names = await loadNames(
    orgId,
    shifts.map((s) => s.assigned_person_id),
  );
  // Overrides come from a function that only schedulers may call; a refusal shows nothing.
  const overrides = schedule ? await listShiftOverrides(schedule.id) : null;
  const overridden = new Set(
    overrides && overrides.ok ? overrides.data.map((o) => o.shift_id) : [],
  );

  const draft = schedule?.status === 'draft';
  const dates = Array.from({ length: 7 }, (_, i) => addDays(week, i) ?? week);
  const personName = new Map(people.map((p) => [p.id, displayName(p)]));
  const rows = weekBoard(
    shifts,
    dates,
    zone,
    people.map((p) => ({ id: p.id, name: displayName(p) })),
  );
  const totals = boardTotals(shifts);
  const selectedId = firstParam(sp.shift);
  const sel = shifts.find((x) => x.id === selectedId) ?? null;
  const addParam = firstParam(sp.add);
  const addDay = addParam && dates.includes(addParam) ? addParam : null;
  const here = (extra: Record<string, string | undefined> = {}) =>
    buildHref(PATH, { location: location.id, week, ...extra });
  const thisWeek = weekStartOf(todayIn(zone), lookups.weekStartsOn) ?? todayIn(zone);

  return (
    <main className="max-w-none">
      <ScheduleConsole orgId={orgId} canRequests={access.canScheduleRequests} />
      <LocationLinks places={places.data} currentId={location.id} path={PATH} params={{ week }} />

      <div className="mb-4 flex flex-wrap items-center gap-2">
        <div className="flex items-center rounded-full border border-line bg-surface">
          <Link
            href={buildHref(PATH, { location: location.id, week: addDays(week, -7) ?? week })}
            className="grid size-10 place-items-center rounded-full text-ink no-underline hover:bg-surface-2"
          >
            <Icon name="chevronLeft" />
            <span className="sr-only">Earlier week</span>
          </Link>
          <span className="px-2 text-sm font-semibold">{weekTitle(dates)}</span>
          <Link
            href={buildHref(PATH, { location: location.id, week: addDays(week, 7) ?? week })}
            className="grid size-10 place-items-center rounded-full text-ink no-underline hover:bg-surface-2"
          >
            <Icon name="chevronRight" />
            <span className="sr-only">Later week</span>
          </Link>
        </div>
        {week !== thisWeek ? (
          <Link
            href={buildHref(PATH, { location: location.id })}
            className="btn btn-secondary min-h-10 px-3 text-sm"
          >
            This week
          </Link>
        ) : null}
        {schedule ? (
          <Chip tone={draft ? 'warn' : 'ok'}>
            {draft ? 'Draft: staff cannot see it' : 'Published'}
          </Chip>
        ) : null}
        <span className="flex-1" />
        {schedule ? (
          <Link
            href={here({ add: dates[0] }) + '#add'}
            className="btn btn-secondary min-h-10 px-3 text-sm"
          >
            <Icon name="plus" className="size-4" />
            Add shift
          </Link>
        ) : null}
        {schedule && draft ? (
          <ConfirmAction
            action={publishScheduleAction}
            label="Publish"
            question="Yes, publish this week and tell the people on it"
            fields={{ location_id: location.id, schedule_id: schedule.id }}
          />
        ) : null}
      </div>
      <p className="mb-4 text-xs text-muted">Times are in {zone}.</p>

      {!scheduleRes.ok ? <ErrorMessage message={scheduleRes.message} /> : null}
      {shiftsRes && !shiftsRes.ok ? <ErrorMessage message={shiftsRes.message} /> : null}

      {!schedule ? (
        <section className="card p-5">
          <h2 className="mb-1 text-lg font-bold">No schedule for this week yet</h2>
          <p className="mb-3 text-sm text-muted">
            It starts as a draft. Nobody sees it until you publish.
          </p>
          <ActionForm action={createScheduleAction} submitLabel="Start this week">
            <input type="hidden" name="location_id" value={location.id} />
            <input type="hidden" name="week_start" value={week} />
          </ActionForm>
        </section>
      ) : (
        <>
          <ul className="mb-4 grid grid-cols-3 gap-3 sm:max-w-lg">
            <Stat label="Shifts" value={totals.shifts} />
            <Stat label="Open" value={totals.open} warn={totals.open > 0} />
            <Stat label="Hours" value={totals.hours} />
          </ul>

          <WeekBoardView
            rows={rows}
            dates={dates}
            zone={zone}
            today={todayIn(zone)}
            positionName={(id) => lookups.positions.get(id) ?? 'Shift'}
            spaceName={(id) => spaceName.get(id)}
            selectedId={sel?.id ?? null}
            overridden={overridden}
            shiftHref={(id) => here({ shift: id }) + '#shift'}
            addHref={(d) => here({ add: d }) + '#add'}
          />

          <div className="grid gap-6 lg:grid-cols-2">
            {sel ? (
              <section id="shift" className="card p-5">
                <div className="mb-3 flex items-start gap-2">
                  <div className="flex-1">
                    <h2 className="text-lg font-bold">
                      {lookups.positions.get(sel.position_id) ?? 'Shift'}
                    </h2>
                    <p className="text-sm text-muted">
                      {formatShiftRange(sel.starts_at, sel.ends_at, zone)}
                      {sel.space_id ? ` · ${spaceName.get(sel.space_id) ?? 'A space'}` : ''}
                    </p>
                    <p className="text-sm">
                      {sel.status === 'cancelled'
                        ? 'Cancelled.'
                        : sel.assigned_person_id
                          ? `Assigned to ${personName.get(sel.assigned_person_id) ?? nameOf(names, sel.assigned_person_id)}.`
                          : 'Open: nobody is on it yet.'}
                    </p>
                  </div>
                  <Link href={here()} className="text-sm">
                    Close
                  </Link>
                </div>
                {sel.status !== 'cancelled' ? (
                  <div className="space-y-4">
                    <OverrideForm
                      action={assignShiftAction}
                      submitLabel="Assign"
                      overrideLabel="Assign anyway"
                    >
                      <input type="hidden" name="location_id" value={location.id} />
                      <input type="hidden" name="week" value={week} />
                      <input type="hidden" name="shift_id" value={sel.id} />
                      <p>
                        <label>
                          Person{' '}
                          <select
                            key={sel.assigned_person_id ?? 'open'}
                            name="person_id"
                            defaultValue={sel.assigned_person_id ?? ''}
                          >
                            <option value="">Nobody (open shift)</option>
                            {people.map((p) => (
                              <option key={p.id} value={p.id}>
                                {displayName(p)}
                              </option>
                            ))}
                          </select>
                        </label>
                      </p>
                    </OverrideForm>
                    <ActionForm action={updateShiftAction} submitLabel="Save times">
                      <input type="hidden" name="location_id" value={location.id} />
                      <input type="hidden" name="shift_id" value={sel.id} />
                      <input type="hidden" name="current_space_id" value={sel.space_id ?? ''} />
                      <SpacePicker
                        key={sel.space_id ?? 'none'}
                        spaces={spaces}
                        current={sel.space_id}
                        currentName={sel.space_id ? spaceName.get(sel.space_id) : undefined}
                      />
                      <p>
                        <label>
                          Position{' '}
                          <select name="position_id" defaultValue={sel.position_id}>
                            {positions.ok
                              ? positions.data.map((p) => (
                                  <option key={p.id} value={p.id}>
                                    {p.name}
                                  </option>
                                ))
                              : null}
                          </select>
                        </label>
                      </p>
                      <p>
                        <label>
                          Starts ({zone}){' '}
                          <input
                            type="datetime-local"
                            name="starts_at"
                            required
                            defaultValue={utcToZonedLocal(sel.starts_at, zone)}
                          />
                        </label>
                      </p>
                      <p>
                        <label>
                          Ends ({zone}){' '}
                          <input
                            type="datetime-local"
                            name="ends_at"
                            required
                            defaultValue={utcToZonedLocal(sel.ends_at, zone)}
                          />
                        </label>
                      </p>
                      <p>
                        <label>
                          Note (leave blank to keep it) <input name="notes" maxLength={1000} />
                        </label>
                      </p>
                    </ActionForm>
                    <ConfirmAction
                      action={cancelShiftAction}
                      label="Cancel shift"
                      question="Yes, cancel this shift"
                      fields={{ location_id: location.id, shift_id: sel.id }}
                    />
                  </div>
                ) : null}
              </section>
            ) : null}

            <section id="add" className="card p-5">
              <h2 className="mb-1 text-lg font-bold">Add a shift</h2>
              <p className="mb-3 text-sm text-muted">
                The shift starts open. Assign someone after you add it.
              </p>
              <ActionForm action={addShiftAction} submitLabel="Add shift">
                <input type="hidden" name="location_id" value={location.id} />
                <input type="hidden" name="schedule_id" value={schedule.id} />
                <SpacePicker spaces={spaces} current={null} />
                <p>
                  <label>
                    Position{' '}
                    <select name="position_id" required defaultValue="">
                      <option value="" disabled>
                        Choose a position
                      </option>
                      {positions.ok
                        ? positions.data.map((p) => (
                            <option key={p.id} value={p.id}>
                              {p.name}
                            </option>
                          ))
                        : null}
                    </select>
                  </label>
                </p>
                <p>
                  <label>
                    Starts ({zone}){' '}
                    <input
                      type="datetime-local"
                      name="starts_at"
                      required
                      defaultValue={addDay ? `${addDay}T09:00` : undefined}
                    />
                  </label>
                </p>
                <p>
                  <label>
                    Ends ({zone}){' '}
                    <input
                      type="datetime-local"
                      name="ends_at"
                      required
                      defaultValue={addDay ? `${addDay}T17:00` : undefined}
                    />
                  </label>
                </p>
                <p>
                  <label>
                    Note (optional) <input name="notes" maxLength={1000} />
                  </label>
                </p>
              </ActionForm>
            </section>

            <section className="card p-5">
              <h2 className="mb-1 text-lg font-bold">Use a template</h2>
              {templates.ok && templates.data.length > 0 ? (
                <ActionForm action={applyTemplateAction} submitLabel="Add the template's shifts">
                  <input type="hidden" name="location_id" value={location.id} />
                  <input type="hidden" name="schedule_id" value={schedule.id} />
                  <p>
                    <label>
                      Template{' '}
                      <select name="template_id" required defaultValue="">
                        <option value="" disabled>
                          Choose a template
                        </option>
                        {templates.data.map((t) => (
                          <option key={t.id} value={t.id}>
                            {t.name}
                          </option>
                        ))}
                      </select>
                    </label>
                  </p>
                </ActionForm>
              ) : (
                <p>
                  No templates yet. <Link href="/app/admin/shift-templates">Make one</Link>.
                </p>
              )}
            </section>
          </div>
        </>
      )}
    </main>
  );
}

function Stat({ label, value, warn = false }: { label: string; value: number; warn?: boolean }) {
  return (
    <li className="card p-3">
      <span className={`block text-2xl font-bold tabular-nums ${warn ? 'text-warn' : ''}`}>
        {value}
      </span>
      <span className="text-xs font-semibold text-muted">{label}</span>
    </li>
  );
}

function weekTitle(dates: readonly string[]): string {
  const f = (d: string) =>
    new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric', timeZone: 'UTC' }).format(
      new Date(`${d}T12:00:00Z`),
    );
  const first = dates[0];
  const last = dates[dates.length - 1];
  return first && last ? `${f(first)} – ${f(last)}` : '';
}

/** Where the shift works: a space of the location, or the whole location (staffing areas). */
function SpacePicker({
  spaces,
  current,
  currentName,
}: {
  spaces: readonly { id: string; name: string }[];
  current: string | null;
  currentName?: string;
}) {
  if (spaces.length === 0) return null;
  const listed = !current || spaces.some((x) => x.id === current);
  return (
    <p>
      <label>
        Area{' '}
        <select name="space_id" defaultValue={current ?? ''}>
          <option value="">Whole location</option>
          {!listed && current ? (
            <option value={current}>{currentName ?? 'Archived space'}</option>
          ) : null}
          {spaces.map((x) => (
            <option key={x.id} value={x.id}>
              {x.name}
            </option>
          ))}
        </select>
      </label>
    </p>
  );
}
