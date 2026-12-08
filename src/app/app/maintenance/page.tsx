import Link from 'next/link';
import { notFound } from 'next/navigation';
import { ErrorMessage } from '@/experiences/admin/ui';
import { getLocationMap, requireStaffArea } from '@/experiences/employee/access';
import { currentTimeMs } from '@/experiences/employee/clock';
import { StaffNav } from '@/experiences/employee/ui';
import {
  formatDateOnly,
  isOverdue,
  listRequests,
  listWorkOrders,
  localDate,
  priorityLabel,
  requestStatusLabel,
  urgencyLabel,
  workOrderStatusLabel,
} from '@/domains/maintenance';
import { formatInZone } from '@/lib/time';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Maintenance | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function MaintenancePage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, personId, access } = await requireStaffArea();
  if (!access.maintenanceEdit || !personId) notFound();
  const sp = await searchParams;
  const [locations, requests, orders] = await Promise.all([
    getLocationMap(orgId),
    listRequests(orgId, { reportedByPersonId: personId }),
    listWorkOrders(orgId, { assignedPersonId: personId }),
  ]);
  if (!requests.ok) return <ErrorMessage message={requests.message} />;
  if (!orders.ok) return <ErrorMessage message={orders.message} />;
  const mine = requests.data;
  const now = currentTimeMs();
  const zoneOf = (locationId: string) => locations.get(locationId)?.timezone ?? 'UTC';
  const placeOf = (locationId: string) => locations.get(locationId)?.name ?? 'A location';
  const working = orders.data.filter((o) => o.status !== 'done' && o.status !== 'cancelled');
  const finished = orders.data.filter((o) => o.status === 'done').slice(0, 10);
  return (
    <main>
      <h1>Maintenance</h1>
      <StaffNav access={access} />
      {firstParam(sp.reported) === '1' ? <p role="status">Sent. Thank you.</p> : null}
      <p>
        <Link href="/app/report/problem">Report a problem</Link>
      </p>

      <h2>My work orders</h2>
      {working.length === 0 ? <p>No work orders are waiting for you.</p> : null}
      <ul>
        {working.map((o) => (
          <li key={o.id}>
            <Link href={`/app/maintenance/orders/${o.id}`}>{o.title}</Link>
            <br />
            {placeOf(o.location_id)}. {workOrderStatusLabel(o.status)}. {priorityLabel(o.priority)}{' '}
            priority.{' '}
            {o.due_on
              ? `Due ${formatDateOnly(o.due_on)}${
                  isOverdue(o, localDate(now, zoneOf(o.location_id))) ? ' (overdue)' : ''
                }.`
              : 'No due date.'}
          </li>
        ))}
      </ul>
      {finished.length > 0 ? (
        <>
          <h3>Done lately</h3>
          <ul>
            {finished.map((o) => (
              <li key={o.id}>
                <Link href={`/app/maintenance/orders/${o.id}`}>{o.title}</Link>
              </li>
            ))}
          </ul>
        </>
      ) : null}

      <h2>My problem reports</h2>
      {mine.length === 0 ? <p>You have not reported a problem.</p> : null}
      <ul>
        {mine.map((r) => (
          <li key={r.id}>
            {requestStatusLabel(r.status)}. {urgencyLabel(r.urgency)}. {placeOf(r.location_id)},{' '}
            {formatInZone(r.created_at, zoneOf(r.location_id))}.
            <br />
            {r.summary}
            {r.status === 'declined' && r.decline_reason ? (
              <>
                <br />
                Why it was declined: {r.decline_reason}
              </>
            ) : null}
          </li>
        ))}
      </ul>
    </main>
  );
}
