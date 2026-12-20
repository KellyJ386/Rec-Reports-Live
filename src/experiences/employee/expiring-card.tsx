// The person's own qualifications that expire soon (or did in the last 30 days), on Home
// (slice 7b). Their own data only (my_expiring_qualifications); nothing about anyone else.
import { expiresLabel, expiryTone } from '@/lib/expiry-text';
import { Icon } from '@/experiences/ui/icons';

export type MyExpiringItem = {
  id: string;
  name: string;
  daysLeft: number;
};

export function ExpiringCard({ items }: { items: MyExpiringItem[] }) {
  if (items.length === 0) return null;
  return (
    <section aria-labelledby="home-expiring" className="card mb-6 p-4">
      <h2
        id="home-expiring"
        className="mb-2 flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-muted"
      >
        <Icon name="shield" className="size-4" />
        Your certifications
      </h2>
      <ul className="divide-y divide-line">
        {items.map((q) => {
          const tone = expiryTone(q.daysLeft);
          return (
            <li key={q.id} className="flex items-center justify-between gap-3 py-2">
              <span className="font-semibold">{q.name}</span>
              <span
                className={
                  tone === 'expired'
                    ? 'rounded-full bg-danger-soft px-2.5 py-0.5 text-sm font-semibold text-danger'
                    : tone === 'soon'
                      ? 'rounded-full bg-warn-soft px-2.5 py-0.5 text-sm font-semibold text-warn'
                      : 'text-sm text-muted'
                }
              >
                {expiresLabel(q.daysLeft)}
              </span>
            </li>
          );
        })}
      </ul>
      <p className="mt-2 text-sm text-muted">Renew before the last day and tell your manager.</p>
    </section>
  );
}
