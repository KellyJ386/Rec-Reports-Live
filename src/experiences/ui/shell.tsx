// The frame around every staff screen: a top bar (where you are working, notifications), a tab
// bar along the bottom on a phone and a side menu on a wide screen. Server component with no
// state: "More" is a <details> sheet, so it works with JavaScript off. Like StaffNav, it only
// chooses which links to show; every page still checks access itself.
import Link from 'next/link';
import type { StaffAccess } from '@/experiences/employee/access';
import { Icon, type IconName } from './icons';

export type NavKey =
  | 'home'
  | 'my-work'
  | 'checklists'
  | 'report'
  | 'maintenance'
  | 'log'
  | 'headcounts'
  | 'facility'
  | 'schedule'
  | 'time'
  | 'notices'
  | 'messages'
  | 'notifications'
  | 'admin';

type NavItem = { key: NavKey; href: string; label: string; icon: IconName };

/** Every staff screen this person may open, in menu order. */
export function staffNavItems(access: StaffAccess, isAdmin: boolean): NavItem[] {
  const items: (NavItem | false)[] = [
    { key: 'home', href: '/app', label: 'Home', icon: 'home' },
    access.schedule && {
      key: 'schedule',
      href: '/app/schedule',
      label: 'Schedule',
      icon: 'calendar',
    },
    access.tasks && { key: 'my-work', href: '/app/my-work', label: 'My work', icon: 'work' },
    access.checklists && {
      key: 'checklists',
      href: '/app/checklists',
      label: 'Checklists',
      icon: 'checklist',
    },
    access.facility && {
      key: 'facility',
      href: '/app/facility',
      label: 'Facility',
      icon: 'facility',
    },
    (access.report || access.maintenanceEdit) && {
      key: 'report',
      href: '/app/report',
      label: 'Report',
      icon: 'alert',
    },
    access.maintenanceEdit && {
      key: 'maintenance',
      href: '/app/maintenance',
      label: 'Maintenance',
      icon: 'wrench',
    },
    access.log && { key: 'log', href: '/app/log', label: 'Log', icon: 'log' },
    access.headcounts && {
      key: 'headcounts',
      href: '/app/headcounts',
      label: 'Headcounts',
      icon: 'people',
    },
    access.timeClock && { key: 'time', href: '/app/time', label: 'My time', icon: 'clock' },
    access.comms && { key: 'notices', href: '/app/notices', label: 'Notices', icon: 'megaphone' },
    access.comms && { key: 'messages', href: '/app/messages', label: 'Messages', icon: 'message' },
    { key: 'notifications', href: '/app/notifications', label: 'Notifications', icon: 'bell' },
    isAdmin && { key: 'admin', href: '/app/admin', label: 'Admin', icon: 'settings' },
  ];
  return items.filter((i): i is NavItem => i !== false);
}

/** The phone's tab bar holds Home and up to three of these, in this order; the rest go in More. */
const TAB_ORDER: NavKey[] = ['schedule', 'my-work', 'checklists', 'facility'];

