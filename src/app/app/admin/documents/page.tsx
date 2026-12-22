import { ModuleConsole } from '@/experiences/admin/module-console';
import { randomUUID } from 'node:crypto';
import Link from 'next/link';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import { createDocumentAction } from '@/experiences/admin/actions/documents';
import { ArchivedMark, ErrorMessage, Pager } from '@/experiences/admin/ui';
import { DocumentFields } from '@/experiences/documents/fields';
import { ExpiryText, FileLink, loadDocumentLookups, scopeName } from '@/experiences/documents/ui';
import { audienceLabel, listDocuments } from '@/domains/documents';
import { buildHref, firstParam, parsePage } from '@/lib/paging';

export const metadata = { title: 'Documents | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/documents';
const STATUSES = ['active', 'archived', 'all'] as const;
type Status = (typeof STATUSES)[number];

export default async function AdminDocumentsPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canDocuments');
  const sp = await searchParams;
  const [places, lookups] = await Promise.all([
    getLocationsWithPermission(orgId, 'documents', 'admin'),
    loadDocumentLookups(orgId),
  ]);
  if (!places.ok) return <ErrorMessage message={places.message} />;
  const location = places.data.find((l) => l.id === firstParam(sp.location)) ?? null;
  const category = lookups.categories.find((c) => c.id === firstParam(sp.category)) ?? null;
  const statusParam = firstParam(sp.status);
  const status: Status = (STATUSES as readonly string[]).includes(statusParam ?? '')
    ? (statusParam as Status)
    : 'active';
  const expiring = firstParam(sp.view) === 'expiring';
  const res = await listDocuments(
    orgId,
    {
      locationId: location?.id ?? null,
      categoryId: category?.id ?? null,
      status: expiring ? 'active' : status,
      expiringWithinDays: expiring ? 30 : null,
      today: lookups.today,
    },
    parsePage(sp.page),
  );
  // A location admin also reads organization-wide documents but manages only their locations'.
  const manageable = new Set(places.data.map((l) => l.id));
  const canManage = (locationId: string | null) =>
    locationId === null ? places.orgWide : manageable.has(locationId);
  const params = {
    location: location?.id,
    category: category?.id,
    status: expiring ? undefined : status,
    view: expiring ? 'expiring' : undefined,
  };

  return (
    <main>
      <ModuleConsole name="documents" />
      <p>
        Emergency plans, policies, permits, certificates and manuals. Staff see the current file of
        documents for everyone; old files and admins-only documents are for documents admins.
      </p>
      <p>
        {expiring ? (
          <Link href={buildHref(PATH, { ...params, view: undefined })}>All documents</Link>
        ) : (
          <strong>All documents</strong>
        )}{' '}
        |{' '}
        {expiring ? (
          <strong>Expiring in 30 days or expired</strong>
        ) : (
          <Link href={buildHref(PATH, { ...params, view: 'expiring', status: undefined })}>
            Expiring in 30 days or expired
          </Link>
        )}
      </p>
      <form method="get">
        {expiring ? <input type="hidden" name="view" value="expiring" /> : null}
        <label>
          Location{' '}
          <select name="location" defaultValue={location?.id ?? ''}>
            <option value="">All</option>
            {places.data.map((l) => (
              <option key={l.id} value={l.id}>
                {l.name}
              </option>
            ))}
          </select>
        </label>{' '}
        <label>
          Category{' '}
          <select name="category" defaultValue={category?.id ?? ''}>
            <option value="">All</option>
            {lookups.categories.map((c) => (
              <option key={c.id} value={c.id}>
                {c.label}
              </option>
            ))}
          </select>
        </label>{' '}
        {expiring ? null : (
          <label>
            Show{' '}
            <select name="status" defaultValue={status}>
              <option value="active">In use</option>
              <option value="archived">Archived</option>
              <option value="all">All</option>
            </select>
          </label>
        )}{' '}
        <button type="submit">Show</button>
      </form>

      {!res.ok ? <ErrorMessage message={res.message} /> : null}
      {res.ok && res.data.rows.length === 0 ? <p>No documents here.</p> : null}
      {res.ok ? (
        <>
          <ul>
            {res.data.rows.map((d) => (
              <li key={d.id}>
                <p>
                  {canManage(d.location_id) ? (
                    <Link href={`${PATH}/${d.id}`}>
                      <strong>{d.title}</strong>
                    </Link>
                  ) : (
                    <strong>{d.title}</strong>
                  )}
                  <ArchivedMark archivedAt={d.archived_at} />.{' '}
                  {lookups.categoryLabel.get(d.category_id) ?? 'Other'}.{' '}
                  {scopeName(lookups, d.location_id)}. {audienceLabel(d.audience)}.{' '}
                  <ExpiryText expiresOn={d.expires_on} today={lookups.today} />.{' '}
                  {d.current ? (
                    <FileLink version={d.current} label={`Version ${d.current.version_no}`} />
                  ) : (
                    <strong>No file yet.</strong>
                  )}
                </p>
              </li>
            ))}
          </ul>
          <Pager
            path={PATH}
            page={res.data.page}
            total={res.data.total}
            pageSize={res.data.pageSize}
            params={params}
          />
        </>
      ) : null}

      <h2>Add a document</h2>
      <p>Add the details here, then the file on the next screen.</p>
      <ActionForm action={createDocumentAction} submitLabel="Add document">
        <input type="hidden" name="client_submission_id" value={randomUUID()} />
        <p>
          <label>
            For{' '}
            <select name="location_id" required defaultValue={places.orgWide ? 'org' : ''}>
              {places.orgWide ? <option value="org">All locations</option> : null}
              {places.orgWide ? null : (
                <option value="" disabled>
                  Choose a location
                </option>
              )}
              {places.data.map((l) => (
                <option key={l.id} value={l.id}>
                  {l.name}
                </option>
              ))}
            </select>
          </label>
        </p>
        <DocumentFields categories={lookups.categories} />
      </ActionForm>
    </main>
  );
}
