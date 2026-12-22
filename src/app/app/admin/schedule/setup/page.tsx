import Link from 'next/link';
import { requireAdminArea } from '@/experiences/admin/access';
import { ScheduleConsole } from '@/experiences/schedule/admin-console';
import { Icon, type IconName } from '@/experiences/ui/icons';

export const metadata = { title: 'Scheduling setup | Rec Reports' };

// Setup of the Staff scheduling console (as in Rink Reports Pro): what you set once, in the order
// you need it. Each card opens its own screen, which checks access itself.
export default async function ScheduleSetupPage() {
  const { orgId, access } = await requireAdminArea();
  const cards: { show: boolean; href: string; title: string; text: string; icon: IconName }[] = [
    {
      show: access.canScheduleAdmin,
      href: '/app/admin/positions',
      title: 'Positions',
      text: 'The jobs people are scheduled for, such as Front desk or Lifeguard.',
      icon: 'user',
    },
    {
      show: access.canScheduleAdmin || access.canCertifications,
      href: '/app/admin/qualifications',
      title: 'Qualifications',
      text: 'Certifications a position needs, who holds them, and when they run out.',
      icon: 'shield',
    },
    {
      show: access.canSchedule,
      href: '/app/admin/shift-templates',
      title: 'Shift templates',
      text: 'A week of shifts you can copy onto any schedule.',
      icon: 'calendar',
    },
    {
      show: access.isOrgAdmin,
      href: '/app/admin/settings',
      title: 'Scheduling settings',
      text: 'Week start, swaps without a manager, and first come open shifts.',
      icon: 'settings',
    },
    {
      show: access.canPeople,
      href: '/app/admin/people',
      title: 'People',
      text: 'Who can be scheduled at each location.',
      icon: 'people',
    },
    {
      show: access.canTimeClock,
      href: '/app/admin/time/settings',
      title: 'Time clock settings',
      text: 'Pay periods, overtime and where people may clock in.',
      icon: 'clock',
    },
  ];
  const shown = cards.filter((c) => c.show);
  return (
    <main>
      <ScheduleConsole orgId={orgId} canRequests={access.canScheduleRequests} />
      <p className="mb-4 text-sm text-muted">Set these once. Then build each week on Schedule.</p>
      {shown.length === 0 ? <p>You do not have any scheduling setup screens.</p> : null}
      <ul className="grid gap-3 sm:grid-cols-2">
        {shown.map((c) => (
          <li key={c.href}>
            <Link
              href={c.href}
              className="card flex h-full items-start gap-3 p-4 text-ink no-underline hover:bg-surface-2"
            >
              <span className="grid size-10 shrink-0 place-items-center rounded-xl bg-brand-soft text-brand">
                <Icon name={c.icon} />
              </span>
              <span>
                <span className="block font-semibold">{c.title}</span>
                <span className="block text-sm text-muted">{c.text}</span>
              </span>
            </Link>
          </li>
        ))}
      </ul>
    </main>
  );
}
