import Link from 'next/link';
import { Icon, type IconName } from '@/experiences/ui/icons';
import { notFound } from 'next/navigation';
import { requireStaffArea } from '@/experiences/employee/access';

export const metadata = { title: 'Report | Rec Reports' };

export default async function ReportLandingPage() {
  const { access } = await requireStaffArea();
  if (!access.report && !access.maintenanceEdit) notFound();
  return (
    <main>
      <h1>Report</h1>
      <p>What happened?</p>
      <ul className="grid gap-3 sm:grid-cols-3">
        {access.incidentsEdit ? (
          <li>
            <ReportTile
              href="/app/incidents/new"
              icon="alert"
              tone="bg-warn-soft text-warn"
              title="Report an incident"
              text="Something went wrong or was unsafe, and nobody needs first aid."
            />
          </li>
        ) : null}
        {access.accidentsEdit ? (
          <li>
            <ReportTile
              href="/app/accidents/new"
              icon="people"
              tone="bg-danger-soft text-danger"
              title="Report an accident"
              text="Someone was hurt."
            />
          </li>
        ) : null}
        {access.maintenanceEdit ? (
          <li>
            <ReportTile
              href="/app/report/problem"
              icon="wrench"
              tone="bg-brand-soft text-brand"
              title="Report a problem"
              text="Something is broken or needs fixing."
            />
          </li>
        ) : null}
      </ul>
      {access.maintenanceEdit ? (
        <p>
          <Link href="/app/maintenance">My problem reports and work orders</Link>
        </p>
      ) : null}
      {access.incidentsEdit ? (
        <p>
          <Link href="/app/incidents">My reports</Link>
        </p>
      ) : null}
    </main>
  );
}

function ReportTile({
  href,
  icon,
  tone,
  title,
  text,
}: {
  href: string;
  icon: IconName;
  tone: string;
  title: string;
  text: string;
}) {
  return (
    <Link
      href={href}
      className="card flex h-full items-start gap-3 p-4 text-ink no-underline hover:bg-surface-2 sm:flex-col"
    >
      <span className={`grid size-12 shrink-0 place-items-center rounded-2xl ${tone}`}>
        <Icon name={icon} className="size-6" />
      </span>
      <span>
        <span className="block text-lg font-bold">{title}</span>
        <span className="mt-0.5 block text-sm text-muted">{text}</span>
      </span>
    </Link>
  );
}
