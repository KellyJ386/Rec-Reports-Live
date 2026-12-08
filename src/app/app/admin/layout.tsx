import Link from 'next/link';
import { requireAdminArea } from '@/experiences/admin/access';

export const metadata = { title: 'Admin | Rec Reports' };

export default async function AdminLayout({ children }: { children: React.ReactNode }) {
  const { orgName, access } = await requireAdminArea();
  return (
    <>
      <header>
        <p>
          <Link href="/app">Home</Link> | <Link href="/app/admin">Admin</Link> | {orgName}
        </p>
        <nav aria-label="Admin">
          <ul>
            {access.canLocations ? (
              <li>
                <Link href="/app/admin/locations">Locations</Link>
              </li>
            ) : null}
            {access.canSpaces ? (
              <li>
                <Link href="/app/admin/spaces">Spaces and closures</Link>
              </li>
            ) : null}
            {access.canSpaceKinds ? (
              <li>
                <Link href="/app/admin/space-kinds">Space kinds</Link>
              </li>
            ) : null}
            {access.canPeople ? (
              <li>
                <Link href="/app/admin/people">People</Link>
              </li>
            ) : null}
            {access.canPeople ? (
              <li>
                <Link href="/app/admin/roles">Roles</Link>
              </li>
            ) : null}
            {access.isOrgAdmin ? (
              <li>
                <Link href="/app/admin/job-titles">Job titles</Link>
              </li>
            ) : null}
            {access.canTasks ? (
              <li>
                <Link href="/app/admin/tasks">Tasks</Link>
              </li>
            ) : null}
            {access.canTasks ? (
              <li>
                <Link href="/app/admin/task-templates">Task templates</Link>
              </li>
            ) : null}
            {access.canTasks ? (
              <li>
                <Link href="/app/admin/workflow-rules">Workflow rules</Link>
              </li>
            ) : null}
            {access.canNotices ? (
              <li>
                <Link href="/app/admin/notices">Notices</Link>
              </li>
            ) : null}
            {access.canSchedule ? (
              <li>
                <Link href="/app/admin/schedule">Schedule</Link>
              </li>
            ) : null}
            {access.canScheduleRequests ? (
              <li>
                <Link href="/app/admin/schedule/requests">Schedule requests</Link>
              </li>
            ) : null}
            {access.canScheduleAdmin ? (
              <li>
                <Link href="/app/admin/positions">Positions</Link>
              </li>
            ) : null}
            {access.canScheduleAdmin ? (
              <li>
                <Link href="/app/admin/qualifications">Qualifications</Link>
              </li>
            ) : null}
            {access.canSchedule ? (
              <li>
                <Link href="/app/admin/shift-templates">Shift templates</Link>
              </li>
            ) : null}
            {access.canForms ? (
              <li>
                <Link href="/app/admin/forms">Forms</Link>
              </li>
            ) : null}
            {access.canChecklists ? (
              <li>
                <Link href="/app/admin/checklists">Checklist schedule</Link>
              </li>
            ) : null}
            {access.canIncidents ? (
              <li>
                <Link href="/app/admin/incidents">Incidents</Link>
              </li>
            ) : null}
            {access.canAccidents ? (
              <li>
                <Link href="/app/admin/accidents">Accidents</Link>
              </li>
            ) : null}
            {access.canIncidentChoices ? (
              <li>
                <Link href="/app/admin/incident-choices">Report choices</Link>
              </li>
            ) : null}
            {access.canLogCategories ? (
              <li>
                <Link href="/app/admin/log-categories">Log categories</Link>
              </li>
            ) : null}
            {access.canHeadcountPoints ? (
              <li>
                <Link href="/app/admin/headcount-points">Counting points</Link>
              </li>
            ) : null}
            {access.canFacility ? (
              <li>
                <Link href="/app/admin/facility">Facility bookings</Link>
              </li>
            ) : null}
            {access.canMaintenance ? (
              <li>
                <Link href="/app/admin/maintenance">Maintenance</Link>
              </li>
            ) : null}
            {access.canEquipment ? (
              <li>
                <Link href="/app/admin/equipment">Equipment</Link>
              </li>
            ) : null}
            {access.canTimeClock ? (
              <li>
                <Link href="/app/admin/time">Time clock</Link>
              </li>
            ) : null}
            {access.canAudit ? (
              <li>
                <Link href="/app/admin/jobs">Failed jobs</Link>
              </li>
            ) : null}
            {access.canAudit ? (
              <li>
                <Link href="/app/admin/audit">Audit log</Link>
              </li>
            ) : null}
            {access.isOrgAdmin ? (
              <li>
                <Link href="/app/admin/settings">Organization settings</Link>
              </li>
            ) : null}
          </ul>
        </nav>
      </header>
      {children}
    </>
  );
}
