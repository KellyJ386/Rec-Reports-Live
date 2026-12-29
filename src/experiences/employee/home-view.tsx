// The look of the staff home screen (/app). The page loads the counts; this only lays them out:
// the time clock first, then the next shift, what is waiting for the person, quick actions and
// their account. A count that could not be read is null and is left out, never shown as zero.
import Link from 'next/link';
import { Icon, type IconName } from '@/experiences/ui/icons';
import { SectionTitle } from '@/experiences/ui/shell';
import type { StaffAccess } from './access';

export type HomeCounts = {
  openTasks: number | null;
  openChecklists: number | null;
  toConfirm: number | null;
  unreadMessages: number | null;
};

export type NextShift =
  { kind: 'none' } | { kind: 'shift'; when: string; zone: string } | { kind: 'unknown' };

export function HomeView({
  access,
  counts,
  nextShift,
  greeting,
  email,
  isPlatformAdmin,
  hasAdmin,
  clock,
  queue,
  expiring,
  account,
}: {
  access: StaffAccess | null;
  counts: HomeCounts;
  nextShift: NextShift;
  greeting: string;
  email: string | null;
  isPlatformAdmin: boolean;
  hasAdmin: boolean;
  /** The time clock block, or null. */
  clock: React.ReactNode;
  /** The offline banner and queue, or null. */
  queue: React.ReactNode;
  /** The person's own expiring certifications, or null. */
  expiring?: React.ReactNode;
  /** Organization, roles and sign out. */
  account: React.ReactNode;
}) {
  const waiting: TileProps[] = access
    ? (
        [
          access.tasks && {
            href: '/app/my-work',
            icon: 'work',
            label: 'My work',
            count: counts.openTasks,
            unit: (n: number) => (n === 1 ? 'open task' : 'open tasks'),
          },
          access.checklists && {
            href: '/app/checklists',
            icon: 'checklist',
            label: 'Checklists',
            count: counts.openChecklists,
            unit: () => 'open now',
          },
          access.comms && {
            href: '/app/notices',
            icon: 'megaphone',
            label: 'Notices',
            count: counts.toConfirm,
            unit: () => 'to confirm',
          },
          access.comms && {
            href: '/app/messages',
            icon: 'message',
            label: 'Messages',
            count: counts.unreadMessages,
            unit: () => 'unread',
          },
        ] as (TileProps | false)[]
      ).filter((t): t is TileProps => t !== false)
    : [];

  const quick: QuickProps[] = access
    ? (
        [
          access.report && {
            href: '/app/report',
            icon: 'alert',
            label: 'Report an incident',
            hint: 'or an accident',
            tone: 'danger',
          },
          access.maintenanceEdit && {
            href: '/app/report/problem',
            icon: 'wrench',
            label: 'Report a problem',
            hint: 'Something broken',
            tone: 'warn',
          },
          access.log && {
            href: '/app/log',
            icon: 'log',
            label: 'Daily log',
            hint: 'Entries and handoffs',
            tone: 'brand',
          },
          access.headcounts && {
            href: '/app/headcounts',
            icon: 'people',
            label: 'Headcount',
            hint: 'Count people in a space',
            tone: 'brand',
          },
          access.facility && {
            href: '/app/facility',
            icon: 'facility',
            label: 'Facility',
            hint: 'Bookings by space',
            tone: 'brand',
          },
          access.timeClock && {
            href: '/app/time',
            icon: 'clock',
            label: 'My time',
            hint: 'Last 14 days',
            tone: 'brand',
          },
          access.maintenanceEdit && {
            href: '/app/maintenance',
            icon: 'wrench',
            label: 'Maintenance',
            hint: 'My reports and work orders',
            tone: 'brand',
          },
          access.documents && {
            href: '/app/documents',
            icon: 'document',
            label: 'Documents',
            hint: 'Plans, policies and permits',
            tone: 'brand',
          },
        ] as (QuickProps | false)[]
      ).filter((q): q is QuickProps => q !== false)
    : [];

  return (
    <div className="mx-auto max-w-2xl">
      <div className="mb-5">
        <h1 className="text-2xl font-bold tracking-tight">{greeting}</h1>
        <p className="mt-0.5 truncate text-sm text-muted">
          {email ?? 'Signed in'}
          {isPlatformAdmin ? ' · platform admin' : ''}
        </p>
      </div>

      {queue}
      {clock}

      {access?.schedule ? <ShiftCard shift={nextShift} /> : null}
      {expiring ?? null}

      {waiting.length > 0 ? (
        <section aria-labelledby="home-waiting" className="mb-6">
          <SectionTitle id="home-waiting">Waiting for you</SectionTitle>
          <ul className="grid grid-cols-2 gap-3">
            {waiting.map((t) => (
              <li key={t.href}>
                <Tile {...t} />
              </li>
            ))}
          </ul>
        </section>
      ) : null}

      {quick.length > 0 ? (
        <section aria-labelledby="home-quick" className="mb-6">
          <SectionTitle id="home-quick">Quick actions</SectionTitle>
          <ul className="card divide-y divide-line overflow-hidden">
            {quick.map((q) => (
              <li key={q.href}>
                <QuickRow {...q} />
              </li>
            ))}
          </ul>
        </section>
      ) : null}

      {isPlatformAdmin ? (
        <p className="mb-6">
          <Link href="/app/customers/new">Add a customer</Link>
        </p>
      ) : null}

      {hasAdmin ? (
        <Link
          href="/app/admin"
          className="card mb-6 flex items-center gap-3 p-4 text-ink no-underline hover:bg-surface-2"
        >
          <span className="grid size-10 place-items-center rounded-xl bg-brand text-on-brand">
            <Icon name="settings" />
          </span>
          <span className="flex-1">
            <span className="block font-bold">Admin</span>
            <span className="block text-sm text-muted">Needs attention, setup and reports</span>
          </span>
          <Icon name="chevronRight" className="size-5 text-muted" />
        </Link>
      ) : null}

      <section aria-labelledby="home-account" className="mb-6">
        <SectionTitle id="home-account">Account</SectionTitle>
        <div className="card space-y-4 p-4">{account}</div>
      </section>
    </div>
  );
}

