import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { z } from 'zod';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import {
  acceptRequestAction,
  archivePlanAction,
  createWorkOrderAction,
  declineRequestAction,
  savePlanAction,
} from '@/experiences/admin/actions/maintenance';
import { ArchivedMark, ErrorMessage } from '@/experiences/admin/ui';
import { currentTimeMs } from '@/experiences/employee/clock';
import { LocationLinks, SpaceSelect } from '@/experiences/facility/ui';
import { loadLookups, pickableAssets } from '@/experiences/maintenance/lookups';
import { choosePlace } from '@/experiences/maintenance/places';
import { AssetSelect, PersonSelect, PrioritySelect } from '@/experiences/maintenance/ui';
import {
  INTERVAL_UNIT_OPTIONS,
  clipText,
  describeInterval,
  formatDateOnly,
  isOverdue,
  listPlans,
  listRequests,
  listWorkOrders,
  localDate,
  priorityLabel,
  requestStatusLabel,
  sourceLabel,
  urgencyLabel,
  workOrderStatusLabel,
  type PlanRow,
  type RequestRow,
  type WorkOrderRow,
} from '@/domains/maintenance';
import { formatInZone } from '@/lib/time';
import { buildHref, firstParam } from '@/lib/paging';
import type { Lookups } from '@/experiences/maintenance/lookups';

export const metadata = { title: 'Maintenance | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/maintenance';
const TABS = ['requests', 'orders', 'plans'] as const;
type Tab = (typeof TABS)[number];
const STATUS_FILTERS = ['working', 'all', 'open', 'in_progress', 'on_hold', 'done', 'cancelled'];

export default async function AdminMaintenancePage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canMaintenance');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'maintenance', 'admin', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage maintenance at any location.</p>;
  const { location, places } = choice;
  const tabParam = firstParam(sp.tab);
  const tab: Tab = (TABS as readonly string[]).includes(tabParam ?? '')
    ? (tabParam as Tab)
    : 'requests';
  const lookups = await loadLookups(orgId, location.id, { people: true });
  const tabLink = (t: Tab, label: string) =>
    t === tab ? (
      <strong>{label}</strong>
    ) : (
      <Link href={buildHref(PATH, { location: location.id, tab: t })}>{label}</Link>
    );
  return (
    <main>
      <ModuleConsole name="maintenance" />
      <LocationLinks places={places} currentId={location.id} path={PATH} params={{ tab }} />
      <p>
        {tabLink('requests', 'Problem reports')} | {tabLink('orders', 'Work orders')} |{' '}
        {tabLink('plans', 'Preventive plans')} |{' '}
        <Link href={buildHref('/app/admin/equipment', { location: location.id })}>Equipment</Link>
      </p>
      {tab === 'requests' ? (
        <RequestsTab
          orgId={orgId}
          locationId={location.id}
          zone={location.timezone}
          lookups={lookups}
          all={firstParam(sp.show) === 'all'}
        />
      ) : null}
      {tab === 'orders' ? (
        <OrdersTab
          orgId={orgId}
          locationId={location.id}
          zone={location.timezone}
          lookups={lookups}
          sp={sp}
        />
      ) : null}
      {tab === 'plans' ? (
        <PlansTab orgId={orgId} locationId={location.id} lookups={lookups} />
      ) : null}
    </main>
  );
}

// ---- problem reports ----

