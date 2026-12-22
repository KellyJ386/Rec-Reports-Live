'use client';

// The links of the AppShell: the side menu on a wide screen and the tab bar on a phone. Client
// only to mark the screen you are on (from the address) and to close the More sheet after a tap.
import Link from 'next/link';
import { usePathname } from 'next/navigation';
import { useEffect, useRef } from 'react';
import { Icon, type IconName } from './icons';
import { activeAdminHref, type AdminNavGroup } from '@/experiences/admin/admin-nav';

export type NavLink = { key: string; href: string; label: string; icon: IconName };

/** The link for the screen at this path: the longest href it starts with ("/app" only exactly). */
export function activeKey(pathname: string, items: readonly NavLink[]): string | null {
  let best: NavLink | null = null;
  for (const i of items) {
    const hit =
      i.href === '/app'
        ? pathname === '/app'
        : pathname === i.href || pathname.startsWith(`${i.href}/`);
    if (hit && (!best || i.href.length > best.href.length)) best = i;
  }
  // The incident and accident screens and the problem form belong to Report.
  if (!best && /^\/app\/(incidents|accidents)(\/|$)/.test(pathname)) {
    best = items.find((i) => i.key === 'report') ?? null;
  }
  return best?.key ?? null;
}

export function SideNav({
  items,
  adminGroups,
}: {
  items: NavLink[];
  /** In the admin area the side menu becomes the admin menu (Setup, Module admin, System). */
  adminGroups?: AdminNavGroup[];
}) {
  const pathname = usePathname();
  const active = activeKey(pathname, items);
  if (adminGroups && adminGroups.length > 0 && /^\/app\/admin(\/|$)/.test(pathname)) {
    return <AdminSideNav groups={adminGroups} pathname={pathname} />;
  }
  return (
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
  );
}

export function TabBar({ tabs, rest }: { tabs: NavLink[]; rest: NavLink[] }) {
  const pathname = usePathname();
  const active = activeKey(pathname, [...tabs, ...rest]);
  const more = useRef<HTMLDetailsElement>(null);
  useEffect(() => {
    if (more.current) more.current.open = false;
  }, [pathname]);
  const moreActive = rest.some((i) => i.key === active);
  return (
    <ul className="mx-auto flex max-w-lg">
      {tabs.map((i) => (
        <li key={i.key} className="flex-1">
          <Link
            href={i.href}
            aria-current={i.key === active ? 'page' : undefined}
            className={`flex h-16 flex-col items-center justify-center gap-1 text-[0.6875rem] font-semibold no-underline ${
              i.key === active ? 'text-brand' : 'text-muted'
            }`}
          >
            <span
              className={`grid h-7 w-12 place-items-center rounded-full ${
                i.key === active ? 'bg-brand-soft' : ''
              }`}
            >
              <Icon name={i.icon} className="size-6" />
            </span>
            {i.label}
          </Link>
        </li>
      ))}
      {rest.length > 0 ? (
        <li className="flex-1">
          <details ref={more}>
            <summary
              className={`flex h-16 cursor-pointer list-none flex-col items-center justify-center gap-1 text-[0.6875rem] font-semibold [&::-webkit-details-marker]:hidden ${
                moreActive ? 'text-brand' : 'text-muted'
              }`}
            >
              <span
                className={`grid h-7 w-12 place-items-center rounded-full ${
                  moreActive ? 'bg-brand-soft' : ''
                }`}
              >
                <Icon name="more" className="size-6" />
              </span>
              More
            </summary>
            <div className="fixed inset-x-0 bottom-[calc(4rem+env(safe-area-inset-bottom))] max-h-[70dvh] overflow-y-auto rounded-t-2xl border-t border-line bg-surface p-3 shadow-[0_-8px_24px_rgb(0_0_0/0.12)]">
              <ul className="grid grid-cols-3 gap-2">
                {rest.map((i) => (
                  <li key={i.key}>
                    <Link
                      href={i.href}
                      aria-current={i.key === active ? 'page' : undefined}
                      className={`flex h-20 flex-col items-center justify-center gap-1.5 rounded-xl text-center text-xs font-semibold no-underline ${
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
  );
}

export function AdminSideNav({ groups, pathname }: { groups: AdminNavGroup[]; pathname: string }) {
  const here = activeAdminHref(pathname, groups);
  const row = (href: string, label: string, icon: IconName) => (
    <Link
      href={href}
      aria-current={href === here ? 'page' : undefined}
      className={`flex min-h-10 items-center gap-3 rounded-xl px-3 text-[0.9375rem] font-medium no-underline ${
        href === here ? 'bg-brand-soft text-brand' : 'text-ink hover:bg-surface-2'
      }`}
    >
      <Icon name={icon} className="size-[1.125rem]" />
      {label}
    </Link>
  );
  return (
    <div className="space-y-5">
      <ul className="space-y-0.5">
        <li>
          <Link
            href="/app"
            className="flex min-h-10 items-center gap-2 rounded-xl px-3 text-sm font-semibold text-muted no-underline hover:bg-surface-2"
          >
            <Icon name="chevronLeft" className="size-4" />
            Back to the staff app
          </Link>
        </li>
        <li>{row('/app/admin', 'Admin home', 'home')}</li>
      </ul>
      {groups.map((g) => (
        <div key={g.label}>
          <p className="mb-1 px-3 text-xs font-bold uppercase tracking-wider text-muted">
            {g.label}
          </p>
          <ul className="space-y-0.5">
            {g.items.map((i) => (
              <li key={i.href}>{row(i.href, i.label, i.icon)}</li>
            ))}
          </ul>
        </div>
      ))}
    </div>
  );
}
