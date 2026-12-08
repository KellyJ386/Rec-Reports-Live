'use server';

import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import { toInt } from '@/lib/text';
import {
  EMPTY_FIELD_ROW,
  applyStarterChecklists,
  archiveFormTemplate,
  describeFieldsProblem,
  fieldsFromRows,
  rowsForFormScope,
  formArchiveSchema,
  formDraftSaveSchema,
  formFieldsSchema,
  formIdSchema,
  formTemplateSaveSchema,
  getFormTemplate,
  publishFormDraft,
  saveFormDraft,
  saveFormTemplate,
  starterApplySchema,
  type FieldRow,
} from '@/domains/forms';
import {
  BAD_ID,
  NOT_CONFIRMED,
  activeOrgId,
  bad,
  confirmed,
  fromResult,
  good,
  guid,
  optionalGuid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';

const FORMS = '/app/admin/forms';

/** The form being changed, read through RLS; its own scope decides who may change it. */
async function formInScope(orgId: string, formData: FormData) {
  const id = guid(formData, 'template_id');
  if (!id) return null;
  const found = await getFormTemplate(orgId, id);
  if (!found.ok || !found.data) return null;
  await requireModulePermission(orgId, found.data.location_id, 'forms', 'admin');
  return found.data;
}

export async function createFormAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  // Blank means every location (organization scope); a place means one location.
  const locationId = optionalGuid(formData, 'location_id');
  if (locationId === undefined) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'forms', 'admin');
  const parsed = formTemplateSaveSchema.safeParse({
    organization_id: orgId,
    location_id: locationId,
    kind: str(formData, 'kind'),
    name: str(formData, 'name'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveFormTemplate(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(FORMS);
  redirect(`${FORMS}/${result.data}`);
}

export async function renameFormAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const form = await formInScope(orgId, formData);
  if (!form) return bad(formData, BAD_ID);
  const parsed = formTemplateSaveSchema.safeParse({
    organization_id: orgId,
    location_id: form.location_id,
    kind: form.kind,
    name: str(formData, 'name'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveFormTemplate(parsed.data, form.id);
  if (result.ok) revalidatePath(FORMS, 'layout');
  return fromResult(formData, result, 'Renamed.');
}

const ROW_LIMIT = 220;

/** The editor rows the person sent: f_<n>_<property> for n from 0. */
function rowsFromForm(formData: FormData): FieldRow[] {
  const count = Math.min(Math.max(toInt(formData.get('row_count')) ?? 0, 0), ROW_LIMIT);
  const rows: FieldRow[] = [];
  for (let i = 0; i < count; i += 1) {
    const get = (name: string) => str(formData, `f_${i}_${name}`);
    rows.push({
      ...EMPTY_FIELD_ROW,
      key: get('key'),
      label: get('label'),
      type: get('type') || 'text',
      required: get('required') === 'yes',
      options: get('options'),
      min: get('min'),
      max: get('max'),
      help: get('help'),
      failCreatesTask: get('task') === 'yes',
      failCreatesWorkOrder: get('wo') === 'yes',
      assetId: get('asset'),
      position: get('position'),
      remove: get('remove') === 'yes',
    });
  }
  return rows;
}

export async function saveFormDraftAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const form = await formInScope(orgId, formData);
  if (!form) return bad(formData, BAD_ID);
  // A form for every location names no asset (20261212000200): an asset id is dropped, not sent.
  const raw = fieldsFromRows(rowsForFormScope(rowsFromForm(formData), form.location_id !== null));
  const checked = formFieldsSchema.safeParse(raw);
  if (!checked.success) {
    return bad(formData, describeFieldsProblem(checked.error.issues, raw));
  }
  const parsed = formDraftSaveSchema.safeParse({ template_id: form.id, fields: checked.data });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveFormDraft(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(`${FORMS}/${form.id}`);
  return good('Saved as a draft. Publish it when it is ready.');
}

export async function publishFormAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const form = await formInScope(orgId, formData);
  if (!form) return bad(formData, BAD_ID);
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const parsed = formIdSchema.safeParse({ template_id: form.id });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await publishFormDraft(parsed.data.template_id);
  if (result.ok) {
    revalidatePath(FORMS, 'layout');
    revalidatePath('/app/checklists', 'layout');
  }
  return fromResult(formData, result, 'Published. A published version cannot be changed.');
}

export async function archiveFormAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const form = await formInScope(orgId, formData);
  if (!form) return bad(formData, BAD_ID);
  const archived = str(formData, 'archived') !== 'no';
  if (archived && !confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const parsed = formArchiveSchema.safeParse({ template_id: form.id, archived });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await archiveFormTemplate(parsed.data.template_id, parsed.data.archived);
  if (result.ok) revalidatePath(FORMS, 'layout');
  return fromResult(formData, result, archived ? 'Archived.' : 'Restored.');
}

/** Add starter checklists to a location as drafts to review and publish. */
export async function applyStartersAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, 'Choose a location.');
  await requireModulePermission(orgId, locationId, 'forms', 'admin');
  // Only keys from the list; the schema refuses anything else.
  const keys = formData.getAll('keys').filter((k): k is string => typeof k === 'string');
  const parsed = starterApplySchema.safeParse({ location_id: locationId, keys });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await applyStarterChecklists(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(FORMS);
  const made = result.data.length;
  return good(
    made === 0
      ? 'Those starter checklists were already added at this location.'
      : `Added ${made} draft ${made === 1 ? 'checklist' : 'checklists'}. Open each one under Forms, review it and publish it.`,
  );
}