async function RequestsTab({
  orgId,
  locationId,
  zone,
  lookups,
  all,
}: {
  orgId: string;
  locationId: string;
  zone: string;
  lookups: Lookups;
  all: boolean;
}) {
  const res = await listRequests(orgId, { locationId, ...(all ? {} : { status: 'new' }) });
  if (!res.ok) return <ErrorMessage message={res.message} />;
  // Urgent first, then oldest first: the queue is worked from the top.
  const rank = { urgent: 0, normal: 1, low: 2 } as Record<string, number>;
  const rows = [...res.data].sort(
    (a, b) =>
      (a.status === 'new' ? 0 : 1) - (b.status === 'new' ? 0 : 1) ||
      (rank[a.urgency] ?? 1) - (rank[b.urgency] ?? 1) ||
      a.created_at.localeCompare(b.created_at),
  );
  return (
    <section>
      <h2>{all ? 'All problem reports' : 'Problem reports waiting'}</h2>
      <p>
        {all ? (
          <Link href={buildHref(PATH, { location: locationId, tab: 'requests' })}>
            Show only the ones waiting
          </Link>
        ) : (
          <Link href={buildHref(PATH, { location: locationId, tab: 'requests', show: 'all' })}>
            Show the ones already handled too
          </Link>
        )}
      </p>
      {rows.length === 0 ? <p>{all ? 'No problem reports yet.' : 'Nothing is waiting.'}</p> : null}
      <ul>
        {rows.map((r) => (
          <RequestItem key={r.id} r={r} zone={zone} lookups={lookups} />
        ))}
      </ul>
      <p>Times are in the time zone of this location ({zone}).</p>
    </section>
  );
}

function RequestItem({ r, zone, lookups }: { r: RequestRow; zone: string; lookups: Lookups }) {
  const where = [
    r.space_id ? lookups.spaceName.get(r.space_id) : null,
    r.asset_id ? lookups.assetName.get(r.asset_id) : null,
  ].filter((v): v is string => Boolean(v));
  return (
    <li>
      <p>
        <strong>{urgencyLabel(r.urgency)}</strong>. {requestStatusLabel(r.status)}.{' '}
        {formatInZone(r.created_at, zone)}
        {where.length > 0 ? `. ${where.join(', ')}` : ''}.
        <br />
        {r.summary}
        {r.status === 'declined' && r.decline_reason ? (
          <>
            <br />
            Declined: {r.decline_reason}
          </>
        ) : null}
        {r.status === 'accepted' && r.work_order_id ? (
          <>
            <br />
            <Link href={`${PATH}/orders/${r.work_order_id}`}>See the work order</Link>
          </>
        ) : null}
      </p>
      {r.status === 'new' ? (
        <>
          <details>
            <summary className="btn btn-primary">Accept into a work order</summary>
            <ActionForm action={acceptRequestAction} submitLabel="Make the work order">
              <input type="hidden" name="request_id" value={r.id} />
              <p>
                <label>
                  Title{' '}
                  <input
                    name="title"
                    required
                    maxLength={200}
                    size={40}
                    defaultValue={clipText(r.summary, 80)}
                  />
                </label>
              </p>
              <p>
                <label>
                  Owner <PersonSelect people={lookups.people} name="assigned_person_id" />
                </label>
              </p>
              <p>
                <label>
                  Priority{' '}
                  <PrioritySelect blankLabel={`Same as urgency (${urgencyLabel(r.urgency)})`} />
                </label>
              </p>
              <p>
                <label>
                  Due <input type="date" name="due_on" />
                </label>
              </p>
            </ActionForm>
          </details>
          <details>
            <summary className="btn">Decline</summary>
            <ActionForm action={declineRequestAction} submitLabel="Decline">
              <input type="hidden" name="request_id" value={r.id} />
              <p>
                <label>
                  Why (the person who reported it will read this){' '}
                  <input name="reason" required maxLength={500} size={40} />
                </label>
              </p>
            </ActionForm>
          </details>
        </>
      ) : null}
    </li>
  );
}

// ---- work orders ----

