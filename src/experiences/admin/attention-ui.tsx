// The "Needs attention" count tiles, shared by the admin home and "All my locations".
import Link from 'next/link';
import type { AttentionItem } from './attention';

export function AttentionGrid({ items }: { items: readonly AttentionItem[] }) {
  return (
    <ul className="grid grid-cols-2 gap-3 sm:grid-cols-3">
      {items.map((i) => (
        <li key={i.key}>
          <Link
            href={i.href}
            className="card flex h-full flex-col gap-1 p-4 text-ink no-underline hover:bg-surface-2"
          >
            <span
              className={`text-3xl font-bold tabular-nums tracking-tight ${
                i.count > 0 ? 'text-danger' : 'text-muted'
              }`}
            >
              {i.count}
            </span>
            <span className="text-sm font-semibold">{i.label}</span>
          </Link>
        </li>
      ))}
    </ul>
  );
}
