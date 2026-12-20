import { randomUUID } from 'node:crypto';
import Link from 'next/link';
import { notFound } from 'next/navigation';
import { z } from 'zod';
import { hasPermission, requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import { archiveDocumentAction, updateDocumentAction } from '@/experiences/admin/actions/documents';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { ArchivedMark, ErrorMessage } from '@/experiences/admin/ui';
import { DocumentFields } from '@/experiences/documents/fields';
import { ExpiryText, FileLink, loadDocumentLookups, scopeName } from '@/experiences/documents/ui';
import {
  DOCUMENT_ACCEPT,
  audienceLabel,
  getDocument,
  listDocumentVersions,
} from '@/domains/documents';
import { uploadResultText } from '@/lib/documents/upload-request';
import { firstParam } from '@/lib/paging';
import { formatInZone } from '@/lib/time';

export const metadata = { title: 'Document | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function AdminDocumentPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canDocuments');
  const id = z.guid().safeParse((await params).id);
  if (!id.success) notFound();
  const sp = await searchParams;
  const res = await getDocument(orgId, id.data);
  if (!res.ok) return <ErrorMessage message={res.message} />;
  const doc = res.data;
  if (!doc) notFound();
  // Only a documents admin of this document's scope manages it here.
  if (!(await hasPermission(orgId, doc.location_id, 'documents', 'admin'))) notFound();
  const [lookups, versions] = await Promise.all([
    loadDocumentLookups(orgId),
    listDocumentVersions(orgId, doc.id),
  ]);
  const upload = uploadResultText(firstParam(sp.upload));
  const added = firstParam(sp.added) === '1';

  return (
    <main>
      <p>
        <Link href="/app/admin/documents">All documents</Link>
      </p>
      <h1>
        {doc.title}
        <ArchivedMark archivedAt={doc.archived_at} />
      </h1>
      <p>
        {lookups.categoryLabel.get(doc.category_id) ?? 'Other'}.{' '}
        {scopeName(lookups, doc.location_id)}. {audienceLabel(doc.audience)}.{' '}
        <ExpiryText expiresOn={doc.expires_on} today={lookups.today} />.
      </p>
      {doc.description ? <p>{doc.description}</p> : null}

      <section>
        <h2>File</h2>
        {upload ? <p role={upload.ok ? 'status' : 'alert'}>{upload.text}</p> : null}
        {added && !upload ? <p role="status">Document added. Now add its file.</p> : null}
        {doc.current ? (
          <p>
            Current: version {doc.current.version_no}, <FileLink version={doc.current} />.
          </p>
        ) : (
          <p>
            <strong>No file yet.</strong> Staff see the document once it has one.
          </p>
        )}
        {doc.archived_at ? null : (
          <form
            method="post"
            action={`/app/admin/documents/${doc.id}/file`}
            encType="multipart/form-data"
          >
            <input type="hidden" name="client_submission_id" value={randomUUID()} />
            <p>
              <label>
                {doc.current ? 'Replace the file' : 'Add the file'}{' '}
                <input type="file" name="file" accept={DOCUMENT_ACCEPT} required />
              </label>
            </p>
            <p>PDF, Word, Excel, PowerPoint, text, CSV, PNG or JPEG, at most 25 MB.</p>
            <button type="submit">{doc.current ? 'Replace file' : 'Add file'}</button>
          </form>
        )}
      </section>

      <section>
        <h2>Versions</h2>
        <p>Older versions are kept. Only documents admins can open them.</p>
        {!versions.ok ? <ErrorMessage message={versions.message} /> : null}
        {versions.ok && versions.data.length === 0 ? <p>None yet.</p> : null}
        {versions.ok ? (
          <ul>
            {versions.data.map((v) => (
              <li key={v.id}>
                Version {v.version_no}
                {v.version_no === doc.current_version_no ? ' (current)' : ''}:{' '}
                <FileLink version={v} />
                {v.ready_at ? `, added ${formatInZone(v.ready_at, lookups.zone)}` : ''}
              </li>
            ))}
          </ul>
        ) : null}
      </section>

      {doc.archived_at ? null : (
        <section>
          <h2>Edit details</h2>
          <ActionForm action={updateDocumentAction} submitLabel="Save">
            <input type="hidden" name="document_id" value={doc.id} />
            <DocumentFields
              categories={lookups.categories}
              values={{
                category_id: doc.category_id,
                title: doc.title,
                description: doc.description,
                audience: doc.audience,
                expires_on: doc.expires_on,
              }}
            />
          </ActionForm>
        </section>
      )}

      <section>
        <h2>{doc.archived_at ? 'Restore' : 'Archive'}</h2>
        {doc.archived_at ? (
          <ActionForm action={archiveDocumentAction} submitLabel="Restore">
            <input type="hidden" name="document_id" value={doc.id} />
            <input type="hidden" name="archived" value="no" />
          </ActionForm>
        ) : (
          <>
            <p>Archived documents are hidden from staff and get no reminders. Files are kept.</p>
            <ConfirmAction
              action={archiveDocumentAction}
              label="Archive"
              question="Yes, archive this document"
              fields={{ document_id: doc.id }}
            />
          </>
        )}
      </section>
    </main>
  );
}