async function OrdersTab({
  orgId,
  locationId,
  zone,
  lookups,
  sp,
}: {
  orgId: string;
  locationId: string;
  zone: string;
  lookups: Lookups;
  sp: Record<string, string | string[] | undefined>;
}) {
  const statusParam = firstParam(sp.status) ?? 'working';
  const status = STATUS_FILTERS.includes(statusParam) ? statusParam : 'working';
  const owner = z.guid().safeParse(firstParam(sp.owner));
  const overdue = firstParam(sp.overdue) === '1';
  const today = localDate(currentTimeMs(), zone);
  const res = await listWorkOrders(orgId, {
    locationId,
    ...(status === 'working' ? { working: true } : status === 'all' ? {} : { status }),
    ...(owner.success ? { assignedPersonId: owner.data } : {}),
    ...(overdue ? { working: true, dueBefore: today } : {}),
  });
  if (!res.ok) return <ErrorMessage message={res.message} />;
  const base = { location: locationId, tab: 'orders' };
  return (
    <section>
      <h2>Work orders</h2>
      <form method="get" action={PATH}>
        <input type="hidden" name="location" value={locationId} />
        <input type="hidden" name="tab" value="orders" />
        <p>
          <label>
            Status{' '}
            <select name="status" defaultValue={status}>
              <option value="working">Not finished</option>
              <option value="all">All</option>
              <option value="open">Open</option>
              <option value="in_progress">In progress</option>
              <option value="on_hold">On hold</option>
              <option value="done">Done</option>
              <option value="cancelled">Cancelled</option>
            </select>
          </label>{' '}
          <label>
            Owner{' '}
            <select name="owner" defaultValue={owner.success ? owner.data : ''}>
              <option value="">Anyone</option>
              {lookups.people.map((p) => (
                <option key={p.id} value={p.id}>
                  {p.name}
                </option>
              ))}
            </select>
          </label>{' '}
          <label>
            <input type="checkbox" name="overdue" value="1" defaultChecked={overdue} /> Overdue only
          </label>{' '}
          <button type="submit">Show</button> <Link href={buildHref(PATH, base)}>Clear</Link>
        </p>
      </form>
      {res.data.length === 0 ? <p>No work orders match.</p> : null}
      <ul>
        {res.data.map((o) => (
          <OrderItem key={o.id} o={o} lookups={lookups} today={today} />
        ))}
      </ul>

      <h3>Make a work order</h3>
      <ActionForm action={createWorkOrderAction} submitLabel="Make the work order">
        <input type="hidden" name="location_id" value={locationId} />
        <p>
          <label>
            Title <input name="title" required maxLength={200} size={40} />
          </label>
        </p>
        <p>
          <label>
            Details (optional)
            <br />
            <textarea name="description" rows={3} maxLength={2000} />
          </label>
        </p>
        <p>
          <label>
            Priority <PrioritySelect />
          </label>
        </p>
        <p>
          <label>
            Equipment <AssetSelect assets={pickableAssets(lookups.assets)} />
          </label>
        </p>
        <p>
          <label>
            Where{' '}
            <SpaceSelect
              spaces={lookups.spaces.filter((s) => s.archived_at === null)}
              required={false}
            />
          </label>
        </p>
        <p>
          <label>
            Owner <PersonSelect people={lookups.people} name="assigned_person_id" />
          </label>
        </p>
        <p>
          <label>
            Due <input type="date" name="due_on" />
          </label>
        </p>
      </ActionForm>
    </section>
  );
}

function OrderItem({ o, lookups, today }: { o: WorkOrderRow; lookups: Lookups; today: string }) {
  const late = isOverdue(o, today);
  return (
    <li>
      <Link href={`${PATH}/orders/${o.id}`}>{o.title}</Link>
      <br />
      {workOrderStatusLabel(o.status)}. {priorityLabel(o.priority)} priority.{' '}
      {o.assigned_person_id
        ? `Owner: ${lookups.personName.get(o.assigned_person_id) ?? 'a team member'}.`
        : 'No owner yet.'}{' '}
      {o.due_on ? `Due ${formatDateOnly(o.due_on)}${late ? ' (overdue)' : ''}.` : 'No due date.'}
      {o.asset_id ? ` ${lookups.assetName.get(o.asset_id) ?? 'An asset'}.` : ''} From{' '}
      {sourceLabel(o.source).toLowerCase()}.
    </li>
  );
}

// ---- preventive plans ----

