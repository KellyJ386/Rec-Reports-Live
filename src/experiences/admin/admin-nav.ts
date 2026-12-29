// The admin area's menu, laid out like Rink Reports Pro's Admin Control Center: "Setup" (what an
// organization sets once: settings, locations, people, access), "Module admin" (one console per
// module; each console has its own tabs) and "System". Pure (no server imports) so it is unit
// tested. It only chooses which links to show: every page still checks access itself.
import type { AdminAccess } from './access';
import type { IconName } from '@/experiences/ui/icons';

export type AdminNavItem = {
  href: string;
  label: string;
  icon: IconName;
  /** Other screens that belong to this console and light it up in the menu. */
  covers?: string[];
};
export type AdminNavGroup = { label: string; items: AdminNavItem[] };

type Flags = Partial<AdminAccess>;

export function adminNavGroups(a: Flags): AdminNavGroup[] {
  const pick = (show: boolean | undefined, item: AdminNavItem) => (show ? [item] : []);
  const groups: AdminNavGroup[] = [
    {
      label: 'Setup',
      items: [
        ...pick(a.isOrgAdmin, {
          href: '/app/admin/setup',
          label: 'Quick setup',
          icon: 'plus',
        }),
        ...pick(a.isOrgAdmin, {
          href: '/app/admin/settings',
          label: 'Organization',
          icon: 'settings',
        }),
        ...pick(a.canLocations, {
          href: '/app/admin/locations',
          label: 'Locations and modules',
          icon: 'pin',
        }),
        ...pick(a.canSpaces, {
          href: '/app/admin/spaces',
          label: 'Spaces',
          icon: 'facility',
          covers: ['/app/admin/space-kinds'],
        }),
        ...pick(a.canPeople, {
          href: '/app/admin/people',
          label: 'People',
          icon: 'people',
        }),
        ...pick(a.canPeople, {
          href: '/app/admin/roles',
          label: 'Roles and access',
          icon: 'shield',
        }),
        ...pick(a.isOrgAdmin, {
          href: '/app/admin/job-titles',
          label: 'Job titles',
          icon: 'user',
        }),
      ],
    },
    {
      label: 'Module admin',
      items: [
        ...pick(
          a.canSpaces ||
            a.canFacility ||
            a.canSchedule ||
            a.canTasks ||
            a.canChecklists ||
            a.canMaintenance ||
            a.canEquipment,
          { href: '/app/admin/areas', label: 'Areas', icon: 'pin' },
        ),
        ...pick(a.canSchedule || a.canScheduleRequests || a.canScheduleAdmin, {
          href: '/app/admin/schedule',
          label: 'Staff scheduling',
          icon: 'calendar',
          covers: [
            '/app/admin/positions',
            '/app/admin/qualifications',
            '/app/admin/shift-templates',
          ],
        }),
        ...pick(a.canTimeClock, {
          href: '/app/admin/time',
          label: 'Time clock and payroll',
          icon: 'clock',
        }),
        ...pick(a.canFacility, {
          href: '/app/admin/facility',
          label: 'Facility schedule',
          icon: 'facility',
        }),
        ...pick(a.canTasks, {
          href: '/app/admin/tasks',
          label: 'Tasks and rules',
          icon: 'work',
          covers: ['/app/admin/task-templates', '/app/admin/workflow-rules'],
        }),
        ...pick(a.canForms || a.canChecklists, {
          href: a.canForms ? '/app/admin/forms' : '/app/admin/checklists',
          label: 'Checklists and forms',
          icon: 'checklist',
          covers: ['/app/admin/checklists', '/app/admin/forms'],
        }),
        ...pick(a.canIncidents, {
          href: '/app/admin/incidents',
          label: 'Incident reports',
          icon: 'alert',
          covers: ['/app/admin/incident-choices'],
        }),
        ...pick(a.canAccidents, {
          href: '/app/admin/accidents',
          label: 'Accident reports',
          icon: 'alert',
        }),
        ...pick(a.canMaintenance, {
          href: '/app/admin/maintenance',
          label: 'Maintenance',
          icon: 'wrench',
        }),
        ...pick(a.canEquipment, {
          href: '/app/admin/equipment',
          label: 'Equipment',
          icon: 'wrench',
        }),
        ...pick(a.canLogCategories, {
          href: '/app/admin/log-categories',
          label: 'Daily log',
          icon: 'log',
        }),
        ...pick(a.canHeadcountPoints, {
          href: '/app/admin/headcount-points',
          label: 'Headcounts',
          icon: 'people',
        }),
        ...pick(a.canReadings, {
          href: '/app/admin/readings',
          label: 'Readings',
          icon: 'chart',
        }),
        ...pick(a.canLostFound, {
          href: '/app/admin/lost-found',
          label: 'Lost and found',
          icon: 'search',
        }),
        ...pick(a.canCheckout, {
          href: '/app/admin/checkout',
          label: 'Equipment checkout',
          icon: 'work',
        }),
        ...pick(a.canNotices, {
          href: '/app/admin/notices',
          label: 'Notices and reminders',
          icon: 'megaphone',
          covers: ['/app/admin/reminders'],
        }),
        ...pick(a.canDocuments, {
          href: '/app/admin/documents',
          label: 'Documents',
          icon: 'document',
        }),
        ...pick(a.canRinkLink, {
          href: '/app/admin/rink',
          label: 'RinkReports',
          icon: 'chart',
        }),
        ...pick(a.canBilling, {
          href: '/app/admin/billing',
          label: 'Billing',
          icon: 'document',
        }),
      ],
    },
    {
      label: 'System',
      items: [
        { href: '/app/admin/attention', label: 'All my locations', icon: 'home' },
        ...pick(a.canReportEmails, {
          href: '/app/admin/report-emails',
          label: 'Report emails',
          icon: 'message',
        }),
        ...pick(a.canRetention, {
          href: '/app/admin/retention',
          label: 'Data retention',
          icon: 'document',
        }),
        ...pick(a.canLegalHold, {
          href: '/app/admin/legal-hold',
          label: 'Legal holds',
          icon: 'shield',
        }),
        ...pick(a.canAudit, { href: '/app/admin/audit', label: 'Audit log', icon: 'log' }),
        ...pick(a.canAudit, { href: '/app/admin/jobs', label: 'Failed jobs', icon: 'alert' }),
      ],
    },
  ];
  return groups.filter((g) => g.items.length > 0);
}

/** The href of the menu item to light up for `pathname`: the longest match wins. */
export function activeAdminHref(pathname: string, groups: readonly AdminNavGroup[]): string | null {
  if (pathname === '/app/admin') return '/app/admin';
  let best: { href: string; len: number } | null = null;
  for (const item of groups.flatMap((g) => g.items)) {
    for (const base of [item.href, ...(item.covers ?? [])]) {
      if (
        (pathname === base || pathname.startsWith(`${base}/`)) &&
        (!best || base.length > best.len)
      ) {
        best = { href: item.href, len: base.length };
      }
    }
  }
  return best?.href ?? null;
}
