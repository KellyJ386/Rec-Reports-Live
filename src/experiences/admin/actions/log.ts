'use server';

// Managing the daily log categories (organization scope: daily_log = admin). The database checks
// the same rule again. Nothing here touches an entry.
import { revalidatePath } from 'next/cache';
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
  categoryArchiveSchema,
  categorySaveSchema,
  archiveCategory,
  listCategories,
  moveCategoryPlan,
  saveCategory,
} from '@/domains/daily-log';

const PATH = '/app/admin/log-categories';

async function requireCategoriesAdmin(orgId: string) {
  await requireModulePermission(orgId, null, 'daily_log', 'admin');
}

export async function saveCategoryAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireCategoriesAdmin(orgId);
  const existing = str(formData, 'category_id').trim();
  const parsed = categorySaveSchema.safeParse({
    organization_id: orgId,
    label: str(formData, 'label'),
    category_id: existing === '' ? null : existing,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveCategory(parsed.data);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, parsed.data.category_id ? 'Renamed.' : 'Added.');
}

export async function archiveCategoryAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireCategoriesAdmin(orgId);
  const parsed = categoryArchiveSchema.safeParse({
    category_id: str(formData, 'category_id').trim(),
    archived: str(formData, 'archived') !== 'no',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await archiveCategory(parsed.data.category_id, parsed.data.archived);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, parsed.data.archived ? 'Archived.' : 'Restored.');
}

/** Move one active category up or down by one place. The server works out the new order. */
export async function moveCategoryAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireCategoriesAdmin(orgId);
  const id = guid(formData, 'category_id');
  if (!id) return bad(formData, BAD_ID);
  const direction = str(formData, 'direction') === 'up' ? 'up' : 'down';
  const all = await listCategories(orgId);
  if (!all.ok) return bad(formData, all.message);
  if (!all.data.some((c) => c.id === id)) return bad(formData, BAD_ID);
  const plan = moveCategoryPlan(all.data, id, direction);
  if (plan.length === 0) return { ok: true, message: 'Already there.' };
  for (const row of plan) {
    const parsed = categorySaveSchema.safeParse({
      organization_id: orgId,
      label: row.label,
      sort_order: row.sort_order,
      category_id: row.id,
    });
    if (!parsed.success) return zodProblem(formData, parsed.error);
    const result = await saveCategory(parsed.data);
    if (!result.ok) {
      revalidatePath(PATH);
      return bad(formData, result.message);
    }
  }
  revalidatePath(PATH);
  return { ok: true, message: 'Moved.' };
}
