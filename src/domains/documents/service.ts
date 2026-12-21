// Documents domain services (slice 7c). Reads go through the caller's session client, so RLS
// decides what is visible: staff see the current version of "everyone" documents where documents
// is on; documents admins see their scope's documents, archived ones and every version. Every
// change is a database RPC. Files go to Storage with the person's own session (src/lib/documents/
// storage.ts) at the exact path the database reserved. Titles, descriptions and file names are
// never logged.
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type Result } from '@/lib/db-errors';
import { PAGE_SIZE, fetchClampedPage, type Paged } from '@/lib/paging';
import { getDocumentFile, putDocumentFile } from '@/lib/documents/storage';
import { checkDocumentFile } from './logic';
import type { DocumentCreate, DocumentUpdate } from './schemas';

export type DocumentCategory = Pick<
  Tables<'document_categories'>,
  'id' | 'key' | 'label' | 'sort_order' | 'archived_at'
>;

export type DocumentRow = Pick<
  Tables<'documents'>,
  | 'id'
  | 'organization_id'
  | 'location_id'
  | 'category_id'
  | 'title'
  | 'description'
  | 'audience'
  | 'expires_on'
  | 'current_version_no'
  | 'archived_at'
  | 'created_at'
  | 'updated_at'
>;

export type DocumentVersionRow = Pick<
  Tables<'document_versions'>,
  'id' | 'document_id' | 'version_no' | 'file_name' | 'mime_type' | 'byte_size' | 'ready_at'
>;

/** A document with its current file, if it has one the caller may read. */
export type DocumentListRow = DocumentRow & { current: DocumentVersionRow | null };

const DOCUMENT_COLUMNS =
  'id, organization_id, location_id, category_id, title, description, audience, expires_on, current_version_no, archived_at, created_at, updated_at';
const VERSION_COLUMNS = 'id, document_id, version_no, file_name, mime_type, byte_size, ready_at';

/** The organization's categories, in their order (seeded per organization; at most a few dozen). */
export async function listDocumentCategories(
  orgId: string,
  opts: { includeArchived?: boolean } = {},
): Promise<Result<DocumentCategory[]>> {
  const supabase = await createClient();
  let q = supabase
    .from('document_categories')
    .select('id, key, label, sort_order, archived_at')
    .eq('organization_id', orgId);
  if (!opts.includeArchived) q = q.is('archived_at', null);
  const { data, error } = await q.order('sort_order').order('label').limit(200); // row-cap: categories per organization
  if (error) return failure(error);
  return ok(data ?? []);
}

/** The current files of these documents (one query; RLS hides what the caller may not read). */
async function currentVersions(
  docs: Pick<DocumentRow, 'id' | 'current_version_no'>[],
): Promise<Result<Map<string, DocumentVersionRow>>> {
  const withFile = docs.filter((d) => d.current_version_no > 0);
  const byDoc = new Map<string, DocumentVersionRow>();
  if (withFile.length === 0) return ok(byDoc);
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('document_versions')
    .select(VERSION_COLUMNS)
    .eq('status', 'ready')
    .or(
      withFile
        .map((d) => `and(document_id.eq.${d.id},version_no.eq.${d.current_version_no})`)
        .join(','),
    )
    .limit(withFile.length); // row-cap: one current version per document on the page
  if (error) return failure(error);
  for (const v of data ?? []) byDoc.set(v.document_id, v);
  return ok(byDoc);
}

export type DocumentFilter = {
  /** A location's own documents plus the organization-wide ones; null: every document visible. */
  locationId?: string | null;
  categoryId?: string | null;
  /** active (default), archived or all. */
  status?: 'active' | 'archived' | 'all';
  /** Only documents that expire within this many days (or already expired). */
  expiringWithinDays?: number | null;
  /** Today's local date (YYYY-MM-DD), needed with expiringWithinDays. */
  today?: string;
};

/** One page of documents the caller may see, by expiry (soonest first) then title. */
export async function listDocuments(
  orgId: string,
  filter: DocumentFilter,
  page: number,
  pageSize: number = PAGE_SIZE,
): Promise<Result<Paged<DocumentListRow>>> {
  const supabase = await createClient();
  const res = await fetchClampedPage<DocumentRow>(
    page,
    (from, to) => {
      let q = supabase
        .from('documents')
        .select(DOCUMENT_COLUMNS, { count: 'exact' })
        .eq('organization_id', orgId);
      if (filter.locationId) q = q.or(`location_id.eq.${filter.locationId},location_id.is.null`);
      if (filter.categoryId) q = q.eq('category_id', filter.categoryId);
      const status = filter.status ?? 'active';
      if (status === 'active') q = q.is('archived_at', null);
      if (status === 'archived') q = q.not('archived_at', 'is', null);
      if (filter.expiringWithinDays != null && filter.today) {
        const until = new Date(`${filter.today}T00:00:00Z`);
        until.setUTCDate(until.getUTCDate() + filter.expiringWithinDays);
        q = q.not('expires_on', 'is', null).lte('expires_on', until.toISOString().slice(0, 10));
      }
      return q
        .order('expires_on', { ascending: true, nullsFirst: false })
        .order('title')
        .order('id')
        .range(from, to);
    },
    pageSize,
  );
  if (!res.ok) return res;
  const current = await currentVersions(res.data.rows);
  if (!current.ok) return current;
  return ok({
    ...res.data,
    rows: res.data.rows.map((d) => ({ ...d, current: current.data.get(d.id) ?? null })),
  });
}

