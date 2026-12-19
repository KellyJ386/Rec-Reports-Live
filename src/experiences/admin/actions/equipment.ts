'use server';

// Assets and asset categories. An asset's location is a hidden field (or read back from the
// asset) that the server checks against the caller's equipment = admin level; the database checks
// it again. Categories are organization scope: equipment = admin there.
import { revalidatePath } from 'next/cache';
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
import { blankToNull, dateOrNull } from '@/experiences/maintenance/form';
import {
  archiveAsset,
  archiveCategory,
  assetArchiveSchema,
  assetSaveSchema,
  assetStatusSchema,
  categoryArchiveSchema,
  categorySaveSchema,
  getAsset,
  saveAsset,
  saveCategory,
  setAssetStatus,
} from '@/domains/maintenance';

const PATH = '/app/admin/equipment';

function refresh() {
  revalidatePath(PATH, 'layout');
}

export async function saveAssetAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const assetId = optionalGuid(formData, 'asset_id');
  const spaceId = optionalGuid(formData, 'space_id');
  if (!locationId || assetId === undefined || spaceId === undefined) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'equipment', 'admin');
  if (assetId) {
    // An asset that is edited must be at the location that was checked.
    const existing = await getAsset(orgId, assetId);
    if (!existing.ok || existing.data?.location_id !== locationId) return bad(formData, BAD_ID);
  }
  const parsed = assetSaveSchema.safeParse({
    location_id: locationId,
    category_id: str(formData, 'category_id').trim(),
    name: str(formData, 'name'),
    space_id: spaceId,
    tag: blankToNull(str(formData, 'tag')),
    make: blankToNull(str(formData, 'make')),
    model: blankToNull(str(formData, 'model')),
    serial: blankToNull(str(formData, 'serial')),
    installed_on: dateOrNull(str(formData, 'installed_on')),
    asset_id: assetId,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveAsset(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, assetId ? 'Saved.' : 'Added.');
}

async function assetScope(orgId: string, formData: FormData) {
  const id = guid(formData, 'asset_id');
  if (!id) return null;
  const asset = await getAsset(orgId, id);
  if (!asset.ok || !asset.data) return null;
  await requireModulePermission(orgId, asset.data.location_id, 'equipment', 'admin');
  return asset.data;
}

/** In service, out of service (with a reason) or retired. */
export async function setAssetStatusAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const asset = await assetScope(orgId, formData);
  if (!asset) return bad(formData, BAD_ID);
  const status = str(formData, 'status');
  if (status === 'retired' && !confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const parsed = assetStatusSchema.safeParse({
    asset_id: asset.id,
    status,
    reason: blankToNull(str(formData, 'reason')),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await setAssetStatus(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, 'Saved.');
}

export async function archiveAssetAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const asset = await assetScope(orgId, formData);
  if (!asset) return bad(formData, BAD_ID);
  const parsed = assetArchiveSchema.safeParse({
    asset_id: asset.id,
    archived: str(formData, 'archived') !== 'no',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  if (parsed.data.archived && !confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const result = await archiveAsset(parsed.data.asset_id, parsed.data.archived);
  if (result.ok) refresh();
  return fromResult(formData, result, parsed.data.archived ? 'Archived.' : 'Restored.');
}

// ---- categories (organization scope) ----

export async function saveCategoryAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireModulePermission(orgId, null, 'equipment', 'admin');
  const categoryId = optionalGuid(formData, 'category_id');
  if (categoryId === undefined) return bad(formData, BAD_ID);
  const order = str(formData, 'sort_order').trim();
  const parsed = categorySaveSchema.safeParse({
    organization_id: orgId,
    label: str(formData, 'label'),
    sort_order: order === '' ? null : /^\d{1,6}$/.test(order) ? Number(order) : Number.NaN,
    category_id: categoryId,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveCategory(parsed.data);
  if (result.ok) refresh();
  return fromResult(formData, result, categoryId ? 'Saved.' : 'Added.');
}

export async function archiveCategoryAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireModulePermission(orgId, null, 'equipment', 'admin');
  const parsed = categoryArchiveSchema.safeParse({
    category_id: str(formData, 'category_id').trim(),
    archived: str(formData, 'archived') !== 'no',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await archiveCategory(parsed.data.category_id, parsed.data.archived);
  if (result.ok) refresh();
  return fromResult(formData, result, parsed.data.archived ? 'Archived.' : 'Restored.');
}
