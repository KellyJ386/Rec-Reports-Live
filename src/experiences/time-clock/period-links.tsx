// The pay periods as pills: the one shown is filled, the others are links.
import Link from 'next/link';
import { periodLabel, type PayPeriod } from '@/domains/time-clock';
import { buildHref } from '@/lib/paging';

export function PeriodLinks({
  periods,
  selected,
  path,
  params = {},
}: {
  periods: readonly PayPeriod[];
  selected: string;
  path: string;
  params?: Record<string, string | undefined>;
}) {
  return (
    <nav aria-label="Pay period" className="-mx-4 mb-4 overflow-x-auto px-4">
      <ul className="flex gap-2">
        {periods.map((p) => (
          <li key={p.starts_on} className="shrink-0">
            {p.starts_on === selected ? (
              <span
                aria-current="page"
                className="flex min-h-9 items-center rounded-full bg-ink px-3.5 text-sm font-semibold text-surface"
              >
                {periodLabel(p.starts_on, p.ends_on)}
                {p.is_current ? ' (now)' : ''}
              </span>
            ) : (
              <Link
                href={buildHref(path, { ...params, period: p.starts_on })}
                className="flex min-h-9 items-center rounded-full border border-line bg-surface px-3.5 text-sm font-semibold text-ink no-underline hover:bg-surface-2"
              >
                {periodLabel(p.starts_on, p.ends_on)}
              </Link>
            )}
          </li>
        ))}
      </ul>
    </nav>
  );
}
