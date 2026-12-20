import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { getLocationMap, requireStaffArea } from '@/experiences/employee/access';
import { StaffNav } from '@/experiences/employee/ui';
import { guidParam } from '@/experiences/admin/page-params';
import { WorkOrderHistory, WorkOrderNoteForm } from '@/experiences/maintenance/history';
import { loadLookups } from '@/experiences/maintenance/lookups';
import { WorkOrderPhotos } from '@/experiences/maintenance/work-order-photos';
import { newSubmissionId } from '@/experiences/checklists/ids';
import {
  formatDateOnly,
  getWorkOrder,
  listWorkOrderUpdates,
  priorityLabel,
  sourceLabel,
  workOrderStatusLabel,
} from '@/domains/maintenance';

export const metadata = { title: 'Work order | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function MyWorkOrderPage({ params }: { params: Promise<{ id: string }> }) {
  const id = guidParam((await params).id);
  const { orgId, personId, access } = await requireStaffArea();
  if (!access.maintenanceEdit || !personId) notFound();
  const wo = await getWorkOrder(orgId, id);
  if (!wo.ok) return <ErrorMessage message={wo.message} />;
  // RLS shows a work order only to its owner and to a maintenance admin of its location.
  if (!wo.data) notFound();
  const order = wo.data;
  const [updates, locations, lookups] = await Promise.all([
    listWorkOrderUpdates(orgId, id),
    getLocationMap(orgId),
    loadLookups(orgId, order.location_id),
  ]);
  const place = locations.get(order.location_id);
  const closed = order.status === 'cancelled';
  return (
    <main>
      <h1>{order.title}</h1>
      <StaffNav access={access} />
      <p>
        <Link href="/app/maintenance">Back to Maintenance</Link>
      </p>
      <p>
        {workOrderStatusLabel(order.status)}. {priorityLabel(order.priority)} priority.{' '}
        {order.due_on ? `Due ${formatDateOnly(order.due_on)}.` : 'No due date.'}
      </p>
      <p>
        {place?.name ?? 'A location'}
        {order.space_id ? `, ${lookups.spaceName.get(order.space_id) ?? 'a space'}` : ''}
        {order.asset_id ? `, ${lookups.assetName.get(order.asset_id) ?? 'an asset'}` : ''}. From:{' '}
        {sourceLabel(order.source).toLowerCase()}.
      </p>
      {order.description ? <p>{order.description}</p> : null}

      <WorkOrderPhotos orgId={orgId} workOrderId={order.id} status={order.status} admin={false} />

      <h2>History</h2>
      {!updates.ok ? <ErrorMessage message={updates.message} /> : null}
      {updates.ok ? (
        <WorkOrderHistory
          updates={updates.data}
          timezone={place?.timezone ?? 'UTC'}
          me={personId}
          names={new Map()}
        />
      ) : null}

      <h2>Add a note or change the status</h2>
      {closed ? (
        <p>This work order was cancelled, so it cannot be changed.</p>
      ) : (
        <WorkOrderNoteForm
          workOrderId={order.id}
          status={order.status}
          submissionId={newSubmissionId()}
        />
      )}
    </main>
  );
}
