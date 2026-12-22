import { requireAdminArea } from '@/experiences/admin/access';
import { AdminMenu, type AdminGroup } from '@/experiences/admin/admin-menu';

export const metadata = { title: 'Admin | Rec Reports' };

export default async function AdminLayout({ children }: { children: React.ReactNode }) {
  const { orgName, access: a } = await requireAdminArea();
  const link = (show: boolean, href: string, label: string) => (show ? [{ href, label }] : []);
  const groups: AdminGroup[] = [
    {
      title: 'Organization',
      links: [
        { href: '/app/admin/attention', label: 'All my locations' },
        ...link(a.canLocations, '/app/admin/locations', 'Locations'),
        ...link(a.canSpaces, '/app/admin/spaces', 'Spaces and closures'),
        ...link(a.canSpaceKinds, '/app/admin/space-kinds', 'Space kinds'),
        ...link(a.isOrgAdmin, '/app/admin/settings', 'Organization settings'),
      ],
    },
    {
      title: 'People',
      links: [
        ...link(a.canPeople, '/app/admin/people', 'People'),
        ...link(a.canPeople, '/app/admin/roles', 'Roles'),
        ...link(a.isOrgAdmin, '/app/admin/job-titles', 'Job titles'),
      ],
    },
    {
      title: 'Staff schedule',
      links: [
        ...link(a.canSchedule, '/app/admin/schedule', 'Schedule'),
        ...link(a.canScheduleRequests, '/app/admin/schedule/requests', 'Schedule requests'),
        ...link(a.canScheduleAdmin, '/app/admin/positions', 'Positions'),
        ...link(
          a.canScheduleAdmin || a.canCertifications,
          '/app/admin/qualifications',
          'Qualifications',
        ),
        ...link(a.canSchedule, '/app/admin/shift-templates', 'Shift templates'),
        ...link(a.canTimeClock, '/app/admin/time', 'Time clock'),
        ...link(a.canTimeClock, '/app/admin/time/timesheets', 'Timesheets'),
        ...link(a.canTimeClock, '/app/admin/time/payroll', 'Payroll'),
        ...link(a.canTimeClock, '/app/admin/time/kiosks', 'Kiosks and PINs'),
        ...link(a.canTimeClock, '/app/admin/time/settings', 'Time clock settings'),
      ],
    },
    {
      title: 'Tasks and notices',
      links: [
        ...link(a.canTasks, '/app/admin/tasks', 'Tasks'),
        ...link(a.canTasks, '/app/admin/task-templates', 'Task templates'),
        ...link(a.canTasks, '/app/admin/workflow-rules', 'Workflow rules'),
        ...link(a.canNotices, '/app/admin/notices', 'Notices'),
      ],
    },
    {
      title: 'Checklists and reports',
      links: [
        ...link(a.canForms, '/app/admin/forms', 'Forms'),
        ...link(a.canChecklists, '/app/admin/checklists', 'Checklist schedule'),
        ...link(a.canIncidents, '/app/admin/incidents', 'Incidents'),
        ...link(a.canAccidents, '/app/admin/accidents', 'Accidents'),
        ...link(a.canIncidentChoices, '/app/admin/incident-choices', 'Report choices'),
        ...link(a.canLogCategories, '/app/admin/log-categories', 'Log categories'),
        ...link(a.canHeadcountPoints, '/app/admin/headcount-points', 'Counting points'),
        ...link(a.canDocuments, '/app/admin/documents', 'Documents'),
        ...link(a.canReportEmails, '/app/admin/report-emails', 'Report emails'),
        ...link(a.canReadings, '/app/admin/readings', 'Readings'),
      ],
    },
    {
      title: 'Facility and equipment',
      links: [
        ...link(a.canFacility, '/app/admin/facility', 'Facility bookings'),
        ...link(a.canMaintenance, '/app/admin/maintenance', 'Maintenance'),
        ...link(a.canEquipment, '/app/admin/equipment', 'Equipment'),
      ],
    },
    {
      title: 'Billing',
      links: [...link(a.canBilling, '/app/admin/billing', 'Billing')],
    },
    {
      title: 'System',
      links: [
        ...link(a.canAudit, '/app/admin/jobs', 'Failed jobs'),
        ...link(a.canAudit, '/app/admin/audit', 'Audit log'),
        ...link(a.canRetention, '/app/admin/retention', 'Retention'),
        ...link(a.canLegalHold, '/app/admin/legal-hold', 'Legal holds'),
      ],
    },
  ].filter((g) => g.links.length > 0);
  return (
    <>
      <AdminMenu orgName={orgName} groups={groups} />
      {children}
    </>
  );
}
