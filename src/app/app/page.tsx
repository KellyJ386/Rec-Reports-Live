import Link from 'next/link';
import { getActiveOrganization, getSessionContext } from '@/lib/auth/session';
import { redirectIfMfaPending } from '@/lib/auth/mfa-server';
import { getAdminAccess } from '@/experiences/admin/access';
import { getLocationMap, getMyTitleScopes, getStaffAccess } from '@/experiences/employee/access';
import { greetingFor } from '@/experiences/employee/home-logic';
import { HomeView, type NextShift } from '@/experiences/employee/home-view';
import { Icon } from '@/experiences/ui/icons';
import {
  countUnreadMessages,
  acknowledgedIds,
  listMyNotices,
  needsAcknowledgment,
} from '@/domains/communications';
import { countMyOpenTasks } from '@/domains/workflows';
import { formatShiftRange, getMyNextShift, listMyExpiringQualifications } from '@/domains/staffing';
import { ExpiringCard } from '@/experiences/employee/expiring-card';
import { canFillIn, listOpenRuns, runTiming } from '@/domains/checklists';
import { ClockCard } from '@/experiences/time-clock/clock-card';
import { currentTimeMs } from '@/experiences/employee/clock';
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
  const [openTasks, unreadMessages, toConfirm] =
    orgId && personId && staff
      ? await Promise.all([
          staff.tasks
            ? getMyTitleScopes(orgId, personId).then((t) => countMyOpenTasks(orgId, personId, t))
            : null,
          staff.comms ? countUnreadMessages(orgId, personId) : null,
          staff.comms
            ? listMyNotices(orgId).then((notices) => {
                if (!notices.ok) return null;
                const acked = acknowledgedIds(notices.data);
                return notices.data.filter((n) => needsAcknowledgment(n, acked)).length;
              })
            : null,
        ])
      : [null, null, null];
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
  // Own certifications from 30 days expired to 30 days ahead (the reminder window).
  const myExpiring =
    orgId && personId && staff?.certifications
      ? await listMyExpiringQualifications(orgId).then((r) =>
          r.ok ? r.data.filter((q) => q.daysLeft <= 30) : [],
        )
      : [];
  const hasAdmin = admin !== null && Object.values(admin).some(Boolean);
  const greetingZone =
    nextShiftZone?.timezone ??
    (orgId ? [...(await getLocationMap(orgId)).values()][0]?.timezone : undefined);

  const shift: NextShift =
    nextShift && nextShift.ok
      ? nextShift.data && nextShiftZone
        ? {
            kind: 'shift',
            when: formatShiftRange(
              nextShift.data.starts_at,
              nextShift.data.ends_at,
              nextShiftZone.timezone,
            ).replace(/ \([^)]*\)$/, ''),
            zone: nextShiftZone.timezone,
          }
        : { kind: 'none' }
      : { kind: 'unknown' };

  const account = (
    <>
      {ctx.memberships.length === 0 ? (
        <p>You are not a member of any organization yet. Ask an admin to add you.</p>
      ) : (
        <div>
          <p className="text-sm text-muted">Working in</p>
          <p className="font-bold">{active ? active.organizationName : 'none chosen'}</p>
          {ctx.memberships.length > 1 ? (
            <form action={switchOrganization} className="mt-3 flex gap-2">
              <label className="sr-only" htmlFor="switch-org">
                Switch to
              </label>
              <select
                id="switch-org"
                name="organizationId"
                defaultValue={active?.organizationId ?? ''}
                className="field flex-1"
              >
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
              <button type="submit" className="btn btn-secondary">
                Switch
              </button>
            </form>
          ) : null}
        </div>
      )}
      <div>
        <p className="text-sm text-muted">Your roles</p>
        {ctx.roleAssignments.length === 0 ? (
          <p>No roles assigned.</p>
        ) : (
          <ul className="mt-1 flex flex-wrap gap-1.5">
            {ctx.roleAssignments.map((a) => (
              <li
                key={`${a.organizationId}:${a.roleKey}:${a.locationId ?? 'org'}`}
                className="rounded-full bg-surface-2 px-3 py-1 text-sm"
              >
                <strong>{a.roleName}</strong> · {a.locationName ?? 'all locations'}
                {ctx.memberships.length > 1 ? ` · ${orgName(a.organizationId)}` : ''}
              </li>
            ))}
          </ul>
        )}
      </div>
      <Link
        href="/app/security"
        className="flex min-h-11 items-center gap-2 font-semibold no-underline"
      >
        <Icon name="shield" />
        Two-step sign-in
      </Link>
      <SignOutForm owner={ctx.userId} />
    </>
  );

  const body = (
    <>
      {/* For everyone signed in, so the phone's cleanup runs for every account (staff or not). */}
      <OfflineSetup
        owner={ctx.userId}
        keep
        scheduleOrg={staff ? (staff.schedule && personId ? orgId : null) : undefined}
      />
      <HomeView
        access={staff}
        counts={{
          openTasks: openTasks && openTasks.ok ? openTasks.data : null,
          openChecklists: typeof openChecklists === 'number' ? openChecklists : null,
          toConfirm: typeof toConfirm === 'number' ? toConfirm : null,
          unreadMessages: unreadMessages && unreadMessages.ok ? unreadMessages.data : null,
        }}
        nextShift={shift}
        greeting={greetingFor(currentTimeMs(), greetingZone)}
        email={ctx.email}
        isPlatformAdmin={ctx.isPlatformAdmin}
        hasAdmin={hasAdmin}
        queue={staff ? <QueuePanel owner={ctx.userId} /> : null}
        expiring={
          <ExpiringCard
            items={myExpiring.map((q) => ({
              id: q.personQualificationId,
              name: q.qualificationName,
              daysLeft: q.daysLeft,
            }))}
          />
        }
        clock={
          staff?.timeClock && orgId ? (
            <ClockCard orgId={orgId} personId={personId} back="/app" status={clockStatus} />
          ) : null
        }
        account={account}
      />
    </>
  );

  return <main>{body}</main>;
}
