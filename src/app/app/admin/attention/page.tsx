import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { requireAdminArea } from '@/experiences/admin/access';
import { allClear } from '@/experiences/admin/attention';
import { loadAllAttention } from '@/experiences/admin/attention-all';
import {
  MAX_ATTENTION_LOCATIONS,
  attentionCards,
  attentionViewSchema,
  compareTable,
} from '@/experiences/admin/attention-compare';
import { AttentionGrid } from '@/experiences/admin/attention-ui';
import { attentionHref } from '@/experiences/admin/attention';
import { ErrorMessage } from '@/experiences/admin/ui';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'All my locations | Rec Reports' };
export const dynamic = 'force-dynamic';

// "All my locations": the admin home's "Needs attention" counts for every location the person can
// list, one admin_attention call each (at most 50, a few at a time), as cards or as a table.
// Open to everyone in the admin area, like the admin home: the database hides each count the
// person may not see (null), and a null count is never shown.
export default async function AllLocationsAttentionPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, orgName } = await requireAdminArea();
  const { view } = attentionViewSchema.parse({ view: firstParam((await searchParams).view) });
  const all = await loadAllAttention(orgId);
  const pill = (href: string, label: string, here: boolean) => (
    <li className="shrink-0">
      <Link
        href={href}
        aria-current={here ? 'page' : undefined}
        className={`flex min-h-10 items-center rounded-full px-4 text-sm font-semibold no-underline ${
          here ? 'bg-ink text-surface' : 'border border-line bg-surface text-ink hover:bg-surface-2'
        }`}
      >
        {label}
      </Link>
    </li>
  );
  return (
    <main>
      <ModuleConsole name="system" />
      <p className="text-sm text-muted">What needs attention across {orgName}</p>
      <nav aria-label="View" className="-mx-4 mb-5 overflow-x-auto px-4">
        <ul className="flex gap-2">
          {pill('/app/admin/attention', 'By location', view === 'cards')}
          {pill('/app/admin/attention?view=compare', 'Compare', view === 'compare')}
        </ul>
      </nav>
      {!all.ok ? (
        <ErrorMessage message={all.message} />
      ) : all.data.length === 0 ? (
        <p>No locations to show.</p>
      ) : (
        <>
          {all.truncated ? (
            <p role="status">
              Showing the first {MAX_ATTENTION_LOCATIONS} of {all.total} locations.
            </p>
          ) : null}
          {view === 'compare' ? <Compare list={all.data} /> : <Cards list={all.data} />}
        </>
      )}
    </main>
  );
}

function Cards({ list }: { list: Parameters<typeof attentionCards>[0] }) {
  return (
    <div className="space-y-6">
      {attentionCards(list).map((c) => (
        <section key={c.id} aria-labelledby={`loc-${c.id}`}>
          <h2 id={`loc-${c.id}`}>
            <Link href={`/app/admin?location=${c.id}`} className="text-ink">
              {c.name}
            </Link>
          </h2>
          {c.error ? <ErrorMessage message={c.error} /> : null}
          {!c.error && c.items.length === 0 ? <p>Nothing to show for you here.</p> : null}
          {allClear(c.items) ? <p role="status">All clear.</p> : null}
          <AttentionGrid items={c.items} />
        </section>
      ))}
    </div>
  );
}

function Compare({ list }: { list: Parameters<typeof compareTable>[0] }) {
  const table = compareTable(list);
  return (
    <>
      <p>
        <a href="/app/admin/attention/xlsx">Download Excel</a> |{' '}
        <a href="/app/admin/attention/csv">Download CSV</a> (counts and location names only)
      </p>
      {table.columns.length === 0 ? (
        <p>Nothing to show for you here.</p>
      ) : (
        <div className="-mx-4 overflow-x-auto px-4">
          <table>
            <thead>
              <tr>
                <th scope="col">Location</th>
                {table.columns.map((c) => (
                  <th key={c.key} scope="col">
                    {c.label}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {table.rows.map((r) => (
                <tr key={r.id}>
                  <th scope="row">
                    {r.name}
                    {r.error ? <span className="block text-sm text-danger">{r.error}</span> : null}
                  </th>
                  {r.cells.map((n, i) => {
                    const col = table.columns[i];
                    return (
                      <td key={col?.key ?? i} className="tabular-nums">
                        {n === null || !col ? (
                          ''
                        ) : (
                          <Link
                            href={attentionHref(col.key, r.id)}
                            className={n > 0 ? 'font-semibold text-danger' : 'text-muted'}
                          >
                            {n}
                          </Link>
                        )}
                      </td>
                    );
                  })}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </>
  );
}
