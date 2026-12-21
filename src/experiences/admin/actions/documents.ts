'use server';

// Documents (slice 7c): add, edit, archive and restore. The document's scope (a location, or the
// whole organization) is checked against the caller's documents = admin level here and again in
// the database. Files are added through the upload route (/app/admin/documents/<id>/file), not here.
// Titles and descriptions are never logged.
import { revalidatePath } from 'next/cache';
import { redirect } from 'next/navigation';
import { requireModulePermission } from '@/lib/auth';
import {
  BAD_ID,
  NOT_CONFIRMED,
  activeOrgId,
  bad,
  confirmed,
  fromResult,
  guid,
  optionalGuid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';
import {
  archiveDocument,
  createDocument,
  documentCreateSchema,
  documentUpdateSchema,
  getDocument,
  updateDocument,
} from '@/domains/documents';

const PATH = '/app/admin/documents';

function refresh() {
  revalidatePath(PATH, 'layout');
  revalidatePath('/app/documents');
}

/** The scope field: "org" for the whole organization, or a location id. */
function scopeOf(formData: FormData): string | null | undefined {
  const raw = str(formData, 'location_id').trim();
  if (raw === 'org') return null;
  return optionalGuid(formData, 'location_id') ?? undefined;
}

export async function createDocumentAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = scopeOf(formData);
  const submissionId = guid(formData, 'client_submission_id');
  if (locationId === undefined || !submissionId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'documents', 'admin');
  const parsed = documentCreateSchema.safeParse({
    organization_id: orgId,
    location_id: locationId,
    client_submission_id: submissionId,
    category_id: str(formData, 'category_id').trim(),
    title: str(formData, 'title'),
    description: str(formData, 'description'),
    audience: str(formData, 'audience'),
    expires_on: str(formData, 'expires_on').trim(),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await createDocument(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`${PATH}/${result.data}?added=1`);
}

/** The document, if the caller is a documents admin of its scope (else null). */
async function adminDocument(orgId: string, formData: FormData) {
  const id = guid(formData, 'document_id');
  if (!id) return null;
  const doc = await getDocument(orgId, id);
  if (!doc.ok || !doc.data) return null;
  await requireModulePermission(orgId, doc.data.location_id, 'documents', 'admin');
  return doc.data;
}

export async function updateDocumentAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const doc = await adminDocument(orgId, formData);
  if (!doc) return bad(formData, BAD_ID);
  const parsed = documentUpdateSchema.safeParse({
    document_id: doc.id,
    category_id: str(formData, 'category_id').trim(),
    title: str(formData, 'title'),
    description: str(formData, 'description'),
    audience: str(formData, 'audience'),
    expires_on: str(formData, 'expires_on').trim(),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await updateDocument(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Saved.');
}

export async function archiveDocumentAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const doc = await adminDocument(orgId, formData);
  if (!doc) return bad(formData, BAD_ID);
  const archive = str(formData, 'archived') !== 'no';
  if (archive && !confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const result = await archiveDocument(doc.id, archive);
  if (result.ok) refresh();
  return fromResult(formData, result, archive ? 'Archived.' : 'Restored.');
}