function ShiftCard({ shift }: { shift: NextShift }) {
  if (shift.kind === 'unknown') return null;
  return (
    <Link
      href="/app/schedule"
      className="card mb-6 flex items-center gap-3 p-4 text-ink no-underline hover:bg-surface-2"
    >
      <span className="grid size-10 place-items-center rounded-full bg-brand-soft text-brand">
        <Icon name="calendar" className="size-5" />
      </span>
      <span className="min-w-0 flex-1">
        <span className="block text-xs font-bold uppercase tracking-wider text-muted">
          Next shift
        </span>
        {shift.kind === 'shift' ? (
          <>
            <span className="block font-bold">{shift.when}</span>
            <span className="block text-xs text-muted">Times in {shift.zone}</span>
          </>
        ) : (
          <span className="block font-semibold">No upcoming shift</span>
        )}
      </span>
      <Icon name="chevronRight" className="size-5 text-muted" />
    </Link>
  );
}

type TileProps = {
  href: string;
  icon: IconName;
  label: string;
  count: number | null;
  unit: (n: number) => string;
};

function Tile({ href, icon, label, count, unit }: TileProps) {
  const busy = typeof count === 'number' && count > 0;
  return (
    <Link
      href={href}
      className="card flex h-full flex-col gap-3 p-4 text-ink no-underline hover:bg-surface-2"
    >
      <span className="flex items-center justify-between">
        <span
          className={`grid size-9 place-items-center rounded-xl ${
            busy ? 'bg-brand text-on-brand' : 'bg-surface-2 text-muted'
          }`}
        >
          <Icon name={icon} className="size-5" />
        </span>
        {typeof count === 'number' ? (
          <span
            className={`text-3xl font-bold tabular-nums tracking-tight ${busy ? '' : 'text-muted'}`}
          >
            {count}
          </span>
        ) : null}
      </span>
      <span>
        <span className="block font-bold">{label}</span>
        {typeof count === 'number' ? (
          <span className="block text-sm text-muted">{unit(count)}</span>
        ) : null}
      </span>
    </Link>
  );
}

type QuickProps = {
  href: string;
  icon: IconName;
  label: string;
  hint: string;
  tone: 'danger' | 'warn' | 'brand';
};

const TONES: Record<QuickProps['tone'], string> = {
  danger: 'bg-danger-soft text-danger',
  warn: 'bg-warn-soft text-warn',
  brand: 'bg-brand-soft text-brand',
};

function QuickRow({ href, icon, label, hint, tone }: QuickProps) {
  return (
    <Link
      href={href}
      className="flex min-h-16 items-center gap-3 px-4 py-3 text-ink no-underline hover:bg-surface-2"
    >
      <span className={`grid size-10 place-items-center rounded-xl ${TONES[tone]}`}>
        <Icon name={icon} />
      </span>
      <span className="min-w-0 flex-1">
        <span className="block font-semibold">{label}</span>
        <span className="block truncate text-sm text-muted">{hint}</span>
      </span>
      <Icon name="chevronRight" className="size-5 text-muted" />
    </Link>
  );
}
