import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ActionForm } from '@/experiences/admin/action-form';
import { hasPermission } from '@/experiences/admin/access';
import { disposeLostItemAction } from '@/experiences/admin/actions/lost-found';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { requireStaffArea } from '@/experiences/employee/access';
import {
  recordLostItemAction,
  returnLostItemAction,
  updateLostItemAction,
} from '@/experiences/employee/actions/lost-found';
import { currentTimeMs } from '@/experiences/employee/clock';
import { LostItemFields } from '@/experiences/employee/lost-item-fields';
import { chooseStaffPlace } from '@/experiences/employee/places';
import { LocationLinks } from '@/experiences/facility/ui';
import { OfflineFillForm } from '@/experiences/offline/offline-fill-form';
import { OfflineSetup } from '@/experiences/offline/offline-setup';
import { QueuePanel } from '@/experiences/offline/queue-panel';
import { getSessionContext } from '@/lib/auth';
import { Chip } from '@/experiences/ui/chip';
import {
  CATEGORIES,
  CATEGORY_LABELS,
  DISPOSAL_LABELS,
  MAX_CLOSING_NOTE,
  MAX_NAME,
  categoryLabel,
  closedLabel,
  disposalsFor,
  getHoldDays,
  getLostItemDetails,
  isPastHold,
  listHeldItems,
  searchPattern,
  type LostItemRow,
} from '@/domains/lost-found';
import { listSpaces } from '@/domains/resources';
import { buildHref, firstParam, parsePage } from '@/lib/paging';
import { formatInZone } from '@/lib/time';

