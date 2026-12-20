'use client';

// A row of pill links between the screens of one area (My schedule, Open shifts, ...), the one
// you are on filled in. Scrolls sideways on a phone.
import Link from 'next/link';
import { usePathname } from 'next/navigation';

export function SubNav({
  label,
  links,
}: {
  label: string;
  links: { href: string; label: string }[];
}) {
  const pathname = usePathname();
  return (
    <nav aria-label={label} className="-mx-4 mb-5 overflow-x-auto px-4">
      <ul className="flex gap-2">
        {links.map((l) => {
          const here = pathname === l.href;
          return (
            <li key={l.href} className="shrink-0">
              <Link
                href={l.href}
                aria-current={here ? 'page' : undefined}
                className={`flex min-h-10 items-center rounded-full px-4 text-sm font-semibold no-underline ${
                  here
                    ? 'bg-ink text-surface'
                    : 'border border-line bg-surface text-ink hover:bg-surface-2'
                }`}
              >
                {l.label}
              </Link>
            </li>
          );
        })}
      </ul>
    </nav>
  );
}
