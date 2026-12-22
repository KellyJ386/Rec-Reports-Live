import Link from 'next/link';
import { LocationLinks } from '@/experiences/facility/ui';
import { z } from 'zod';
import { requireAdminArea } from '@/experiences/admin/access';
import { allClear, attentionItems } from '@/experiences/admin/attention';
import { AttentionGrid } from '@/experiences/admin/attention-ui';
import { getAdminAttention, listAllLocations } from '@/domains/organizations';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Admin | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function AdminIndexPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, orgName, access } = await requireAdminArea();
  const nothing = !Object.values(access).some(Boolean);
  const locations = await listAllLocations(orgId);
  const places = locations.ok ? locations.data : [];
  const asked = z.guid().safeParse(firstParam((await searchParams).location));
  const place = (asked.success ? places.find((l) => l.id === asked.data) : undefined) ?? places[0];
  // One call per page view. A refusal (a location the caller does not reach) shows no block.
  const attention = place ? await getAdminAttention(place.id) : null;
  const items = place && attention && attention.ok ? attentionItems(attention.data, place.id) : [];
  return (
    <main>
      <h1>Admin</h1>
      <p className="text-sm text-muted">Working in {orgName}</p>
      {place && attention ? (
        <section aria-labelledby="attention">
          <h2 id="attention">Needs attention</h2>
          <LocationLinks places={places} currentId={place.id} path="/app/admin" />
          {places.length > 1 ? (
            <p className="text-sm">
              <Link href="/app/admin/attention">All my locations</Link> ·{' '}
              <Link href="/app/admin/attention?view=compare">Compare locations</Link>
            </p>
          ) : null}
          {!attention.ok ? <p role="alert">{attention.message}</p> : null}
          {attention.ok && items.length === 0 ? <p>Nothing to show for you here.</p> : null}
          {allClear(items) ? <p role="status">All clear.</p> : null}
          <AttentionGrid items={items} />
        </section>
      ) : null}
      <h2>Admin screens</h2>
      {nothing ? <p>You do not have any admin screens. Ask an admin if you need one.</p> : null}
      <ul>
        {access.canLocations ? (
          <li>
            <Link href="/app/admin/locations">Locations</Link>: add and edit locations, their
            spaces, hours and closures
          </li>
        ) : null}
        {access.canSpaces ? (
          <li>
            <Link href="/app/admin/spaces">Spaces and closures</Link>: the locations where you
            manage spaces, hours and closures
          </li>
        ) : null}
        {access.canSpaceKinds ? (
          <li>
            <Link href="/app/admin/space-kinds">Space kinds</Link>: the kinds of space you can pick
            (pool, gym, court)
          </li>
        ) : null}
        {access.canPeople ? (
          <li>
            <Link href="/app/admin/people">People</Link>: staff list, roles, job titles and access
          </li>
        ) : null}
        {access.canPeople ? (
          <li>
            <Link href="/app/admin/roles">Roles</Link>: what each role can do
          </li>
        ) : null}
        {access.isOrgAdmin ? (
          <li>
            <Link href="/app/admin/job-titles">Job titles</Link>: the titles used to route tasks and
            messages
          </li>
        ) : null}
        {access.canTasks ? (
          <li>
            <Link href="/app/admin/tasks">Tasks</Link>: every task at a location, with filters; give
            tasks to people or cancel them
          </li>
        ) : null}
        {access.canTasks ? (
          <li>
            <Link href="/app/admin/task-templates">Task templates</Link>: tasks that workflow rules
            can make
          </li>
        ) : null}
        {access.canTasks ? (
          <li>
            <Link href="/app/admin/workflow-rules">Workflow rules</Link>: make tasks by themselves
            when something happens
          </li>
        ) : null}
        {access.canNotices ? (
          <li>
            <Link href="/app/admin/notices">Notices</Link>: write notices, choose who gets them, see
            who has confirmed
          </li>
        ) : null}
        {access.canSchedule ? (
          <li>
            <Link href="/app/admin/schedule">Schedule</Link>: build a week, assign shifts and
            publish
          </li>
        ) : null}
        {access.canScheduleRequests ? (
          <li>
            <Link href="/app/admin/schedule/requests">Schedule requests</Link>: swaps, drops, open
            shift claims and time off waiting for you
          </li>
        ) : null}
        {access.canScheduleAdmin ? (
          <li>
            <Link href="/app/admin/positions">Positions</Link>: the jobs people are scheduled for
          </li>
        ) : null}
        {access.canScheduleAdmin ? (
          <li>
            <Link href="/app/admin/qualifications">Qualifications</Link>: certificates and who holds
            them
          </li>
        ) : null}
        {access.canSchedule ? (
          <li>
            <Link href="/app/admin/shift-templates">Shift templates</Link>: a week or a day you can
            copy onto a schedule
          </li>
        ) : null}
        {access.canForms ? (
          <li>
            <Link href="/app/admin/forms">Forms</Link>: the questions on checklists and reports
          </li>
        ) : null}
        {access.canChecklists ? (
          <li>
            <Link href="/app/admin/checklists">Checklist schedule</Link>: which checklist is due,
            where, when and on which days
          </li>
        ) : null}
        {access.canIncidents ? (
          <li>
            <Link href="/app/admin/incidents">Incidents</Link>: reports from staff, to review and
            close
          </li>
        ) : null}
        {access.canAccidents ? (
          <li>
            <Link href="/app/admin/accidents">Accidents</Link>: accident reports (details only for
            accident admins)
          </li>
        ) : null}
        {access.canIncidentChoices ? (
          <li>
            <Link href="/app/admin/incident-choices">Report choices</Link>: the types, levels and
            activities on report forms
          </li>
        ) : null}
        {access.canLogCategories ? (
          <li>
            <Link href="/app/admin/log-categories">Log categories</Link>: the categories on the
            daily log
          </li>
        ) : null}
        {access.canHeadcountPoints ? (
          <li>
            <Link href="/app/admin/headcount-points">Counting points</Link>: where and when staff
            count people
          </li>
        ) : null}
        {access.canFacility ? (
          <li>
            <Link href="/app/admin/facility">Facility bookings</Link>: tasks made for each booking,
            staff each booking needs, and bookings short of staff
          </li>
        ) : null}
        {access.canMaintenance ? (
          <li>
            <Link href="/app/admin/maintenance">Maintenance</Link>: problem reports, work orders and
            preventive plans
          </li>
        ) : null}
        {access.canEquipment ? (
          <li>
            <Link href="/app/admin/equipment">Equipment</Link>: assets, their status and the
            categories
          </li>
        ) : null}
        {access.canTimeClock ? (
          <li>
            <Link href="/app/admin/time">Time clock</Link>: the day&apos;s shifts and punches, fixes
            and missed punches
          </li>
        ) : null}
        {access.canBilling ? (
          <li>
            <Link href="/app/admin/billing">Billing</Link>: customers, invoices, payments, aging and
            season contracts
          </li>
        ) : null}
        {access.canReadings ? (
          <li>
            <Link href="/app/admin/readings">Readings</Link>: reading types and safe ranges, the
            day&apos;s readings and missed logs
          </li>
        ) : null}
        {access.canAudit ? (
          <li>
            <Link href="/app/admin/jobs">Failed jobs</Link>: notices, tasks and messages that did
            not go out, and a way to retry
          </li>
        ) : null}
        {access.canAudit ? (
          <li>
            <Link href="/app/admin/audit">Audit log</Link>: who changed what, and when
          </li>
        ) : null}
        {access.canRetention ? (
          <li>
            <Link href="/app/admin/retention">Retention</Link>: how long records are kept, their
            archives, and audit log deletions
          </li>
        ) : null}
        {access.canLegalHold ? (
          <li>
            <Link href="/app/admin/legal-hold">Legal holds</Link>: keep records from being deleted
          </li>
        ) : null}
        {access.isOrgAdmin ? (
          <li>
            <Link href="/app/admin/settings">Organization settings</Link>: name, time zone, week
            start
          </li>
        ) : null}
      </ul>
    </main>
  );
}
