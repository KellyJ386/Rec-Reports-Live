import { notFound } from 'next/navigation';
import { requireStaffArea } from '@/experiences/employee/access';
import { ErrorMessage, Pager } from '@/experiences/admin/ui';
import { ExpiryText, FileLink, loadDocumentLookups, scopeName } from '@/experiences/documents/ui';
import { listDocuments } from '@/domains/documents';
import { firstParam, parsePage } from '@/lib/paging';

export const metadata = { title: 'Documents | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/documents';
const PAGE_SIZE = 50;

/**
 * Facility documents the person may read (RLS: "everyone" documents of their locations and the
 * organization's, where documents is switched on; documents admins see admins-only ones too).
 * Only the current file of each is offered.
 */
export default async function DocumentsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId, access } = await requireStaffArea();
  if (!access.documents) notFound();
  const sp = await searchParams;
  const lookups = await loadDocumentLookups(orgId);
  const category = lookups.categories.find((c) => c.id === firstParam(sp.category));
  const res = await listDocuments(
    orgId,
    { categoryId: category?.id ?? null },
    parsePage(sp.page),
    PAGE_SIZE,
  );
  if (!res.ok) return <ErrorMessage message={res.message} />;
  const rows = res.data.rows.filter((d) => d.current !== null);
  // By category, in the category order.
  const order = new Map(lookups.categories.map((c, i) => [c.id, i]));
  const groups = new Map<string, typeof rows>();
  for (const d of [...rows].sort(
    (a, b) => (order.get(a.category_id) ?? 0) - (order.get(b.category_id) ?? 0),
  )) {
    groups.set(d.category_id, [...(groups.get(d.category_id) ?? []), d]);
  }
  return (
    <main>
      <h1>Documents</h1>
      <p>Plans, policies, permits and manuals for your facility.</p>
      <form method="get">
        <label>
          Category{' '}
          <select name="category" defaultValue={category?.id ?? ''}>
            <option value="">All</option>
            {lookups.categories
              .filter((c) => !c.archived_at)
              .map((c) => (
                <option key={c.id} value={c.id}>
                  {c.label}
                </option>
              ))}
          </select>
        </label>{' '}
        <button type="submit">Show</button>
      </form>
      {rows.length === 0 ? <p>No documents yet.</p> : null}
      {[...groups.entries()].map(([categoryId, docs]) => (
        <section key={categoryId}>
          <h2>{lookups.categoryLabel.get(categoryId) ?? 'Other'}</h2>
          <ul>
            {docs.map((d) => (
              <li key={d.id}>
                <p>
                  <strong>{d.title}</strong>. {scopeName(lookups, d.location_id)}.{' '}
                  {d.expires_on ? (
                    <>
                      <ExpiryText expiresOn={d.expires_on} today={lookups.today} />.{' '}
                    </>
                  ) : null}
                  {d.current ? <FileLink version={d.current} label="Open" /> : null}
                  {d.description ? (
                    <>
                      <br />
                      {d.description}
                    </>
                  ) : null}
                </p>
              </li>
            ))}
          </ul>
        </section>
      ))}
      <Pager
        path={PATH}
        page={res.data.page}
        total={res.data.total}
        pageSize={res.data.pageSize}
        params={{ category: category?.id }}
      />
    </main>
  );
}
