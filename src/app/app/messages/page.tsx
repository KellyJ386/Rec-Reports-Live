import Link from 'next/link';
import { Chip, Initial, UnreadDot } from '@/experiences/ui/chip';
import { notFound } from 'next/navigation';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { requireStaffArea } from '@/experiences/employee/access';
import { formatInZone } from '@/lib/time';
import { firstParam, parsePage } from '@/lib/paging';
import { excerpt, listInbox, listSent } from '@/domains/communications';
import { getPersonNames } from '@/domains/identity';
import { getOrganizationSettings } from '@/domains/organizations';

export const metadata = { title: 'Messages | Rec Reports' };

export default async function MessagesPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, personId, access } = await requireStaffArea();
  if (!access.comms) notFound();
  const sp = await searchParams;
  const view = firstParam(sp.view) === 'sent' ? 'sent' : 'inbox';
  const page = parsePage(sp.page);

  const settings = await getOrganizationSettings(orgId);
  const tz = settings.ok && settings.data ? settings.data.default_timezone : 'UTC';

  const nav = (
    <>
      <div className="mb-4 flex flex-wrap items-center justify-between gap-3">
        <h1 className="text-2xl font-bold tracking-tight">Messages</h1>
        {access.commsEdit ? (
          <Link href="/app/messages/new" className="btn btn-primary">
            Write a message
          </Link>
        ) : null}
      </div>
      <div
        className="mb-3 inline-flex rounded-xl border border-line bg-surface p-1"
        role="group"
        aria-label="Show"
      >
        {(
          [
            ['inbox', 'Inbox', '/app/messages'],
            ['sent', 'Sent', '/app/messages?view=sent'],
          ] as const
        ).map(([v, label, href]) => (
          <Link
            key={v}
            href={href}
            aria-current={view === v ? 'page' : undefined}
            className={`flex min-h-9 items-center rounded-lg px-4 text-sm font-semibold no-underline ${
              view === v ? 'bg-ink text-surface' : 'text-muted hover:text-ink'
            }`}
          >
            {label}
          </Link>
        ))}
      </div>
      <p className="text-sm text-muted">
        Only you and the people on a message can read it. Managers and admins cannot.
      </p>
    </>
  );

  if (!personId) {
    return (
      <main>
        {nav}
        <p>You do not have a staff profile in this organization, so you have no messages here.</p>
      </main>
    );
  }

  if (view === 'inbox') {
    const res = await listInbox(orgId, personId, page);
    const rows = res.ok ? res.data.rows : [];
    const names = await getPersonNames(
      orgId,
      rows.map((r) => r.sender_person_id),
    );
    return (
      <main>
        {nav}
        {!res.ok ? <ErrorMessage message={res.message} /> : null}
        {res.ok && rows.length === 0 ? <p>Your inbox is empty.</p> : null}
        <ul>
          {rows.map((r) => (
            <li key={r.message_id}>
              <Link
                href={`/app/messages/${r.message_id}`}
                className="flex items-start gap-3 text-ink no-underline"
              >
                <Initial
                  name={names.ok ? (names.data[r.sender_person_id] ?? 'Someone') : 'Someone'}
                />
                <span className="min-w-0 flex-1">
                  <span className="flex items-center gap-2">
                    {r.read_at ? null : <UnreadDot />}
                    <span className={`truncate ${r.read_at ? 'font-semibold' : 'font-bold'}`}>
                      From {names.ok ? (names.data[r.sender_person_id] ?? 'Someone') : 'Someone'}
                    </span>
                    <span className="ml-auto shrink-0 text-xs text-muted">
                      {formatInZone(r.received_at, tz)}
                    </span>
                  </span>
                  <span className="mt-0.5 block truncate text-sm text-muted">
                    {excerpt(r.body)}
                  </span>
                </span>
              </Link>
            </li>
          ))}
        </ul>
        {res.ok ? (
          <Pager
            path="/app/messages"
            page={res.data.page}
            total={res.data.total}
            pageSize={res.data.pageSize}
          />
        ) : null}
      </main>
    );
  }

  const res = await listSent(orgId, personId, page);
  const rows = res.ok ? res.data.rows : [];
  const names = await getPersonNames(
    orgId,
    rows.flatMap((r) => r.recipients.map((x) => x.person_id)),
  );
  const nameOf = (id: string) => (names.ok ? (names.data[id] ?? 'Someone') : 'Someone');
  return (
    <main>
      {nav}
      {!res.ok ? <ErrorMessage message={res.message} /> : null}
      {res.ok && rows.length === 0 ? <p>You have not sent any messages.</p> : null}
      <ul>
        {rows.map((r) => {
          const unread = r.recipients.filter((x) => x.read_at === null).length;
          return (
            <li key={r.message_id}>
              <Link href={`/app/messages/${r.message_id}`} className="block text-ink no-underline">
                <span className="flex items-center gap-2">
                  <span className="truncate font-semibold">
                    To {r.recipients.map((x) => nameOf(x.person_id)).join(', ') || 'nobody'}
                  </span>
                  <span className="ml-auto shrink-0 text-xs text-muted">
                    {formatInZone(r.created_at, tz)}
                  </span>
                </span>
                <span className="mt-0.5 block truncate text-sm text-muted">{excerpt(r.body)}</span>
                <span className="mt-1.5 block">
                  {unread === 0 ? (
                    <Chip tone="ok">Everyone has read it</Chip>
                  ) : (
                    <Chip>
                      {unread} of {r.recipients.length} have not read it yet
                    </Chip>
                  )}
                </span>
              </Link>
            </li>
          );
        })}
      </ul>
      {res.ok ? (
        <Pager
          path="/app/messages"
          page={res.data.page}
          total={res.data.total}
          pageSize={res.data.pageSize}
          params={{ view: 'sent' }}
        />
      ) : null}
    </main>
  );
}