async function PlansTab({
  orgId,
  locationId,
  lookups,
}: {
  orgId: string;
  locationId: string;
  lookups: Lookups;
}) {
  const res = await listPlans(orgId, locationId, true);
  if (!res.ok) return <ErrorMessage message={res.message} />;
  const assets = pickableAssets(lookups.assets);
  return (
    <section>
      <h2>Preventive plans</h2>
      <p>
        A plan opens a work order for an asset every so often. The check runs every hour; a missed
        date does not pile up, the next one is the first date after today.
      </p>
      {res.data.length === 0 ? <p>No plans yet.</p> : null}
      <ul>
        {res.data.map((p) => (
          <li key={p.id}>
            <p>
              {p.title}: {lookups.assetName.get(p.asset_id) ?? 'An asset'}.{' '}
              {describeInterval(p.interval_count, p.interval_unit)}. Next due{' '}
              {formatDateOnly(p.next_due_on)}.{' '}
              {p.default_assignee_person_id
                ? `Owner: ${lookups.personName.get(p.default_assignee_person_id) ?? 'a team member'}.`
                : 'No default owner.'}
              <ArchivedMark archivedAt={p.archived_at} />
            </p>
            {p.archived_at ? null : (
              <details>
                <summary>Change</summary>
                <PlanForm plan={p} lookups={lookups} assets={assets} locationId={locationId} />
              </details>
            )}
            <ActionForm
              action={archivePlanAction}
              submitLabel={p.archived_at ? 'Restore' : 'Archive'}
            >
              <input type="hidden" name="location_id" value={locationId} />
              <input type="hidden" name="plan_id" value={p.id} />
              <input type="hidden" name="archived" value={p.archived_at ? 'no' : 'yes'} />
            </ActionForm>
          </li>
        ))}
      </ul>
      <h3>Add a plan</h3>
      {assets.length === 0 ? (
        <p>
          This location has no assets yet.{' '}
          <Link href={buildHref('/app/admin/equipment', { location: locationId })}>Add one</Link>{' '}
          first.
        </p>
      ) : (
        <PlanForm plan={null} lookups={lookups} assets={assets} locationId={locationId} />
      )}
    </section>
  );
}

function PlanForm({
  plan,
  lookups,
  assets,
  locationId,
}: {
  plan: PlanRow | null;
  lookups: Lookups;
  assets: ReturnType<typeof pickableAssets>;
  locationId: string;
}) {
  return (
    <ActionForm action={savePlanAction} submitLabel={plan ? 'Save' : 'Add'}>
      {plan ? <input type="hidden" name="plan_id" value={plan.id} /> : null}
      <input type="hidden" name="location_id" value={locationId} />
      {plan ? (
        <input type="hidden" name="asset_id" value={plan.asset_id} />
      ) : (
        <p>
          <label>
            Asset{' '}
            <select name="asset_id" required defaultValue="">
              <option value="" disabled>
                Choose one
              </option>
              {assets.map((a) => (
                <option key={a.id} value={a.id}>
                  {lookups.assetName.get(a.id) ?? a.name}
                </option>
              ))}
            </select>
          </label>
        </p>
      )}
      <p>
        <label>
          Title{' '}
          <input name="title" required maxLength={200} size={40} defaultValue={plan?.title ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Every{' '}
          <input
            name="interval_count"
            type="text"
            inputMode="numeric"
            pattern="[0-9]*"
            required
            maxLength={3}
            size={4}
            defaultValue={String(plan?.interval_count ?? 1)}
          />
        </label>{' '}
        <select
          name="interval_unit"
          defaultValue={plan?.interval_unit ?? 'month'}
          aria-label="Unit"
        >
          {INTERVAL_UNIT_OPTIONS.map((u) => (
            <option key={u.value} value={u.value}>
              {u.label}
            </option>
          ))}
        </select>
      </p>
      <p>
        <label>
          Next due{' '}
          <input type="date" name="next_due_on" required defaultValue={plan?.next_due_on ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Default owner{' '}
          <PersonSelect
            people={lookups.people}
            name="default_assignee_person_id"
            value={plan?.default_assignee_person_id}
          />
        </label>
      </p>
      <p>
        <label>
          Priority <PrioritySelect value={plan?.priority ?? 'normal'} />
        </label>
      </p>
    </ActionForm>
  );
}
