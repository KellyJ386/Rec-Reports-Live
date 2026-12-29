// The frame around every screen under /app: a top bar (where you are working, notifications), a
// tab bar along the bottom on a phone and a side menu on a wide screen. "More" is a <details>
// sheet, so it works with JavaScript off. It only chooses which links to show; every page still
// checks access itself.
import Link from 'next/link';
import type { StaffAccess } from '@/experiences/employee/access';
import { Icon, type IconName } from './icons';
import { SideNav, TabBar } from './shell-nav';
import type { AdminNavGroup } from '@/experiences/admin/admin-nav';

export type NavKey =
  | 'home'
  | 'my-work'
  | 'checklists'
  | 'report'
  | 'maintenance'
  | 'log'
  | 'headcounts'
  | 'readings'
  | 'lost-found'
  | 'rink'
  | 'checkout'
  | 'facility'
  | 'schedule'
  | 'time'
  | 'documents'
  | 'reports'
  | 'notices'
  | 'messages'
  | 'notifications'
  | 'admin'
  | 'help';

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
    access.readings && {
      key: 'readings',
      href: '/app/readings',
      label: 'Readings',
      icon: 'checklist',
    },
    access.checkout && {
      key: 'checkout',
      href: '/app/checkout',
      label: 'Checkout',
      icon: 'work',
    },
    access.rink && { key: 'rink', href: '/app/rink', label: 'Rink', icon: 'chart' },
    access.lostFound && {
      key: 'lost-found',
      href: '/app/lost-found',
      label: 'Lost and found',
      icon: 'search',
    },
    access.timeClock && { key: 'time', href: '/app/time', label: 'My time', icon: 'clock' },
    access.documents && {
      key: 'documents',
      href: '/app/documents',
      label: 'Documents',
      icon: 'document',
    },
    access.reports && { key: 'reports', href: '/app/reports', label: 'Reports', icon: 'chart' },
    access.comms && { key: 'notices', href: '/app/notices', label: 'Notices', icon: 'megaphone' },
    access.comms && { key: 'messages', href: '/app/messages', label: 'Messages', icon: 'message' },
    { key: 'notifications', href: '/app/notifications', label: 'Notifications', icon: 'bell' },
    isAdmin && { key: 'admin', href: '/app/admin', label: 'Admin', icon: 'settings' },
    // Last, for everyone: the how-to cards (src/experiences/help), filtered on the page itself.
    { key: 'help', href: '/app/help', label: 'Help', icon: 'help' },
  ];
  return items.filter((i): i is NavItem => i !== false);
}

/** The phone's tab bar holds Home and up to three of these, in this order; the rest go in More. */
const TAB_ORDER: NavKey[] = ['schedule', 'my-work', 'checklists', 'facility'];

/**
 * The frame of every screen under /app (src/app/app/layout.tsx). Pages keep their own <main>;
 * the frame marks the screen you are on from the address.
 */
export function AppShell({
  access,
  isAdmin,
  orgName,
  unreadNotifications,
  adminGroups,
  children,
}: {
  access: StaffAccess;
  isAdmin: boolean;
  /** The admin menu, shown in the side menu while on an admin screen. */
  adminGroups?: AdminNavGroup[];
  orgName: string | null;
  /** Shown as a number on the bell; null or 0 shows none. */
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

  return (
    <div className="min-h-dvh">
      <a
        href="#content"
        className="sr-only focus:not-sr-only focus:fixed focus:left-2 focus:top-2 focus:z-50 focus:rounded-lg focus:bg-surface focus:p-2"
      >
        Skip to content
      </a>
      <header className="sticky top-0 z-30 border-b border-line bg-surface/90 backdrop-blur supports-[backdrop-filter]:bg-surface/75">
        <div className="mx-auto flex h-14 max-w-7xl items-center gap-3 px-4">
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

      <div className="mx-auto flex max-w-7xl">
        <nav
          aria-label="Menu"
          className="sticky top-14 hidden h-[calc(100dvh-3.5rem)] w-60 shrink-0 overflow-y-auto border-r border-line px-3 py-4 lg:block"
        >
          <SideNav items={items} adminGroups={adminGroups} />
        </nav>

        <div id="content" className="content min-w-0 flex-1 px-4 pb-28 pt-5 lg:px-8 lg:pb-12">
          {children}
        </div>
      </div>

      <nav
        aria-label="Tabs"
        className="fixed inset-x-0 bottom-0 z-30 border-t border-line bg-surface pb-[env(safe-area-inset-bottom)] lg:hidden"
      >
        <TabBar tabs={tabs} rest={rest} />
      </nav>
    </div>
  );
}

/** For screens shown before the menu applies (the second sign-in step): logo and content. */
export function PlainFrame({ children }: { children: React.ReactNode }) {
  return (
    <div className="min-h-dvh">
      <header className="border-b border-line bg-surface">
        <div className="mx-auto flex h-14 max-w-2xl items-center gap-2.5 px-4">
          <LogoMark />
          <span className="text-[0.9375rem] font-bold tracking-tight">Rec Reports</span>
        </div>
      </header>
      <div id="content" className="content mx-auto max-w-2xl px-4 py-6">
        {children}
      </div>
    </div>
  );
}

/** The Rec Reports mark: an R in a rounded square, in the brand colour. */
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
