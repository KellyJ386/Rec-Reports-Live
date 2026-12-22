import Link from 'next/link';
import { notFound } from 'next/navigation';
import { Chip } from '@/experiences/ui/chip';
import { Icon } from '@/experiences/ui/icons';
import { loadAreaPlaces, loadAreaSpaces, requireAreaAdmin } from '@/experiences/areas/load';
import {
  areaSpaceIds,
  inArea,
  localDayRange,
  parentSpaceIds,
  shiftsOnDay,
} from '@/experiences/areas/logic';
import { guidParam } from '@/experiences/admin/page-params';
import { loadNames, loadScheduleLookups } from '@/experiences/schedule/lookups';
import { buildHref, firstParam } from '@/lib/paging';
import { addDays } from '@/lib/time';
import {
  formatDateLong,
  formatTimeSpan,
  kindLabel,
  listBookings,
  parseDateParam,
} from '@/domains/scheduling';
import { getSchedule, listScheduleShifts, todayIn, weekStartOf } from '@/domains/staffing';
import { listBoardTasks, priorityLabel, statusLabel } from '@/domains/workflows';
import { listAssignments } from '@/domains/checklists';
import { listFormTemplates } from '@/domains/forms';
import {
  assetStatusLabel,
  isOverdue,
  listAssets,
  listWorkOrders,
  workOrderStatusLabel,
} from '@/domains/maintenance';

export const metadata = { title: 'Area | Rec Reports' };

const PATH = '/app/admin/areas';
const DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

