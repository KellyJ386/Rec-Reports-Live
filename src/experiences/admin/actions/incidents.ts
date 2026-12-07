'use server';

// Reviewing reports and managing the report choices. The report's own module decides who may act
// (incidents or accidents = admin at the report's location); the database checks it again.
// Nothing here logs or returns report text.
import { revalidatePath } from 'next/cache';
import { notFound } from 'next/navigation';
import { requireModulePermission } from '@/lib/auth';
import {
  BAD_ID,
  activeOrgId,
  bad,
  fromResult,
  guid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';
import {
  addReportNote,
  archiveLookup,
  getReport,
  listLookups,
  lookupArchiveSchema,
  lookupReorderSchema,
  lookupSaveSchema,
  noteSchema,
  reorderLookups,
  saveLookup,
  statusChangeTakesNote,
  transitionReport,
  transitionSchema,
} from '@/domains/incidents';

const CHOICES_PATH = '/app/admin/incident-choices';

/** The report must exist for the caller; its kind picks the module that gates the action. */
async function gate(orgId: string, id: string) {
  const report = await getReport(orgId, id);
  if (!report.ok || !report.data) notFound();
  const moduleKey = report.data.kind === 'accident' ? 'accidents' : 'incidents';
  await requireModulePermission(orgId, report.data.location_id, moduleKey, 'admin');
  return report.data;
}

function refreshReport(kind: string, id: string) {
  const base = kind === 'accident' ? '/app/admin/accidents' : '/app/admin/incidents';
  revalidatePath(base);
  revalidatePath(`${base}/${id}`);
  revalidatePath('/app/incidents', 'layout');
}

export async function transitionReportAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const id = guid(formData, 'incident_id');
  if (!id) return bad(formData, BAD_ID);
  const parsed = transitionSchema.safeParse({
    incident_id: id,
    status: str(formData, 'status'),
    note: str(formData, 'note') === '' ? null : str(formData, 'note'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const report = await gate(orgId, id);
  const note = parsed.data.note?.trim() ? parsed.data.note : null;
  // The database refuses this too: the reporter of an accident would read the note.
  if (note && !statusChangeTakesNote(report.kind)) {
    return bad(formData, 'An accident status change has no note. Add a note below instead.');
  }
  const result = await transitionReport(id, parsed.data.status, note);
  if (result.ok) refreshReport(report.kind, id);
  return fromResult(formData, result, 'Saved.');
}

export async function addNoteAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const id = guid(formData, 'incident_id');
  if (!id) return bad(formData, BAD_ID);
  const parsed = noteSchema.safeParse({ incident_id: id, body: str(formData, 'body') });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const report = await gate(orgId, id);
  const result = await addReportNote(id, parsed.data.body);
  if (result.ok) refreshReport(report.kind, id);
  return fromResult(formData, result, 'Note added.');
}

async function requireChoicesAdmin(orgId: string) {
  await requireModulePermission(orgId, null, 'incidents', 'admin');
}

export async function saveLookupAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireChoicesAdmin(orgId);
  const existing = str(formData, 'lookup_id').trim();
  const parsed = lookupSaveSchema.safeParse({
    organization_id: orgId,
    kind: str(formData, 'kind'),
    label: str(formData, 'label'),
    lookup_id: existing === '' ? null : existing,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveLookup(parsed.data);
  if (result.ok) revalidatePath(CHOICES_PATH);
  return fromResult(formData, result, parsed.data.lookup_id ? 'Renamed.' : 'Added.');
}

export async function archiveLookupAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireChoicesAdmin(orgId);
  const parsed = lookupArchiveSchema.safeParse({
    lookup_id: str(formData, 'lookup_id').trim(),
    archived: str(formData, 'archived') !== 'no',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await archiveLookup(parsed.data.lookup_id, parsed.data.archived);
  if (result.ok) revalidatePath(CHOICES_PATH);
  return fromResult(formData, result, parsed.data.archived ? 'Archived.' : 'Restored.');
}

/** Move one active choice up or down by one place. The server rebuilds the whole list. */
export async function moveLookupAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireChoicesAdmin(orgId);
  const id = guid(formData, 'lookup_id');
  const direction = str(formData, 'direction') === 'up' ? -1 : 1;
  if (!id) return bad(formData, BAD_ID);
  const all = await listLookups(orgId);
  if (!all.ok) return bad(formData, all.message);
  const row = all.data.find((l) => l.id === id);
  if (!row) return bad(formData, BAD_ID);
  const ids = all.data.filter((l) => l.kind === row.kind).map((l) => l.id);
  const at = ids.indexOf(id);
  const to = at + direction;
  if (to < 0 || to >= ids.length) return { ok: true, message: 'Already there.' };
  [ids[at], ids[to]] = [ids[to] as string, ids[at] as string];
  const parsed = lookupReorderSchema.safeParse({
    organization_id: orgId,
    kind: row.kind,
    lookup_ids: ids,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await reorderLookups(orgId, parsed.data.kind, parsed.data.lookup_ids);
  if (result.ok) revalidatePath(CHOICES_PATH);
  return fromResult(formData, result, 'Moved.');
}
