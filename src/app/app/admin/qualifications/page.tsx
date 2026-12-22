import { ScheduleConsole } from '@/experiences/schedule/admin-console';
import Link from 'next/link';
import { notFound } from 'next/navigation';
import { requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import {
  archiveQualificationAction,
  removeHolderAction,
  saveQualificationAction,
  setHolderAction,
} from '@/experiences/admin/actions/schedule';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { ArchivedMark, ErrorMessage, Pager } from '@/experiences/admin/ui';
import { loadNames, nameOf } from '@/experiences/schedule/lookups';
import { firstParam, parsePage } from '@/lib/paging';
import { searchWords } from '@/lib/text';
import { displayName, listPeople } from '@/domains/identity';
import { getOrganizationSettings } from '@/domains/organizations';
import { expiresLabel } from '@/lib/expiry-text';
import {
  dateRangeText,
  listExpiringQualifications,
  listQualificationHolders,
  listQualifications,
  qualificationState,
  todayIn,
} from '@/domains/staffing';

export const metadata = { title: 'Qualifications | Rec Reports' };

const PATH = '/app/admin/qualifications';

export default async function QualificationsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireAdminArea();
  if (!access.canScheduleAdmin && !access.canCertifications) notFound();
  const sp = await searchParams;
  // A certifications admin without staff_schedule admin sees only the "Expiring" view.
  if (firstParam(sp.view) === 'expiring' || !access.canScheduleAdmin) {
    return <ExpiringView orgId={orgId} sp={sp} showAll={access.canScheduleAdmin} />;
  }
  const [quals, settings] = await Promise.all([
    listQualifications(orgId, true),
    getOrganizationSettings(orgId),
  ]);
  const today = todayIn(settings.ok && settings.data ? settings.data.default_timezone : 'UTC');
  if (!quals.ok) return <ErrorMessage message={quals.message} />;
  const selected = quals.data.find((q) => q.id === firstParam(sp.id));
  const page = parsePage(sp.page);
  const q = firstParam(sp.q) ?? '';

  const holders = selected ? await listQualificationHolders(orgId, selected.id, page) : null;
  const holderRows = holders && holders.ok ? holders.data.rows : [];
  const names = await loadNames(
    orgId,
    holderRows.map((h) => h.person_id),
  );
  const found =
    selected && q
      ? await listPeople(orgId, { page: 1, words: searchWords(q), status: 'active' })
      : null;

  return (
    <main>
      <ScheduleConsole orgId={orgId} canRequests={access.canScheduleRequests} />
      <h2>Qualifications</h2>
      <p>A qualification is something a person holds, such as a lifeguard certificate.</p>
      {access.canCertifications ? (
        <p>
          <Link href={`${PATH}?view=expiring`}>Expiring</Link>: who needs to renew soon.
        </p>
      ) : null}
      {quals.data.length === 0 ? <p>No qualifications yet.</p> : null}
      <ul>
        {quals.data.map((item) => (
          <li key={item.id}>
            <Link href={`${PATH}?id=${item.id}`}>{item.name}</Link>
            <ArchivedMark archivedAt={item.archived_at} />
          </li>
        ))}
      </ul>

      <h2>Add a qualification</h2>
      <ActionForm action={saveQualificationAction} submitLabel="Add qualification">
        <p>
          <label>
            Name <input name="name" required maxLength={100} />
          </label>
        </p>
      </ActionForm>

      {selected ? (
        <section>
          <h2>{selected.name}</h2>
          <ActionForm action={saveQualificationAction} submitLabel="Rename">
            <input type="hidden" name="qualification_id" value={selected.id} />
            <p>
              <label>
                Name <input name="name" defaultValue={selected.name} required maxLength={100} />
              </label>
            </p>
          </ActionForm>
          {selected.archived_at ? (
            <ActionForm action={archiveQualificationAction} submitLabel="Restore">
              <input type="hidden" name="qualification_id" value={selected.id} />
              <input type="hidden" name="archived" value="no" />
            </ActionForm>
          ) : (
            <ConfirmAction
              action={archiveQualificationAction}
              label="Archive"
              question={`Yes, archive ${selected.name}`}
              fields={{ qualification_id: selected.id }}
            />
          )}

          <h3>Who has it</h3>
          {holders && !holders.ok ? <ErrorMessage message={holders.message} /> : null}
          {holders && holders.ok && holderRows.length === 0 ? <p>Nobody yet.</p> : null}
          <ul>
            {holderRows.map((h) => {
              const state = qualificationState(h, today);
              return (
                <li key={h.id}>
                  <p>
                    {nameOf(names, h.person_id)}.{' '}
                    {h.expires_on
                      ? `Last valid day ${dateRangeText(h.expires_on, h.expires_on)}.`
                      : 'No expiry.'}{' '}
                    {state === 'expired' ? 'Expired.' : state === 'not_yet' ? 'Not valid yet.' : ''}
                  </p>
                  <ConfirmAction
                    action={removeHolderAction}
                    label="Remove"
                    question="Yes, remove this person"
                    fields={{ holder_id: h.id }}
                  />
                </li>
              );
            })}
          </ul>
          {holders && holders.ok ? (
            <Pager
              path={PATH}
              page={holders.data.page}
              total={holders.data.total}
              pageSize={holders.data.pageSize}
              params={{ id: selected.id, q }}
            />
          ) : null}

          <h3>Add a holder</h3>
          <form method="get">
            <input type="hidden" name="id" value={selected.id} />
            <label>
              Find a person <input name="q" defaultValue={q} maxLength={100} />
            </label>{' '}
            <button type="submit">Search</button>
          </form>
          {found && !found.ok ? <ErrorMessage message={found.message} /> : null}
          {found && found.ok && found.data.rows.length === 0 ? <p>Nobody matches.</p> : null}
          {found && found.ok && found.data.rows.length > 0 ? (
            <ActionForm action={setHolderAction} submitLabel="Save">
              <input type="hidden" name="qualification_id" value={selected.id} />
              <p>
                <label>
                  Person{' '}
                  <select name="person_id" required defaultValue="">
                    <option value="" disabled>
                      Choose a person
                    </option>
                    {found.data.rows.map((p) => (
                      <option key={p.id} value={p.id}>
                        {displayName(p)}
                      </option>
                    ))}
                  </select>
                </label>
              </p>
              <p>
                <label>
                  First valid day (optional) <input type="date" name="valid_from" />
                </label>
              </p>
              <p>
                <label>
                  Last valid day (optional) <input type="date" name="expires_on" />
                </label>
              </p>
            </ActionForm>
          ) : null}
        </section>
      ) : null}
    </main>
  );
}