export const metadata = { title: 'Lost and found | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/lost-found';
const DAY_MS = 24 * 60 * 60 * 1000;

export default async function LostFoundPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.lostFound) notFound();
  const { userId } = await getSessionContext();
  const sp = await searchParams;
  const choice = await chooseStaffPlace(orgId, 'lost_found', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You cannot see lost and found at any location.</p>;

  const { location, places, canEdit } = choice;
  const zone = location.timezone;
  const now = currentTimeMs();
  const q = firstParam(sp.q)?.slice(0, 100) ?? '';
  const category = CATEGORIES.find((c) => c === firstParam(sp.kind)) ?? null;
  const pastOnly = firstParam(sp.show) === 'past';
  const [holdDays, spaces, canAdmin] = await Promise.all([
    getHoldDays(orgId, location.id),
    listSpaces(orgId, location.id),
    hasPermission(orgId, location.id, 'lost_found', 'admin'),
  ]);
  if (!holdDays.ok) return <ErrorMessage message={holdDays.message} />;
  const held = await listHeldItems(
    orgId,
    location.id,
    {
      pattern: searchPattern(q),
      category,
      foundBefore: pastOnly ? new Date(now - holdDays.data * DAY_MS).toISOString() : null,
    },
    parsePage(sp.page),
  );
  // Who had collected an item that was reopened: admins of the module only, one checked call each.
  const reopened = new Map(
    canAdmin && held.ok
      ? await Promise.all(
          held.data.rows
            .filter((r) => r.reopened_count > 0)
            .map(async (r) => [r.id, await getLostItemDetails(r.id)] as const),
        )
      : [],
  );
  const allSpaces = spaces.ok ? spaces.data : [];
  const spaceName = new Map(allSpaces.map((s) => [s.id, s.name]));
  const openSpaces = allSpaces.filter((s) => s.archived_at === null);
  const filtered = q !== '' || category !== null || pastOnly;

  return (
    <main>
      <h1>Lost and found</h1>
      <OfflineSetup owner={userId} />
      <QueuePanel
        owner={userId}
        offlineText="Offline. New items will be logged when you're back online."
      />
      <LocationLinks places={places} currentId={location.id} path={PATH} />
      {firstParam(sp.saved) === '1' ? <p role="status">Item logged.</p> : null}

      {canEdit ? (
        <details className="card my-4 p-4" open={!filtered}>
          <summary className="text-lg font-bold">Log a found item</summary>
          {/* Kept on this phone when there is no connection. */}
          <OfflineFillForm
            action={recordLostItemAction}
            submitLabel="Log item"
            owner={userId}
            orgId={orgId}
            kind="lost_item"
            freshAfterQueue
          >
            <input type="hidden" name="location_id" value={location.id} />
            <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
            <LostItemFields spaces={openSpaces} />
            <details>
              <summary>Found earlier?</summary>
              <p>
                <label>
                  Found at <input name="found_at" type="datetime-local" />
                </label>
              </p>
              <p className="text-sm text-muted">Up to 30 days back. Leave blank for now.</p>
            </details>
            <p>Do not write down card numbers or what is on an ID.</p>
          </OfflineFillForm>
        </details>
      ) : null}

      <h2>Items we are keeping</h2>
      <p>Items are kept for {holdDays.data} days.</p>
      <form method="get" action={PATH}>
        <input type="hidden" name="location" value={location.id} />
        {pastOnly ? <input type="hidden" name="show" value="past" /> : null}
        <p>
          <label>
            Search <input name="q" type="search" defaultValue={q} maxLength={100} />
          </label>{' '}
          <label>
            Kind{' '}
            <select name="kind" defaultValue={category ?? ''}>
              <option value="">Any</option>
              {CATEGORIES.map((c) => (
                <option key={c} value={c}>
                  {CATEGORY_LABELS[c]}
                </option>
              ))}
            </select>
          </label>{' '}
          <button type="submit">Find</button>{' '}
          {filtered ? (
            <Link href={buildHref(PATH, { location: location.id })}>Show everything</Link>
          ) : null}
        </p>
      </form>
      {!held.ok ? <ErrorMessage message={held.message} /> : null}
      {held.ok && held.data.rows.length === 0 ? (
        <p>{filtered ? 'Nothing matches.' : 'Nothing is being kept.'}</p>
      ) : null}
      {held.ok && held.data.rows.length > 0 ? (
        <>
          <ul className="grid gap-3">
            {held.data.rows.map((item) => (
              <li key={item.id} className="card p-4">
                <HeldItem
                  item={item}
                  zone={zone}
                  spaceName={item.space_id ? (spaceName.get(item.space_id) ?? null) : null}
                  past={isPastHold(item.found_at, holdDays.data, now)}
                />
                <EarlierClosings details={reopened.get(item.id)} zone={zone} />
                {canEdit ? (
                  <details>
                    <summary>Hand it back</summary>
                    <ActionForm action={returnLostItemAction} submitLabel="Hand back">
                      <input type="hidden" name="item_id" value={item.id} />
                      <p>
                        <label>
                          Who collected it{' '}
                          <input
                            name="returned_to"
                            required
                            maxLength={MAX_NAME}
                            autoComplete="off"
                          />
                        </label>
                      </p>
                      <p>
                        <label>
                          How you know it is theirs (optional){' '}
                          <input name="note" maxLength={MAX_CLOSING_NOTE} autoComplete="off" />
                        </label>
                      </p>
                    </ActionForm>
                  </details>
                ) : null}
                {canEdit ? (
                  <details>
                    <summary>Change</summary>
                    <ActionForm action={updateLostItemAction} submitLabel="Save">
                      <input type="hidden" name="item_id" value={item.id} />
                      <LostItemFields
                        spaces={allSpaces.filter(
                          (s) => s.archived_at === null || s.id === item.space_id,
                        )}
                        item={item}
                      />
                    </ActionForm>
                  </details>
                ) : null}
                {canAdmin ? (
                  <details>
                    <summary>
                      {isPastHold(item.found_at, holdDays.data, now)
                        ? 'Give it away'
                        : 'Hand it to the police'}
                    </summary>
                    <ActionForm action={disposeLostItemAction} submitLabel="Close item">
                      <input type="hidden" name="item_id" value={item.id} />
                      <p>
                        <label>
                          What happened to it{' '}
                          <select name="disposal" required defaultValue="">
                            <option value="" disabled>
                              Choose one
                            </option>
                            {disposalsFor(isPastHold(item.found_at, holdDays.data, now)).map(
                              (d) => (
                                <option key={d} value={d}>
                                  {DISPOSAL_LABELS[d]}
                                </option>
                              ),
                            )}
                          </select>
                        </label>
                      </p>
                      <p>
                        <label>
                          Note (optional){' '}
                          <input name="note" maxLength={MAX_CLOSING_NOTE} autoComplete="off" />
                        </label>
                      </p>
                    </ActionForm>
                  </details>
                ) : null}
              </li>
            ))}
          </ul>
          <Pager
            path={PATH}
            page={held.data.page}
            total={held.data.total}
            pageSize={held.data.pageSize}
            params={{
              location: location.id,
              q: q || undefined,
              kind: category ?? undefined,
              show: pastOnly ? 'past' : undefined,
            }}
          />
        </>
      ) : null}
    </main>
  );
}

function EarlierClosings({
  details,
  zone,
}: {
  details: Awaited<ReturnType<typeof getLostItemDetails>> | undefined;
  zone: string;
}) {
  if (!details?.ok || !details.data || details.data.earlier.length === 0) return null;
  return (
    <ul className="text-sm">
      {details.data.earlier.map((c, i) => (
        <li key={i}>
          Closed before: {closedLabel(c)}
          {c.returned_to ? ` by ${c.returned_to}` : ''}
          {c.closed_at ? `, ${formatInZone(c.closed_at, zone)}` : ''}
          {c.closed_by_name ? `, recorded by ${c.closed_by_name}` : ''}
          {c.note ? ` (${c.note})` : ''}
        </li>
      ))}
    </ul>
  );
}

function HeldItem({
  item,
  zone,
  spaceName,
  past,
}: {
  item: LostItemRow;
  zone: string;
  spaceName: string | null;
  past: boolean;
}) {
  const where = [spaceName, item.found_place].filter(Boolean).join(', ');
  return (
    <>
      <p>
        <strong>{item.description}</strong>{' '}
        {past ? <Chip tone="warn">Kept long enough</Chip> : null}
      </p>
      <p className="text-sm text-muted">
        {categoryLabel(item.category)}. Found {formatInZone(item.found_at, zone)}
        {where ? `, ${where}` : ''}.{item.kept_at ? ` Kept at: ${item.kept_at}.` : ''}
      </p>
    </>
  );
}
