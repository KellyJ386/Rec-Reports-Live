import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import { reopenLostItemAction, setHoldDaysAction } from '@/experiences/admin/actions/lost-found';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { ModuleConsole } from '@/experiences/admin/module-console';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import {
  MAX_HOLD_DAYS,
  categoryLabel,
  closedLabel,
  getHoldDays,
  getLostItemDetails,
  listClosedItems,
} from '@/domains/lost-found';
import { firstParam, parsePage } from '@/lib/paging';
import { formatInZone } from '@/lib/time';

export const metadata = { title: 'Lost and found | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/lost-found';

export default async function AdminLostFoundPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canLostFound');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'lost_found', 'admin', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage lost and found at any location.</p>;
  const { location, places } = choice;
  const [holdDays, closed] = await Promise.all([
    getHoldDays(orgId, location.id),
    listClosedItems(orgId, location.id, parsePage(sp.page)),
  ]);
  // Who collected an item has no column grant: one checked call per row on this page.
  const details = new Map(
    closed.ok
      ? await Promise.all(
          closed.data.rows.map(async (r) => [r.id, await getLostItemDetails(r.id)] as const),
        )
      : [],
  );

  return (
    <main>
      <ModuleConsole name="lostFound" />
      <LocationLinks places={places} currentId={location.id} path={PATH} />
      <h2>Holding time</h2>
      {holdDays.ok ? (
        <ActionForm action={setHoldDaysAction} submitLabel="Save">
          <input type="hidden" name="location_id" value={location.id} />
          <p>
            <label>
              Keep found items for{' '}
              <input
                name="hold_days"
                type="number"
                min={1}
                max={MAX_HOLD_DAYS}
                required
                defaultValue={holdDays.data}
              />{' '}
              days
            </label>
          </p>
          <p>
            Nothing can be given away before that. Check your local rules for the shortest time.
          </p>
        </ActionForm>
      ) : (
        <ErrorMessage message={holdDays.message} />
      )}

      <h2>Closed items</h2>
      {!closed.ok ? <ErrorMessage message={closed.message} /> : null}
      {closed.ok && closed.data.rows.length === 0 ? <p>No item has been closed yet.</p> : null}
      {closed.ok && closed.data.rows.length > 0 ? (
        <>
          <table>
            <thead>
              <tr>
                <th scope="col">Item</th>
                <th scope="col">Found</th>
                <th scope="col">What happened</th>
                <th scope="col">Who</th>
                <th scope="col">Undo</th>
              </tr>
            </thead>
            <tbody>
              {closed.data.rows.map((item) => {
                const d = details.get(item.id);
                const more = d?.ok ? d.data : null;
                return (
                  <tr key={item.id}>
                    <td>
                      {item.description} ({categoryLabel(item.category)})
                    </td>
                    <td>
                      {formatInZone(item.found_at, location.timezone)}
                      {more?.recorded_by_name ? `, logged by ${more.recorded_by_name}` : ''}
                    </td>
                    <td>
                      {closedLabel(item)}
                      {item.closed_at ? ` ${formatInZone(item.closed_at, location.timezone)}` : ''}
                      {more?.closed_by_name ? ` by ${more.closed_by_name}` : ''}
                    </td>
                    <td>
                      {more?.returned_to ?? ''}
                      {more?.closing_note ? ` (${more.closing_note})` : ''}
                      {(more?.earlier ?? []).map((c, i) => (
                        <p key={i} className="text-sm text-muted">
                          Before that: {closedLabel(c)}
                          {c.returned_to ? ` by ${c.returned_to}` : ''}
                          {c.closed_at ? `, ${formatInZone(c.closed_at, location.timezone)}` : ''}
                          {c.closed_by_name ? `, recorded by ${c.closed_by_name}` : ''}
                          {c.note ? ` (${c.note})` : ''}
                        </p>
                      ))}
                    </td>
                    <td>
                      <ConfirmAction
                        action={reopenLostItemAction}
                        label="Reopen"
                        question="Yes, we still have this item"
                        fields={{ item_id: item.id }}
                      />
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
          <Pager
            path={PATH}
            page={closed.data.page}
            total={closed.data.total}
            pageSize={closed.data.pageSize}
            params={{ location: location.id }}
          />
        </>
      ) : null}
    </main>
  );
}
