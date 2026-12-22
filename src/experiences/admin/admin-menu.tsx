'use client';

// The admin area's menu: a button that opens every admin screen this person may use, in groups,
// and names the screen you are on. Client only to read the address and close after a tap.
import Link from 'next/link';
import { usePathname } from 'next/navigation';
import { useEffect, useRef } from 'react';
import { Icon } from '@/experiences/ui/icons';

import { activeAdminHref, type AdminNavGroup } from './admin-nav';

function current(pathname: string, groups: readonly AdminNavGroup[]) {
  const href = activeAdminHref(pathname, groups);
  return groups.flatMap((g) => g.items).find((i) => i.href === href) ?? null;
}

export function AdminMenu({ orgName, groups }: { orgName: string; groups: AdminNavGroup[] }) {
  const pathname = usePathname();
  const here = current(pathname, groups);
  const ref = useRef<HTMLDetailsElement>(null);
  useEffect(() => {
    if (ref.current) ref.current.open = false;
  }, [pathname]);
  return (
    <div className="mb-5">
      <div className="mb-3 flex items-center gap-2 text-sm text-muted">
        <Link href="/app/admin" className="font-semibold no-underline">
          Admin
        </Link>
        <Icon name="chevronRight" className="size-4" />
        <span className="truncate">{here ? here.label : orgName}</span>
      </div>
      <details ref={ref} className="card group lg:hidden">
        <summary className="flex min-h-12 cursor-pointer list-none items-center gap-3 px-4 font-semibold [&::-webkit-details-marker]:hidden">
          <Icon name="more" />
          <span className="flex-1">Admin menu</span>
          <Icon
            name="chevronRight"
            className="size-5 text-muted transition-transform group-open:rotate-90"
          />
        </summary>
        <nav
          aria-label="Admin"
          className="grid gap-x-6 gap-y-4 border-t border-line p-4 sm:grid-cols-2 lg:grid-cols-3"
        >
          {groups.map((g) => (
            <div key={g.label}>
              <p className="mb-1 text-xs font-bold uppercase tracking-wider text-muted">
                {g.label}
              </p>
              <ul className="space-y-0.5">
                {g.items.map((l) => (
                  <li key={l.href}>
                    <Link
                      href={l.href}
                      aria-current={here?.href === l.href ? 'page' : undefined}
                      className={`flex min-h-10 items-center rounded-lg px-2 text-[0.9375rem] no-underline ${
                        here?.href === l.href
                          ? 'bg-brand-soft font-semibold text-brand'
                          : 'text-ink hover:bg-surface-2'
                      }`}
                    >
                      {l.label}
                    </Link>
                  </li>
                ))}
              </ul>
            </div>
          ))}
        </nav>
      </details>
    </div>
  );
}