const WINDOWS = [30, 60, 90] as const;

/**
 * Qualifications that expire soon, or already have, of the people the caller holds certifications
 * admin over (expiring_qualifications). Reminders go out at 30, 7 and 1 days and on the day.
 */
async function ExpiringView({
  orgId,
  sp,
  showAll,
}: {
  orgId: string;
  sp: Record<string, string | string[] | undefined>;
  showAll: boolean;
}) {
  const asked = Number(firstParam(sp.within));
  const within = (WINDOWS as readonly number[]).includes(asked) ? asked : 60;
  const res = await listExpiringQualifications(orgId, within);
  const all = res.ok ? res.data : [];
  // Soonest first (expired ones lead); 50 a page, so every name on the page can be looked up.
  const pageSize = 50;
  const pages = Math.max(1, Math.ceil(all.length / pageSize));
  const page = Math.min(parsePage(sp.page), pages);
  const rows = all.slice((page - 1) * pageSize, page * pageSize);
  const names = await loadNames(
    orgId,
    rows.map((r) => r.personId),
  );
  const expiredCount = all.filter((r) => r.daysLeft < 0).length;
  const item = (r: (typeof rows)[number]) => (
    <li key={r.personQualificationId}>
      <p>
        <strong>{nameOf(names, r.personId)}</strong>: {r.qualificationName}.{' '}
        {r.daysLeft < 0 ? <strong>{expiresLabel(r.daysLeft)}</strong> : expiresLabel(r.daysLeft)}{' '}
        (last valid day {dateRangeText(r.expiresOn, r.expiresOn)}).{' '}
        {showAll ? <Link href={`${PATH}?id=${r.qualificationId}`}>Renew</Link> : null}
      </p>
    </li>
  );
  return (
    <main>
      <h1>Expiring qualifications</h1>
      {showAll ? (
        <p>
          <Link href={PATH}>All qualifications</Link>
        </p>
      ) : null}
      <p>
        Reminders go to the person and to you 30, 7 and 1 days before, and on the last valid day. To
        renew, give the person the qualification again with the new last valid day.
      </p>
      <p>
        Show the next{' '}
        {WINDOWS.map((w, i) => (
          <span key={w}>
            {i > 0 ? ' | ' : null}
            {w === within ? (
              <strong>{w} days</strong>
            ) : (
              <Link href={`${PATH}?view=expiring&within=${w}`}>{w} days</Link>
            )}
          </span>
        ))}
      </p>
      {!res.ok ? <ErrorMessage message={res.message} /> : null}
      <p>
        {expiredCount} expired, {all.length - expiredCount} expiring in the next {within} days.
      </p>
      {res.ok && all.length === 0 ? <p>Nothing is expiring.</p> : null}
      <ul>{rows.map(item)}</ul>
      {all.length > pageSize ? (
        <Pager
          path={PATH}
          page={page}
          total={all.length}
          pageSize={pageSize}
          params={{ view: 'expiring', within: String(within) }}
        />
      ) : null}
    </main>
  );
}