export default async function AreaPage({
  params,
  searchParams,
}: {
  params: Promise<{ spaceId: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access, allowed } = await requireAreaAdmin();
  if (!allowed) notFound();
  const spaceId = guidParam((await params).spaceId);
  const sp = await searchParams;
  const places = await loadAreaPlaces(orgId);
  const location = places.find((l) => l.id === firstParam(sp.location));
  if (!spaceId || !location) notFound();
  const spaces = await loadAreaSpaces(orgId, location.id);
  const space = spaces.find((s) => s.id === spaceId);
  if (!space) notFound();

  const zone = location.timezone;
  const today = todayIn(zone);
  const date = parseDateParam(firstParam(sp.date)) ?? today;
  const day = localDayRange(date, zone);
  if (!day) notFound();
  const ids = areaSpaceIds(space.id, spaces);
  const above = parentSpaceIds(space.id, spaces);
  const spaceName = new Map(spaces.map((s) => [s.id, s.name]));
  const parent = above[0] ? spaces.find((s) => s.id === above[0]) : undefined;
  const parts = spaces.filter((s) => s.parent_space_id === space.id);
  const here = (extra: Record<string, string | undefined> = {}) =>
    buildHref(`${PATH}/${space.id}`, { location: location.id, date, ...extra });

  const [bookingsRes, assetsRes] = await Promise.all([
    access.canFacility ? listBookings(orgId, location.id, day) : null,
    access.canEquipment || access.canMaintenance ? listAssets(orgId, location.id) : null,
  ]);
  // A booking of a parent space holds this one too (ADR-0006), so it shows here.
  const bookings = bookingsRes?.ok
    ? bookingsRes.data.filter(
        (b) => b.space_id && (ids.includes(b.space_id) || above.includes(b.space_id)),
      )
    : null;
  const assets = assetsRes?.ok ? inArea(assetsRes.data, ids) : null;
  const assetName = new Map((assets ?? []).map((a) => [a.id, a.name]));

  const [shiftsBlock, tasksRes, checklistsBlock, ordersRes] = await Promise.all([
    access.canSchedule ? loadShifts(orgId, location.id, date, day, [...ids, ...above]) : null,
    access.canTasks
      ? listBoardTasks(
          orgId,
          {
            locationId: location.id,
            status: 'active',
            assignee: { kind: 'any' },
            jobTitleId: null,
            overdue: false,
            spaceIds: ids,
          },
          1,
        )
      : null,
    access.canChecklists ? loadChecklists(orgId, location.id, ids) : null,
    access.canMaintenance
      ? listWorkOrders(orgId, { locationId: location.id, working: true })
      : null,
  ]);
  const orders = ordersRes?.ok
    ? inArea(
        ordersRes.data,
        ids,
        (assets ?? []).map((a) => a.id),
      )
    : null;
  const tasks = tasksRes?.ok ? tasksRes.data : null;

  return (
    <main className="max-w-5xl">
      <p className="mb-1 text-xs font-bold uppercase tracking-wider text-muted">
        <Link href={buildHref(PATH, { location: location.id })}>Areas</Link> · {location.name}
      </p>
      <h1 className="mb-1 text-2xl font-bold tracking-tight">{space.name}</h1>
      <p className="mt-0 text-sm text-muted">
        {parent ? (
          <>
            Part of{' '}
            <Link href={buildHref(`${PATH}/${parent.id}`, { location: location.id, date })}>
              {parent.name}
            </Link>
            .{' '}
          </>
        ) : null}
        {parts.length > 0 ? (
          <>
            Parts:{' '}
            {parts.map((c, i) => (
              <span key={c.id}>
                {i > 0 ? ', ' : ''}
                <Link href={buildHref(`${PATH}/${c.id}`, { location: location.id, date })}>
                  {c.name}
                </Link>
              </span>
            ))}
            .
          </>
        ) : null}
      </p>

      <div className="mb-4 flex flex-wrap items-center gap-2">
        <div className="flex items-center rounded-full border border-line bg-surface">
          <Link
            href={here({ date: addDays(date, -1) ?? date })}
            className="grid size-10 place-items-center rounded-full text-ink no-underline hover:bg-surface-2"
          >
            <Icon name="chevronLeft" />
            <span className="sr-only">Day before</span>
          </Link>
          <span className="px-2 text-sm font-semibold">{formatDateLong(date)}</span>
          <Link
            href={here({ date: addDays(date, 1) ?? date })}
            className="grid size-10 place-items-center rounded-full text-ink no-underline hover:bg-surface-2"
          >
            <Icon name="chevronRight" />
            <span className="sr-only">Day after</span>
          </Link>
        </div>
        {date !== today ? (
          <Link
            href={here({ date: undefined })}
            className="btn btn-secondary min-h-10 px-3 text-sm"
          >
            Today
          </Link>
        ) : null}
        {access.canFacility ? (
          <Link
            href={buildHref('/app/facility/book', { location: location.id, space: space.id, date })}
            className="btn btn-primary min-h-10 px-3 text-sm"
          >
            Book this space
          </Link>
        ) : null}
        {access.canTasks ? (
          <Link
            href={buildHref('/app/tasks/new', { location: location.id })}
            className="btn btn-secondary min-h-10 px-3 text-sm"
          >
            Add a task
          </Link>
        ) : null}
        {access.canSpaces ? (
          <Link
            href={`/app/admin/locations/${location.id}/spaces/${space.id}`}
            className="btn btn-secondary min-h-10 px-3 text-sm"
          >
            Edit this space
          </Link>
        ) : null}
      </div>

      <div className="grid gap-4 lg:grid-cols-2">
        {bookings ? (
          <Section
            title="Bookings"
            count={bookings.length}
            more={{
              href: buildHref('/app/facility', { location: location.id, date }),
              label: 'Day view',
            }}
          >
            {bookings.length === 0 ? (
              <Empty>Nothing booked here on this day.</Empty>
            ) : (
              <ul className="m-0 list-none space-y-2 p-0">
                {bookings.map((b) => (
                  <li key={b.id}>
                    <Link href={`/app/facility/bookings/${b.id}`} className="font-semibold">
                      {formatTimeSpan(b.start_at, b.end_at, zone)} {b.title}
                    </Link>{' '}
                    <span className="text-sm text-muted">
                      {kindLabel(b.kind)}
                      {b.space_id && b.space_id !== space.id
                        ? ` · ${spaceName.get(b.space_id) ?? ''}`
                        : ''}
                    </span>{' '}
                    {b.source === 'imported' ? <Chip>Imported</Chip> : null}
                  </li>
                ))}
              </ul>
            )}
          </Section>
        ) : null}

        {shiftsBlock ? (
          <Section
            title="Working today"
            count={shiftsBlock.here.length}
            more={{
              href: buildHref('/app/admin/schedule', {
                location: location.id,
                week: shiftsBlock.week,
              }),
              label: 'Week board',
            }}
          >
            {!shiftsBlock.published ? (
              <Empty>This week has no published schedule.</Empty>
            ) : (
              <>
                <ShiftList
                  shifts={shiftsBlock.here}
                  zone={zone}
                  names={shiftsBlock.names}
                  positions={shiftsBlock.positions}
                  spaceName={spaceName}
                  rootId={space.id}
                  empty="Nobody is on shift in this area on this day."
                />
                {shiftsBlock.anywhere.length > 0 ? (
                  <>
                    <h3 className="mb-1 mt-3 text-sm font-semibold text-muted">
                      Whole location ({shiftsBlock.anywhere.length})
                    </h3>
                    <ShiftList
                      shifts={shiftsBlock.anywhere}
                      zone={zone}
                      names={shiftsBlock.names}
                      positions={shiftsBlock.positions}
                      spaceName={spaceName}
                      rootId={space.id}
                      empty=""
                    />
                  </>
                ) : null}
              </>
            )}
          </Section>
        ) : null}

        {tasks ? (
          <Section
            title="Open tasks"
            count={tasks.total}
            more={{
              href: buildHref('/app/admin/tasks', { location: location.id }),
              label: 'All tasks',
            }}
          >
            {tasks.rows.length === 0 ? (
              <Empty>No open tasks for this space.</Empty>
            ) : (
              <ul className="m-0 list-none space-y-2 p-0">
                {tasks.rows.map((t) => (
                  <li key={t.id}>
                    <Link href={`/app/tasks/${t.id}`} className="font-semibold">
                      {t.title}
                    </Link>{' '}
                    <span className="text-sm text-muted">
                      {statusLabel(t.status)} · {priorityLabel(t.priority)}
                      {t.due_at ? ` · due ${formatTimeSpan(t.due_at, t.due_at, zone)}` : ''}
                    </span>
                  </li>
                ))}
              </ul>
            )}
          </Section>
        ) : null}

        {checklistsBlock ? (
          <Section
            title="Checklists"
            count={checklistsBlock.rows.length}
            more={{
              href: buildHref('/app/admin/checklists', { location: location.id }),
              label: 'Checklist schedule',
            }}
          >
            {checklistsBlock.rows.length === 0 ? (
              <Empty>No checklists are scheduled for this space.</Empty>
            ) : (
              <ul className="m-0 list-none space-y-2 p-0">
                {checklistsBlock.rows.map((a) => (
                  <li key={a.id}>
                    <span className="font-semibold">
                      {checklistsBlock.names.get(a.template_id) ?? 'A checklist'}
                    </span>{' '}
                    <span className="text-sm text-muted">
                      {a.days_of_week.map((d) => DAYS[d] ?? '').join(', ')} by{' '}
                      {a.due_time.slice(0, 5)}
                      {a.space_id !== space.id ? ` · ${spaceName.get(a.space_id ?? '') ?? ''}` : ''}
                    </span>
                  </li>
                ))}
              </ul>
            )}
          </Section>
        ) : null}

        {orders ? (
          <Section
            title="Work orders"
            count={orders.length}
            more={{
              href: buildHref('/app/admin/maintenance', { tab: 'orders' }),
              label: 'All work orders',
            }}
          >
            {orders.length === 0 ? (
              <Empty>No open work orders here.</Empty>
            ) : (
              <ul className="m-0 list-none space-y-2 p-0">
                {orders.map((w) => (
                  <li key={w.id}>
                    <Link href={`/app/admin/maintenance/orders/${w.id}`} className="font-semibold">
                      {w.title}
                    </Link>{' '}
                    <span className="text-sm text-muted">
                      {workOrderStatusLabel(w.status)}
                      {w.asset_id ? ` · ${assetName.get(w.asset_id) ?? ''}` : ''}
                    </span>{' '}
                    {isOverdue(w, today) ? <Chip tone="danger">Overdue</Chip> : null}
                  </li>
                ))}
              </ul>
            )}
          </Section>
        ) : null}

        {assets && access.canEquipment ? (
          <Section
            title="Equipment"
            count={assets.length}
            more={{
              href: buildHref('/app/admin/equipment', { location: location.id, space: space.id }),
              label: 'All equipment',
            }}
          >
            {assets.length === 0 ? (
              <Empty>No equipment is listed in this space.</Empty>
            ) : (
              <ul className="m-0 list-none space-y-2 p-0">
                {assets.map((a) => (
                  <li key={a.id}>
                    <Link href={`/app/admin/equipment/${a.id}`} className="font-semibold">
                      {a.name}
                    </Link>{' '}
                    {a.status === 'in_service' ? null : (
                      <Chip tone="warn">{assetStatusLabel(a.status)}</Chip>
                    )}
                  </li>
                ))}
              </ul>
            )}
          </Section>
        ) : null}
      </div>
    </main>
  );
}

function Section({
  title,
  count,
  more,
  children,
}: {
  title: string;
  count: number;
  more: { href: string; label: string };
  children: React.ReactNode;
}) {
  return (
    <section className="card m-0 p-4">
      <div className="mb-2 flex items-center justify-between gap-2">
        <h2 className="m-0 text-lg">
          {title} <span className="text-muted">({count})</span>
        </h2>
        <Link href={more.href} className="text-sm">
          {more.label}
        </Link>
      </div>
      {children}
    </section>
  );
}

function ShiftList({
  shifts,
  zone,
  names,
  positions,
  spaceName,
  rootId,
  empty,
}: {
  shifts: readonly {
    id: string;
    starts_at: string;
    ends_at: string;
    assigned_person_id: string | null;
    position_id: string;
    space_id: string | null;
  }[];
  zone: string;
  names: Record<string, string>;
  positions: ReadonlyMap<string, string>;
  spaceName: ReadonlyMap<string, string>;
  rootId: string;
  empty: string;
}) {
  if (shifts.length === 0) return empty ? <Empty>{empty}</Empty> : null;
  return (
    <ul className="m-0 list-none space-y-2 p-0">
      {shifts.map((s) => (
        <li key={s.id}>
          <span className="font-semibold">{formatTimeSpan(s.starts_at, s.ends_at, zone)}</span>{' '}
          {s.assigned_person_id ? (
            (names[s.assigned_person_id] ?? 'Someone')
          ) : (
            <Chip tone="warn">Open</Chip>
          )}{' '}
          <span className="text-sm text-muted">
            {positions.get(s.position_id) ?? ''}
            {s.space_id && s.space_id !== rootId ? ` · ${spaceName.get(s.space_id) ?? ''}` : ''}
          </span>
        </li>
      ))}
    </ul>
  );
}

function Empty({ children }: { children: React.ReactNode }) {
  return <p className="m-0 text-sm text-muted">{children}</p>;
}

async function loadShifts(
  orgId: string,
  locationId: string,
  date: string,
  day: { start: string; end: string },
  areaIds: string[],
) {
  const lookups = await loadScheduleLookups(orgId);
  const week = weekStartOf(date, lookups.weekStartsOn) ?? date;
  // A shift that starts late the night before can still be running: look at last week too
  // when the day is the first of the week.
  const weeks = week === date ? [addDays(week, -7) ?? week, week] : [week];
  const schedules = await Promise.all(weeks.map((w) => getSchedule(orgId, locationId, w)));
  const ids = schedules.flatMap((r) =>
    r.ok && r.data && r.data.status === 'published' ? [r.data.id] : [],
  );
  const lists = await Promise.all(ids.map((id) => listScheduleShifts(orgId, id)));
  const shifts = shiftsOnDay(
    lists.flatMap((l) => (l.ok ? l.data : [])),
    day,
  );
  const names = await loadNames(
    orgId,
    shifts.map((s) => s.assigned_person_id),
  );
  // In the area: a shift of this space, a part of it, or a space it is part of. A shift with no space works anywhere
  // at the location; a shift of another space is left out.
  const here = shifts.filter((s) => s.space_id !== null && areaIds.includes(s.space_id));
  const anywhere = shifts.filter((s) => s.space_id === null);
  return { week, here, anywhere, names, positions: lookups.positions, published: ids.length > 0 };
}

async function loadChecklists(orgId: string, locationId: string, spaceIds: string[]) {
  const [assignments, forms] = await Promise.all([
    listAssignments(orgId, locationId),
    listFormTemplates(orgId, { kind: 'checklist', locationId, includeArchived: true }),
  ]);
  return {
    rows: assignments.ok ? inArea(assignments.data, spaceIds) : [],
    names: new Map(forms.ok ? forms.data.map((f) => [f.id, f.name]) : []),
  };
}
