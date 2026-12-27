// The admin home, laid out like Rink Reports Pro's Admin Control Center: a setup checklist until
// the basics are in, what needs attention at a location, and a card for every module console you
// may open. Pure render: src/app/app/admin/page.tsx loads the data.
import Link from 'next/link';
import { LocationLinks } from '@/experiences/facility/ui';
import { Icon } from '@/experiences/ui/icons';
import { AttentionGrid } from './attention-ui';
import { allClear, type AttentionItem } from './attention';
import type { AdminNavItem } from './admin-nav';

export type SetupStep = { label: string; done: boolean; href: string; cta: string };

const ABOUT: Record<string, string> = {
  '/app/admin/schedule': 'Build each week, assign shifts, publish, answer requests.',
  '/app/admin/time': 'Punches, fixes, timesheets, payroll and kiosks.',
  '/app/admin/facility': 'Booking tasks, staffing rules, imports and public links.',
  '/app/admin/tasks': 'Every task, task templates and the rules that make them.',
  '/app/admin/forms': 'Checklist and report questions, and when checklists are due.',
  '/app/admin/checklists': 'Which checklist is due, where and when.',
  '/app/admin/incidents': 'Review incident reports and set their choices.',
  '/app/admin/accidents': 'Review accident reports. Injury details are restricted.',
  '/app/admin/maintenance': 'Problem reports, work orders and preventive plans.',
  '/app/admin/equipment': 'Assets, their status and their work orders.',
  '/app/admin/log-categories': 'The categories on the daily log.',
  '/app/admin/headcount-points': 'Where and when staff count people.',
  '/app/admin/readings': 'Reading types, safe ranges and missed readings.',
  '/app/admin/lost-found': 'How long items are kept, and who collected them.',
  '/app/admin/checkout': 'What may be lent, and who had what.',
  '/app/admin/notices': 'Write notices, set reminders and see who read them.',
  '/app/admin/documents': 'Policies and paperwork for staff, with expiry reminders.',
  '/app/admin/billing': 'Customers, rates, invoices, payments and aging.',
};

export function AdminHomeView({
  orgName,
  places,
  place,
  steps,
  attention,
  items,
  modules,
  setup,
  system,
}: {
  orgName: string;
  places: { id: string; name: string }[];
  place: { id: string; name: string } | undefined;
  steps: SetupStep[];
  attention: { ok: true } | { ok: false; message: string } | null;
  items: AttentionItem[];
  modules: AdminNavItem[];
  setup: AdminNavItem[];
  system: AdminNavItem[];
}) {
  const left = steps.filter((s) => !s.done).length;
  return (
    <div>
      <p className="mb-1 text-xs font-bold uppercase tracking-wider text-muted">Admin home</p>
      <h1 className="mb-1 text-2xl font-bold tracking-tight">{orgName}</h1>
      <p className="mb-4 text-sm text-muted">
        Every module is set up and run from here. Pick a location to see what needs you.
      </p>
      {place ? <LocationLinks places={places} currentId={place.id} path="/app/admin" /> : null}

      {steps.length > 0 && left > 0 ? (
        <section aria-labelledby="setup" className="card mb-6 p-5">
          <div className="mb-3 flex items-baseline gap-2">
            <h2 id="setup" className="flex-1 text-lg font-bold">
              Setup checklist
            </h2>
            <span className="text-sm font-semibold text-muted">
              {steps.length - left} of {steps.length} done
            </span>
          </div>
          <div className="mb-4 h-2 overflow-hidden rounded-full bg-surface-2">
            <div
              className="h-full rounded-full bg-ok"
              style={{ width: `${((steps.length - left) / steps.length) * 100}%` }}
            />
          </div>
          <ul className="divide-y divide-line">
            {steps.map((s) => (
              <li key={s.label} className="flex min-h-12 items-center gap-3 py-2">
                <span
                  className={`grid size-6 shrink-0 place-items-center rounded-full text-xs font-bold ${
                    s.done ? 'bg-ok text-on-strong' : 'border-2 border-line'
                  }`}
                  aria-hidden="true"
                >
                  {s.done ? '✓' : ''}
                </span>
                <span className={`flex-1 ${s.done ? 'text-muted' : 'font-semibold'}`}>
                  {s.label}
                  <span className="sr-only">{s.done ? ' (done)' : ' (to do)'}</span>
                </span>
                {s.done ? null : (
                  <Link href={s.href} className="btn btn-secondary min-h-9 px-3 text-sm">
                    {s.cta}
                  </Link>
                )}
              </li>
            ))}
          </ul>
        </section>
      ) : null}

      {place && attention ? (
        <section aria-labelledby="attention" className="mb-6">
          <div className="mb-2 flex items-baseline gap-3">
            <h2 id="attention" className="flex-1 text-lg font-bold">
              Needs attention
            </h2>
            {places.length > 1 ? (
              <Link href="/app/admin/attention" className="text-sm">
                All my locations
              </Link>
            ) : null}
          </div>
          {!attention.ok ? <p role="alert">{attention.message}</p> : null}
          {attention.ok && items.length === 0 ? <p>Nothing to show for you here.</p> : null}
          {allClear(items) ? (
            <p role="status" className="card p-4 font-semibold text-ok">
              All clear at {place.name}.
            </p>
          ) : null}
          <AttentionGrid items={items} />
        </section>
      ) : null}

      {modules.length > 0 ? (
        <section aria-labelledby="modules" className="mb-6">
          <h2 id="modules" className="mb-2 text-lg font-bold">
            Module admin
          </h2>
          <ul className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
            {modules.map((m) => (
              <li key={m.href}>
                <Link
                  href={m.href}
                  className="card flex h-full items-start gap-3 p-4 text-ink no-underline hover:bg-surface-2"
                >
                  <span className="grid size-10 shrink-0 place-items-center rounded-xl bg-brand-soft text-brand">
                    <Icon name={m.icon} />
                  </span>
                  <span className="min-w-0">
                    <span className="block font-semibold">{m.label}</span>
                    {ABOUT[m.href] ? (
                      <span className="block text-sm text-muted">{ABOUT[m.href]}</span>
                    ) : null}
                  </span>
                </Link>
              </li>
            ))}
          </ul>
        </section>
      ) : null}

      <div className="grid gap-6 sm:grid-cols-2">
        {setup.length > 0 ? <LinkList title="Setup" items={setup} /> : null}
        {system.length > 0 ? <LinkList title="System" items={system} /> : null}
      </div>
      {modules.length === 0 && setup.length === 0 ? (
        <p>You do not have any admin screens. Ask an admin if you need one.</p>
      ) : null}
    </div>
  );
}

function LinkList({ title, items }: { title: string; items: AdminNavItem[] }) {
  return (
    <section>
      <h2 className="mb-2 text-lg font-bold">{title}</h2>
      <ul className="card divide-y divide-line p-0">
        {items.map((i) => (
          <li key={i.href}>
            <Link
              href={i.href}
              className="flex min-h-12 items-center gap-3 px-4 text-ink no-underline hover:bg-surface-2"
            >
              <Icon name={i.icon} className="size-[1.125rem] text-muted" />
              <span className="flex-1">{i.label}</span>
              <Icon name="chevronRight" className="size-4 text-muted" />
            </Link>
          </li>
        ))}
      </ul>
    </section>
  );
}
