import Link from 'next/link';
import { getAdminAccess } from '@/experiences/admin/access';
import { requireStaffArea } from '@/experiences/employee/access';
import { groupByAudience, visibleCards } from '@/experiences/help/filter';
import { Icon } from '@/experiences/ui/icons';
import { PageHeader, SectionTitle } from '@/experiences/ui/shell';

export const metadata = { title: 'Help | Rec Reports' };
export const dynamic = 'force-dynamic';

// How-to cards for the screens this person can reach, from the same access flags as the menu.
export default async function HelpPage() {
  const { orgId, access } = await requireStaffArea();
  const admin = await getAdminAccess(orgId);
  const groups = groupByAudience(visibleCards({ staff: access, admin }));
  return (
    <main className="mx-auto max-w-2xl">
      <PageHeader title="Help" subtitle="Short how-to steps for the screens you use." />
      {groups.map((g) => (
        <section key={g.audience} aria-labelledby={`help-${g.audience}`} className="mb-6">
          <SectionTitle id={`help-${g.audience}`}>{g.title}</SectionTitle>
          <ul className="card divide-y divide-line overflow-hidden">
            {g.cards.map((c) => (
              <li key={c.slug}>
                <Link
                  href={`/app/help/${c.slug}`}
                  className="flex min-h-16 items-center gap-3 px-4 py-3 text-ink no-underline hover:bg-surface-2"
                >
                  <span className="min-w-0 flex-1">
                    <span className="block font-semibold">{c.title}</span>
                    <span className="block text-sm text-muted">{c.summary}</span>
                  </span>
                  <Icon name="chevronRight" className="size-5 text-muted" />
                </Link>
              </li>
            ))}
          </ul>
        </section>
      ))}
      <p className="text-sm text-muted">
        Something missing or not like your screen? Ask your manager.
      </p>
    </main>
  );
}
