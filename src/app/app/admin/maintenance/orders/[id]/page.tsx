import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import {
  cancelWorkOrderAction,
  updateWorkOrderAction,
} from '@/experiences/admin/actions/maintenance';
import { guidParam } from '@/experiences/admin/page-params';
import { ErrorMessage } from '@/experiences/admin/ui';
import { getLocationMap } from '@/experiences/employee/access';
import { WorkOrderHistory, WorkOrderNoteForm } from '@/experiences/maintenance/history';
import { loadLookups } from '@/experiences/maintenance/lookups';
import { WorkOrderPhotos } from '@/experiences/maintenance/work-order-photos';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { PersonSelect, PrioritySelect, StatusSelect } from '@/experiences/maintenance/ui';
import { buildHref } from '@/lib/paging';
import {
  formatDateOnly,
  getWorkOrder,
  listWorkOrderUpdates,
  sourceLabel,
  workOrderStatusLabel,
} from '@/domains/maintenance';

export const metadata = { title: 'Work order | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function AdminWorkOrderPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const id = guidParam((await params).id);
  const made = (await searchParams).made === '1';
  const { orgId } = await requireAdminArea('canMaintenance');
  const wo = await getWorkOrder(orgId, id);
  if (!wo.ok) return <ErrorMessage message={wo.message} />;
  if (!wo.data) notFound();
  const order = wo.data;
  const [updates, locations, lookups] = await Promise.all([
    listWorkOrderUpdates(orgId, id),
    getLocationMap(orgId),
    loadLookups(orgId, order.location_id, { people: true }),
  ]);
  const place = locations.get(order.location_id);
  const cancelled = order.status === 'cancelled';
  const back = buildHref('/app/admin/maintenance', {
    location: order.location_id,
    tab: 'orders',
  });
  return (
    <main>
      <h1>{order.title}</h1>
      {made ? (
        <p role="status" className="card">
          Work order made. The problem report left the queue.
        </p>
      ) : null}
      <p>
        <Link href={back}>Back to work orders</Link>
        {order.asset_id ? (
          <>
            {' '}
            | <Link href={`/app/admin/equipment/${order.asset_id}`}>See the asset</Link>
          </>
        ) : null}
      </p>
      <p>
        {workOrderStatusLabel(order.status)}. From {sourceLabel(order.source).toLowerCase()}.{' '}
        {place?.name ?? 'A location'}
        {order.space_id ? `, ${lookups.spaceName.get(order.space_id) ?? 'a space'}` : ''}
        {order.asset_id ? `, ${lookups.assetName.get(order.asset_id) ?? 'an asset'}` : ''}.{' '}
        {order.due_on ? `Due ${formatDateOnly(order.due_on)}.` : 'No due date.'}
      </p>

      <WorkOrderPhotos orgId={orgId} workOrderId={order.id} status={order.status} admin />

      <h2>History</h2>
      {!updates.ok ? <ErrorMessage message={updates.message} /> : null}
      {updates.ok ? (
        <WorkOrderHistory
          updates={updates.data}
          timezone={place?.timezone ?? 'UTC'}
          me={null}
          names={lookups.personName}
        />
      ) : null}

      {cancelled ? (
        <p>This work order was cancelled, so it cannot be changed.</p>
      ) : (
        <>
          <h2>Add a note or change the status</h2>
          <WorkOrderNoteForm
            workOrderId={order.id}
            status={order.status}
            submissionId={newSubmissionId()}
          />

          <h2>Change the work order</h2>
          <ActionForm action={updateWorkOrderAction} submitLabel="Save changes">
            <input type="hidden" name="work_order_id" value={order.id} />
            <p>
              <label>
                Title{' '}
                <input name="title" required maxLength={200} size={40} defaultValue={order.title} />
              </label>
            </p>
            <p>
              <label>
                Details
                <br />
                <textarea
                  name="description"
                  rows={3}
                  maxLength={2000}
                  defaultValue={order.description ?? ''}
                />
              </label>
            </p>
            <p>
              <label>
                Status <StatusSelect value={order.status} />
              </label>
            </p>
            <p>
              <label>
                Priority <PrioritySelect value={order.priority} />
              </label>
            </p>
            <p>
              <label>
                Owner{' '}
                <PersonSelect
                  people={lookups.people}
                  name="assigned_person_id"
                  value={order.assigned_person_id}
                />
              </label>
            </p>
            <p>
              <label>
                Due <input type="date" name="due_on" defaultValue={order.due_on ?? ''} />
              </label>
            </p>
          </ActionForm>

          {order.status === 'done' ? null : (
            <details>
              <summary>Cancel this work order</summary>
              <ActionForm action={cancelWorkOrderAction} submitLabel="Cancel the work order">
                <input type="hidden" name="work_order_id" value={order.id} />
                <p>
                  <label>
                    Note (optional) <input name="note" maxLength={2000} size={40} />
                  </label>
                </p>
                <p>
                  <label>
                    <input type="checkbox" name="confirm" value="yes" required /> Yes, cancel it
                  </label>
                </p>
              </ActionForm>
            </details>
          )}
        </>
      )}
    </main>
  );
}
