import Link from 'next/link';
import { notFound } from 'next/navigation';
import { getAdminAccess } from '@/experiences/admin/access';
import { requireStaffArea } from '@/experiences/employee/access';
import { openRoute, stepParts } from '@/experiences/help/cards';
import { AUDIENCE_TITLES, findVisibleCard } from '@/experiences/help/filter';
import { Icon } from '@/experiences/ui/icons';
import { PageHeader } from '@/experiences/ui/shell';

export const metadata = { title: 'Help | Rec Reports' };
export const dynamic = 'force-dynamic';

function Step({ text }: { text: string }) {
  return (
    <>
      {stepParts(text).map((p, i) =>
        p.label ? (
          <strong key={i} className="font-semibold">
            {p.text}
          </strong>
        ) : (
          <span key={i}>{p.text}</span>
        ),
      )}
    </>
  );
}

// One how-to card. A card about a screen this person cannot reach answers 404, like the screen.
export default async function HelpCardPage({ params }: { params: Promise<{ slug: string }> }) {
  const { slug } = await params;
  const { orgId, access } = await requireStaffArea();
  const admin = await getAdminAccess(orgId);
  const card = findVisibleCard(slug, { staff: access, admin });
  if (!card) notFound();
  const open = openRoute(card);
  return (
    <main className="mx-auto max-w-2xl">
      <p className="mb-3">
        <Link
          href="/app/help"
          className="inline-flex min-h-11 items-center gap-1 font-semibold no-underline"
        >
          <Icon name="chevronLeft" className="size-4" />
          All help
        </Link>
      </p>
      <PageHeader
        title={card.title}
        subtitle={`${AUDIENCE_TITLES[card.audience]}. ${card.summary}`}
      />
      <ol className="card mb-5 divide-y divide-line overflow-hidden">
        {card.steps.map((s, i) => (
          <li key={i} className="flex gap-3 px-4 py-3">
            <span
              aria-hidden="true"
              className="grid size-7 shrink-0 place-items-center rounded-full bg-brand-soft text-sm font-bold text-brand"
            >
              {i + 1}
            </span>
            <span className="min-w-0 flex-1 pt-0.5">
              <Step text={s} />
            </span>
          </li>
        ))}
      </ol>
      {card.note ? (
        <p className="mb-5 rounded-xl bg-warn-soft px-4 py-3 text-sm font-semibold text-warn">
          <Step text={card.note} />
        </p>
      ) : null}
      {open ? (
        <Link href={open} className="btn btn-primary">
          Go there
        </Link>
      ) : null}
    </main>
  );
}