export function AppShell({
  access,
  isAdmin,
  active,
  orgName,
  unreadNotifications,
  children,
}: {
  access: StaffAccess;
  isAdmin: boolean;
  active: NavKey;
  orgName: string | null;
  /** Shown as a dot with a number on the bell; null or 0 shows none. */
  unreadNotifications?: number | null;
  children: React.ReactNode;
}) {
  const items = staffNavItems(access, isAdmin);
  const home = items[0] as NavItem;
  const tabs = [
    home,
    ...TAB_ORDER.map((k) => items.find((i) => i.key === k)).filter(
      (i): i is NavItem => i !== undefined,
    ),
  ].slice(0, 4);
  const rest = items.filter((i) => !tabs.includes(i));
  const moreActive = rest.some((i) => i.key === active);

  return (
    <div className="min-h-dvh">
      <header className="sticky top-0 z-30 border-b border-line bg-surface/90 backdrop-blur supports-[backdrop-filter]:bg-surface/75">
        <div className="mx-auto flex h-14 max-w-6xl items-center gap-3 px-4">
          <Link href="/app" className="flex min-w-0 items-center gap-2.5 text-ink no-underline">
            <LogoMark />
            <span className="min-w-0 leading-tight">
              <span className="block text-[0.9375rem] font-bold tracking-tight">Rec Reports</span>
              {orgName ? (
                <span className="block truncate text-xs text-muted">{orgName}</span>
              ) : null}
            </span>
          </Link>
          <span className="flex-1" />
          <Link
            href="/app/notifications"
            className="relative grid size-11 place-items-center rounded-full text-ink hover:bg-surface-2"
          >
            <Icon name="bell" className="size-6" />
            <span className="sr-only">
              Notifications
              {unreadNotifications ? `, ${unreadNotifications} unread` : ''}
            </span>
            {unreadNotifications ? (
              <span
                aria-hidden="true"
                className="absolute right-1 top-1 grid min-w-5 place-items-center rounded-full bg-danger px-1 text-[0.6875rem] font-bold leading-5 text-on-strong"
              >
                {unreadNotifications > 99 ? '99+' : unreadNotifications}
              </span>
            ) : null}
          </Link>
        </div>
      </header>

      <div className="mx-auto flex max-w-6xl">
        <nav
          aria-label="Menu"
          className="sticky top-14 hidden h-[calc(100dvh-3.5rem)] w-60 shrink-0 overflow-y-auto border-r border-line px-3 py-4 lg:block"
        >
          <ul className="space-y-0.5">
            {items.map((i) => (
              <li key={i.key}>
                <Link
                  href={i.href}
                  aria-current={i.key === active ? 'page' : undefined}
                  className={`flex min-h-11 items-center gap-3 rounded-xl px-3 text-[0.9375rem] font-medium no-underline ${
                    i.key === active ? 'bg-brand-soft text-brand' : 'text-ink hover:bg-surface-2'
                  }`}
                >
                  <Icon name={i.icon} />
                  {i.label}
                </Link>
              </li>
            ))}
          </ul>
        </nav>

        <main className="min-w-0 flex-1 px-4 pb-28 pt-5 lg:px-8 lg:pb-12">{children}</main>
      </div>

      <nav
        aria-label="Tabs"
        className="fixed inset-x-0 bottom-0 z-30 border-t border-line bg-surface pb-[env(safe-area-inset-bottom)] lg:hidden"
      >
        <ul className="mx-auto flex max-w-lg">
          {tabs.map((i) => (
            <li key={i.key} className="flex-1">
              <TabLink item={i} active={i.key === active} />
            </li>
          ))}
          {rest.length > 0 ? (
            <li className="flex-1">
              <details className="group">
                <summary
                  className={`flex h-16 cursor-pointer list-none flex-col items-center justify-center gap-1 text-[0.6875rem] font-semibold [&::-webkit-details-marker]:hidden ${
                    moreActive ? 'text-brand' : 'text-muted'
                  }`}
                >
                  <Icon name="more" className="size-6" />
                  More
                </summary>
                <div className="fixed inset-x-0 bottom-[calc(4rem+env(safe-area-inset-bottom))] max-h-[70dvh] overflow-y-auto rounded-t-2xl border-t border-line bg-surface p-3 shadow-[0_-8px_24px_rgb(0_0_0/0.12)]">
                  <ul className="grid grid-cols-3 gap-2">
                    {rest.map((i) => (
                      <li key={i.key}>
                        <Link
                          href={i.href}
                          aria-current={i.key === active ? 'page' : undefined}
                          className={`flex h-20 flex-col items-center justify-center gap-1.5 rounded-xl text-xs font-semibold no-underline ${
                            i.key === active ? 'bg-brand-soft text-brand' : 'bg-surface-2 text-ink'
                          }`}
                        >
                          <Icon name={i.icon} className="size-6" />
                          {i.label}
                        </Link>
                      </li>
                    ))}
                  </ul>
                </div>
              </details>
            </li>
          ) : null}
        </ul>
      </nav>
    </div>
  );
}

function TabLink({ item, active }: { item: NavItem; active: boolean }) {
  return (
    <Link
      href={item.href}
      aria-current={active ? 'page' : undefined}
      className={`flex h-16 flex-col items-center justify-center gap-1 text-[0.6875rem] font-semibold no-underline ${
        active ? 'text-brand' : 'text-muted'
      }`}
    >
      <span
        className={`grid h-7 w-12 place-items-center rounded-full ${active ? 'bg-brand-soft' : ''}`}
      >
        <Icon name={item.icon} className="size-6" />
      </span>
      {item.label}
    </Link>
  );
}

/** The Rec Reports mark: a check inside a rounded square, in the brand colour. */
export function LogoMark({ className = 'size-9' }: { className?: string }) {
  return (
    <svg viewBox="0 0 36 36" aria-hidden="true" className={`shrink-0 ${className}`}>
      <rect width="36" height="36" rx="10" fill="var(--brand)" />
      <path
        d="M11 9.5h8.5a5.5 5.5 0 0 1 0 11H11zM18 20.5l6.5 7"
        fill="none"
        stroke="var(--on-brand)"
        strokeWidth="3.2"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
      <path d="M11 9.5v18" stroke="var(--on-brand)" strokeWidth="3.2" strokeLinecap="round" />
    </svg>
  );
}

/** Page title with an optional line under it and buttons on the right. */
export function PageHeader({
  title,
  subtitle,
  actions,
}: {
  title: string;
  subtitle?: React.ReactNode;
  actions?: React.ReactNode;
}) {
  return (
    <div className="mb-5 flex flex-wrap items-end justify-between gap-3">
      <div className="min-w-0">
        <h1 className="text-2xl font-bold tracking-tight">{title}</h1>
        {subtitle ? <p className="mt-0.5 text-sm text-muted">{subtitle}</p> : null}
      </div>
      {actions ? <div className="flex gap-2">{actions}</div> : null}
    </div>
  );
}

export function SectionTitle({ children, id }: { children: React.ReactNode; id?: string }) {
  return (
    <h2 id={id} className="mb-2.5 text-xs font-bold uppercase tracking-wider text-muted">
      {children}
    </h2>
  );
}

/** A plain status line after an action ("Booked."), in green. */
export function StatusNote({ children }: { children: React.ReactNode }) {
  return (
    <p role="status" className="mb-4 rounded-xl bg-ok-soft px-4 py-3 text-sm font-semibold text-ok">
      {children}
    </p>
  );
}

export function AlertNote({ children }: { children: React.ReactNode }) {
  return (
    <p
      role="alert"
      className="mb-4 rounded-xl bg-danger-soft px-4 py-3 text-sm font-semibold text-danger"
    >
      {children}
    </p>
  );
}