/** One document the caller may see, with its current file. */
export async function getDocument(
  orgId: string,
  documentId: string,
): Promise<Result<DocumentListRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('documents')
    .select(DOCUMENT_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', documentId)
    .maybeSingle();
  if (error) return failure(error);
  if (!data) return ok(null);
  const current = await currentVersions([data]);
  if (!current.ok) return current;
  return ok({ ...data, current: current.data.get(data.id) ?? null });
}

/** Every finished version of a document the caller may read (a documents admin: all), newest first. */
export async function listDocumentVersions(
  orgId: string,
  documentId: string,
): Promise<Result<DocumentVersionRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('document_versions')
    .select(VERSION_COLUMNS)
    .eq('organization_id', orgId)
    .eq('document_id', documentId)
    .eq('status', 'ready')
    .order('version_no', { ascending: false })
    .limit(200); // row-cap: at most 200 versions per document
  if (error) return failure(error);
  return ok(data ?? []);
}

export async function createDocument(input: DocumentCreate): Promise<Result<string>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('create_document', {
    p_organization_id: input.organization_id,
    p_location_id: input.location_id,
    p_category_id: input.category_id,
    p_title: input.title,
    p_description: input.description,
    p_audience: input.audience,
    p_expires_on: input.expires_on,
    p_client_submission_id: input.client_submission_id,
  });
  if (error) return failure(error);
  return ok(data);
}

export async function updateDocument(input: DocumentUpdate): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('update_document', {
    p_document_id: input.document_id,
    p_category_id: input.category_id,
    p_title: input.title,
    p_description: input.description,
    p_audience: input.audience,
    p_expires_on: input.expires_on,
  });
  if (error) return failure(error);
  return ok(null);
}

export async function archiveDocument(
  documentId: string,
  archived: boolean,
): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_document', {
    p_document_id: documentId,
    p_archived: archived,
  });
  if (error) return failure(error);
  return ok(null);
}

/**
 * Add a file as the next version of a document: check it, reserve it, upload it to the exact path,
 * finish it. Safe to retry with the same submission id (a replay returns the same version).
 */
export async function addDocumentVersion(
  documentId: string,
  clientSubmissionId: string,
  fileName: string,
  bytes: Uint8Array,
): Promise<Result<number>> {
  const checked = checkDocumentFile(fileName, bytes);
  if (!checked.ok) return checked;
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('begin_document_version', {
    p_document_id: documentId,
    p_file_name: checked.data.fileName,
    p_mime_type: checked.data.mimeType,
    p_byte_size: checked.data.byteSize,
    p_client_submission_id: clientSubmissionId,
  });
  if (error) return failure(error);
  const reserved = data?.[0];
  if (!reserved) return failure({ message: 'not allowed', code: '42501' });
  // A replay of a version that is already finished (or whose file already arrived) needs no upload.
  const early = await supabase.rpc('finish_document_version', {
    p_version_id: reserved.version_id,
  });
  if (!early.error) return ok(early.data);
  if (!/did not arrive/i.test(early.error.message ?? '')) return failure(early.error);
  const put = await putDocumentFile(reserved.storage_path, bytes, checked.data.mimeType);
  if (!put.ok) return put;
  const finished = await supabase.rpc('finish_document_version', {
    p_version_id: reserved.version_id,
  });
  if (finished.error) return failure(finished.error);
  return ok(finished.data);
}

export type OpenedDocument = { bytes: Uint8Array; fileName: string; mimeType: string };

/** The bytes of one version, if the caller may read it (the database checks every time). */
export async function openDocumentVersion(versionId: string): Promise<Result<OpenedDocument>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('open_document_version', { p_version_id: versionId });
  if (error) return failure(error);
  const row = data?.[0];
  if (!row) return failure({ message: 'not allowed', code: '42501' });
  const file = await getDocumentFile(row.storage_path);
  if (!file.ok) return file;
  if (file.data.length !== row.byte_size)
    return { ok: false, message: 'That file could not be opened.' };
  return ok({ bytes: file.data, fileName: row.file_name, mimeType: row.mime_type });
}
