import Link from 'next/link';
import { getActiveOrganization, getSessionContext } from '@/lib/auth/session';
import { redirectIfMfaPending } from '@/lib/auth/mfa-server';
import { getAdminAccess } from '@/experiences/admin/access';
import { getLocationMap, getMyTitleScopes, getStaffAccess } from '@/experiences/employee/access';
import {
  countUnreadMessages,
  countUnreadNotifications,
  acknowledgedIds,
  listMyNotices,
  needsAcknowledgment,
} from '@/domains/communications';
import { countMyOpenTasks } from '@/domains/workflows';
import { formatShiftRange, getMyNextShift } from '@/domains/staffing';
import { canFillIn, listOpenRuns, runTiming } from '@/domains/checklists';
import { ClockCard } from '@/experiences/time-clock/clock-card';
import { firstParam } from '@/lib/paging';
import { switchOrganization } from './actions';
import { SignOutForm } from './sign-out-form';
import { OfflineSetup } from '@/experiences/offline/offline-setup';
import { QueuePanel } from '@/experiences/offline/queue-panel';

export default async function AppHomePage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  await redirectIfMfaPending();
  const clockStatus = firstParam((await searchParams).clock);
  const ctx = await getSessionContext();
  const active = await getActiveOrganization();
  const orgName = (id: string) =>
    ctx.memberships.find((m) => m.organizationId === id)?.organizationName ?? id;

  // Staff links and counts for the organization being worked in. A count that cannot be read
  // is left out rather than shown as zero.
  const orgId = active?.organizationId ?? null;
  const personId = ctx.memberships.find((m) => m.organizationId === orgId)?.personId ?? null;
  const [staff, admin] = orgId
    ? await Promise.all([getStaffAccess(orgId), getAdminAccess(orgId)])
    : [null, null];
  const [openTasks, unreadMessages, unreadNotifications, toConfirm] =
    orgId && personId && staff
      ? await Promise.all([
          staff.tasks
            ? getMyTitleScopes(orgId, personId).then((t) => countMyOpenTasks(orgId, personId, t))
            : null,
          staff.comms ? countUnreadMessages(orgId, personId) : null,
          countUnreadNotifications(orgId, personId),
          staff.comms
            ? listMyNotices(orgId).then((notices) => {
                if (!notices.ok) return null;
                const acked = acknowledgedIds(notices.data);
                return notices.data.filter((n) => needsAcknowledgment(n, acked)).length;
              })
            : null,
        ])
      : [null, null, null, null];
  const nextShift =
    orgId && personId && staff?.schedule ? await getMyNextShift(orgId, personId) : null;
  const nextShiftZone =
    nextShift && nextShift.ok && nextShift.data
      ? (await getLocationMap(orgId as string)).get(nextShift.data.location_id)
      : null;
  const openChecklists =
    orgId && staff?.checklists
      ? await listOpenRuns(orgId).then((runs) =>
          runs.ok ? runs.data.filter((r) => canFillIn(runTiming(r, new Date()))).length : null,
        )
      : null;
  const hasAdmin = admin !== null && Object.values(admin).some(Boolean);

  return (
    <main>
      <h1>Rec Reports</h1>
      {/* For everyone signed in, so the phone's cleanup runs for every account (staff or not). */}
      <OfflineSetup owner={ctx.userId} keep />
      {staff ? <QueuePanel owner={ctx.userId} /> : null}
      <p>
        Signed in as {ctx.email ?? 'unknown email'}
        {ctx.isPlatformAdmin ? ' (platform admin)' : ''}.
      </p>

      <h2>Organization</h2>
      {ctx.memberships.length === 0 ? (
        <p>You are not a member of any organization yet. Ask an admin to add you.</p>
      ) : (
        <>
          <p>Working in: {active ? active.organizationName : 'none chosen'}</p>
          {ctx.memberships.length > 1 ? (
            <form action={switchOrganization}>
              <label>
                Switch to{' '}
                <select name="organizationId" defaultValue={active?.organizationId ?? ''}>
                  {active ? null : (
                    <option value="" disabled>
                      Choose one
                    </option>
                  )}
                  {ctx.memberships.map((m) => (
                    <option key={m.organizationId} value={m.organizationId}>
                      {m.organizationName}
                    </option>
                  ))}
                </select>
              </label>{' '}
              <button type="submit">Switch</button>
            </form>
          ) : null}
        </>
      )}

      <h2>Your roles</h2>
      {ctx.roleAssignments.length === 0 ? (
        <p>No roles assigned.</p>
      ) : (
        <ul>
          {ctx.roleAssignments.map((a) => (
            <li key={`${a.organizationId}:${a.roleKey}:${a.locationId ?? 'org'}`}>
              {orgName(a.organizationId)}: {a.roleName} at {a.locationName ?? 'all locations'}
            </li>
          ))}
        </ul>
      )}

      {staff?.timeClock && orgId ? (
        <ClockCard orgId={orgId} personId={personId} back="/app" status={clockStatus} />
      ) : null}

      {staff ? (
        <>
          <h2>My day</h2>
          <ul>
            {staff.tasks ? (
              <li>
                <Link href="/app/my-work">My work</Link>
                {openTasks && openTasks.ok
                  ? `: ${openTasks.data} open ${openTasks.data === 1 ? 'task' : 'tasks'}`
                  : ''}
              </li>
            ) : null}
            {staff.checklists ? (
              <li>
                <Link href="/app/checklists">Checklists</Link>
                {typeof openChecklists === 'number' ? `: ${openChecklists} open now` : ''}
              </li>
            ) : null}
            {staff.report ? (
              <li>
                <Link href="/app/report">Report</Link>: an incident or an accident
              </li>
            ) : null}
            {staff.maintenanceEdit ? (
              <li>
                <Link href="/app/maintenance">Maintenance</Link>: your problem reports and work
                orders
              </li>
            ) : null}
            {staff.log ? (
              <li>
                <Link href="/app/log">Log</Link>: today&apos;s log and handoffs
              </li>
            ) : null}
            {staff.headcounts ? (
              <li>
                <Link href="/app/headcounts">Headcounts</Link>: count people in a space
              </li>
            ) : null}
            {staff.facility ? (
              <li>
                <Link href="/app/facility">Facility</Link>: bookings by space and day
              </li>
            ) : null}
            {staff.comms ? (
              <li>
                <Link href="/app/notices">Notices</Link>
                {typeof toConfirm === 'number' ? `: ${toConfirm} to confirm` : ''}
              </li>
            ) : null}
            {staff.comms ? (
              <li>
                <Link href="/app/messages">Messages</Link>
                {unreadMessages && unreadMessages.ok ? `: ${unreadMessages.data} unread` : ''}
              </li>
            ) : null}
            {staff.schedule ? (
              <li>
                <Link href="/app/schedule">Schedule</Link>
                {nextShift && nextShift.ok
                  ? nextShift.data && nextShiftZone
                    ? `: my next shift is ${formatShiftRange(nextShift.data.starts_at, nextShift.data.ends_at, nextShiftZone.timezone)}`
                    : ': no upcoming shift'
                  : ''}
              </li>
            ) : null}
            {staff.timeClock ? (
              <li>
                <Link href="/app/time">My time</Link>: your punches of the last 14 days
              </li>
            ) : null}
            <li>
              <Link href="/app/notifications">Notifications</Link>
              {unreadNotifications && unreadNotifications.ok
                ? `: ${unreadNotifications.data} unread`
                : ''}
            </li>
          </ul>
        </>
      ) : null}

      {hasAdmin ? (
        <p>
          <Link href="/app/admin">Admin</Link>
        </p>
      ) : null}

      <p>
        <Link href="/app/security">Two-step sign-in</Link>
      </p>

      <SignOutForm owner={ctx.userId} />
    </main>
  );
}
