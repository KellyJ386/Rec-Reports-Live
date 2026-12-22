'use client';

// The tab bar of one module console in the admin area (as in Rink Reports Pro: Schedule,
// Requests, Setup, ...). A tab lights up on its own screen and on the screens it covers; a count
// shows as a badge. Scrolls sideways on a phone.
import Link from 'next/link';
import { usePathname } from 'next/navigation';

export type ConsoleTab = {
  href: string;
  label: string;
  /** Other screens that light this tab up. */
  covers?: string[];
  /** A badge, such as requests waiting. Null or 0 shows none. */
  count?: number | null;
};

/** The href of the tab for `pathname`: exact matches first, then the longest covered prefix. */
export function activeConsoleTab(pathname: string, tabs: readonly ConsoleTab[]): string | null {
  const exact = tabs.find((t) => t.href === pathname);
  if (exact) return exact.href;
  let best: { href: string; len: number } | null = null;
  for (const t of tabs) {
    for (const base of [t.href, ...(t.covers ?? [])]) {
      if (pathname.startsWith(`${base}/`) || pathname === base) {
        if (!best || base.length > best.len) best = { href: t.href, len: base.length };
      }
    }
  }
  return best?.href ?? null;
}

export function ConsoleTabs({ label, tabs }: { label: string; tabs: ConsoleTab[] }) {
  const here = activeConsoleTab(usePathname(), tabs);
  return (
    <nav aria-label={label} className="-mx-4 mb-5 overflow-x-auto border-b border-line px-4">
      <ul className="flex gap-1">
        {tabs.map((t) => {
          const on = t.href === here;
          return (
            <li key={t.href} className="shrink-0">
              <Link
                href={t.href}
                aria-current={on ? 'page' : undefined}
                className={`-mb-px flex min-h-11 items-center gap-2 border-b-2 px-3 text-sm font-semibold no-underline ${
                  on ? 'border-brand text-brand' : 'border-transparent text-muted hover:text-ink'
                }`}
              >
                {t.label}
                {t.count ? (
                  <span className="grid min-w-5 place-items-center rounded-full bg-danger px-1.5 text-[0.6875rem] font-bold leading-5 text-on-strong">
                    {t.count > 99 ? '99+' : t.count}
                  </span>
                ) : null}
              </Link>
            </li>
          );
        })}
      </ul>
    </nav>
  );
}
