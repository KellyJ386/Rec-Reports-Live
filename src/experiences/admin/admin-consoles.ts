// The module consoles of the admin area (as in Rink Reports Pro: one "... Admin" console per
// module, its screens as tabs). Pure, so it is unit tested; ModuleConsole renders it. A tab the
// person may not open is left out; the screen behind each tab still checks access itself.
import type { AdminAccess } from './access';
import type { ConsoleTab } from './console-tabs';

export type ConsoleKey =
  | 'people'
  | 'locations'
  | 'spaces'
  | 'time'
  | 'facility'
  | 'tasks'
  | 'checklists'
  | 'incidents'
  | 'accidents'
  | 'maintenance'
  | 'equipment'
  | 'billing'
  | 'log'
  | 'headcounts'
  | 'readings'
  | 'lostFound'
  | 'checkout'
  | 'notices'
  | 'documents'
  | 'system';

type Flags = Partial<AdminAccess>;
type TabSpec = ConsoleTab & { show?: (a: Flags) => boolean | undefined };

const CONSOLES: Record<ConsoleKey, { group: string; title: string; tabs: TabSpec[] }> = {
  people: {
    group: 'Setup',
    title: 'People and access',
    tabs: [
      { href: '/app/admin/people', label: 'People', show: (a) => a.canPeople },
      { href: '/app/admin/roles', label: 'Roles', show: (a) => a.canPeople },
      { href: '/app/admin/job-titles', label: 'Job titles', show: (a) => a.isOrgAdmin },
    ],
  },
  locations: {
    group: 'Setup',
    title: 'Locations and modules',
    tabs: [{ href: '/app/admin/locations', label: 'Locations' }],
  },
  spaces: {
    group: 'Setup',
    title: 'Spaces',
    tabs: [
      { href: '/app/admin/areas', label: 'Areas', covers: ['/app/admin/areas'] },
      { href: '/app/admin/spaces', label: 'Spaces and closures', show: (a) => a.canSpaces },
      { href: '/app/admin/space-kinds', label: 'Space kinds', show: (a) => a.canSpaceKinds },
    ],
  },
  time: {
    group: 'Module admin',
    title: 'Time clock and payroll',
    tabs: [
      { href: '/app/admin/time', label: 'Today' },
      { href: '/app/admin/time/timesheets', label: 'Timesheets' },
      { href: '/app/admin/time/payroll', label: 'Payroll' },
      { href: '/app/admin/time/kiosks', label: 'Kiosks and PINs' },
      { href: '/app/admin/time/settings', label: 'Settings' },
    ],
  },
  facility: {
    group: 'Module admin',
    title: 'Facility schedule',
    tabs: [
      { href: '/app/admin/facility', label: 'Setup and requests' },
      { href: '/app/admin/facility/imports', label: 'Imports' },
    ],
  },
  tasks: {
    group: 'Module admin',
    title: 'Tasks and rules',
    tabs: [
      { href: '/app/admin/tasks', label: 'Tasks' },
      { href: '/app/admin/task-templates', label: 'Task templates' },
      { href: '/app/admin/workflow-rules', label: 'Workflow rules' },
    ],
  },
  checklists: {
    group: 'Module admin',
    title: 'Checklists and forms',
    tabs: [
      { href: '/app/admin/forms', label: 'Forms', show: (a) => a.canForms },
      { href: '/app/admin/checklists', label: 'Checklist schedule', show: (a) => a.canChecklists },
    ],
  },
  incidents: {
    group: 'Module admin',
    title: 'Incident reports',
    tabs: [
      { href: '/app/admin/incidents', label: 'Reports', show: (a) => a.canIncidents },
      {
        href: '/app/admin/incident-choices',
        label: 'Report choices',
        show: (a) => a.canIncidentChoices,
      },
    ],
  },
  accidents: {
    group: 'Module admin',
    title: 'Accident reports',
    tabs: [{ href: '/app/admin/accidents', label: 'Reports' }],
  },
  maintenance: {
    group: 'Module admin',
    title: 'Maintenance',
    tabs: [
      { href: '/app/admin/maintenance', label: 'Requests, work orders and plans' },
      { href: '/app/admin/equipment', label: 'Equipment', show: (a) => a.canEquipment },
    ],
  },
  equipment: {
    group: 'Module admin',
    title: 'Equipment',
    tabs: [
      { href: '/app/admin/equipment', label: 'Assets' },
      {
        href: '/app/admin/equipment/categories',
        label: 'Categories',
        show: (a) => a.canAssetCategories,
      },
      { href: '/app/admin/maintenance', label: 'Maintenance', show: (a) => a.canMaintenance },
    ],
  },
  billing: {
    group: 'Module admin',
    title: 'Billing',
    tabs: [
      { href: '/app/admin/billing', label: 'Overview' },
      { href: '/app/admin/billing/invoices', label: 'Invoices' },
      { href: '/app/admin/billing/customers', label: 'Customers' },
      { href: '/app/admin/billing/rates', label: 'Rates' },
      { href: '/app/admin/billing/contracts', label: 'Contracts' },
      { href: '/app/admin/billing/aging', label: 'Who owes us' },
      { href: '/app/admin/billing/settings', label: 'Settings', show: (a) => a.canBillingAdmin },
    ],
  },
  log: {
    group: 'Module admin',
    title: 'Daily log',
    tabs: [{ href: '/app/admin/log-categories', label: 'Log categories' }],
  },
  headcounts: {
    group: 'Module admin',
    title: 'Headcounts',
    tabs: [{ href: '/app/admin/headcount-points', label: 'Counting points' }],
  },
  readings: {
    group: 'Module admin',
    title: 'Readings',
    tabs: [{ href: '/app/admin/readings', label: 'Reading types and missed readings' }],
  },
  lostFound: {
    group: 'Module admin',
    title: 'Lost and found',
    tabs: [{ href: '/app/admin/lost-found', label: 'Closed items and settings' }],
  },
  checkout: {
    group: 'Module admin',
    title: 'Equipment checkout',
    tabs: [{ href: '/app/admin/checkout', label: 'What is lent and loan history' }],
  },
  notices: {
    group: 'Module admin',
    title: 'Notices and reminders',
    tabs: [
      { href: '/app/admin/notices', label: 'Notices' },
      { href: '/app/admin/notices/new', label: 'Write a notice' },
      { href: '/app/admin/reminders', label: 'Reminders' },
    ],
  },
  documents: {
    group: 'Module admin',
    title: 'Documents',
    tabs: [{ href: '/app/admin/documents', label: 'Documents' }],
  },
  system: {
    group: 'System',
    title: 'System',
    tabs: [
      { href: '/app/admin/attention', label: 'All my locations' },
      { href: '/app/admin/report-emails', label: 'Report emails', show: (a) => a.canReportEmails },
      { href: '/app/admin/retention', label: 'Data retention', show: (a) => a.canRetention },
      { href: '/app/admin/legal-hold', label: 'Legal holds', show: (a) => a.canLegalHold },
      { href: '/app/admin/audit', label: 'Audit log', show: (a) => a.canAudit },
      { href: '/app/admin/jobs', label: 'Failed jobs', show: (a) => a.canAudit },
    ],
  },
};

export function moduleConsole(
  key: ConsoleKey,
  access: Flags,
): { group: string; title: string; tabs: ConsoleTab[] } {
  const c = CONSOLES[key];
  return {
    group: c.group,
    title: c.title,
    tabs: c.tabs
      .filter((t) => (t.show ? t.show(access) : true))
      .map(({ href, label, covers, count }) => ({ href, label, covers, count })),
  };
}
