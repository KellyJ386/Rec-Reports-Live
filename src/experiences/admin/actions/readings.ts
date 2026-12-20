'use server';

// Managing reading types at a location (readings = admin there): add or change one, turn it on or
// back into a draft, archive or restore it, and add the starter readings as drafts. The location
// comes from a hidden field that the server checks against the caller's access; a type must belong
// to that location (read with the caller's session). The database checks everything again.
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import {
  BAD_ID,
  activeOrgId,
  bad,
  fromResult,
  guid,
  optionalGuid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';
import { readingTypeFromForm } from '@/experiences/readings/form';
import {
  applyStarterReadingTypes,
  archiveReadingType,
  listReadingTypes,
  readingTypeArchiveSchema,
  readingTypeSaveSchema,
  readingTypeStatusSchema,
  saveReadingType,
  setReadingTypeStatus,
  startersApplySchema,
} from '@/domains/readings';

const PATH = '/app/admin/readings';

/** The caller is a readings admin at the form's location, and the type (if any) is one of its own. */
async function checkPlace(
  formData: FormData,
  typeField: string | null,
): Promise<{ locationId: string; typeId: string | null; spaceId: string | null } | null> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return null;
  await requireModulePermission(orgId, locationId, 'readings', 'admin');
  if (typeField === null) return { locationId, typeId: null, spaceId: null };
  const typeId = guid(formData, typeField);
  if (!typeId) return null;
  const types = await listReadingTypes(orgId, locationId, { includeArchived: true });
  const type = types.ok ? types.data.find((t) => t.id === typeId) : undefined;
  if (!type) return null;
  return { locationId, typeId, spaceId: type.space_id };
}

export async function saveReadingTypeAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const existing = str(formData, 'reading_type_id').trim() !== '';
  const place = await checkPlace(formData, existing ? 'reading_type_id' : null);
  if (!place) return bad(formData, BAD_ID);
  let spaceId = place.spaceId;
  if (!existing) {
    const chosen = optionalGuid(formData, 'space_id');
    if (chosen === undefined) return bad(formData, BAD_ID);
    spaceId = chosen;
  }
  const parsed = readingTypeSaveSchema.safeParse(
    readingTypeFromForm(formData, {
      locationId: place.locationId,
      readingTypeId: place.typeId,
      spaceId,
    }),
  );
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveReadingType(parsed.data);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, existing ? 'Saved.' : 'Added. It is in use now.');
}

export async function setReadingTypeStatusAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const place = await checkPlace(formData, 'reading_type_id');
  if (!place || !place.typeId) return bad(formData, BAD_ID);
  const parsed = readingTypeStatusSchema.safeParse({
    reading_type_id: place.typeId,
    status: str(formData, 'status'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await setReadingTypeStatus(parsed.data.reading_type_id, parsed.data.status);
  if (result.ok) revalidatePath(PATH);
  return fromResult(
    formData,
    result,
    parsed.data.status === 'active' ? 'In use now.' : 'Now a draft.',
  );
}

export async function archiveReadingTypeAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const place = await checkPlace(formData, 'reading_type_id');
  if (!place || !place.typeId) return bad(formData, BAD_ID);
  const parsed = readingTypeArchiveSchema.safeParse({
    reading_type_id: place.typeId,
    archived: str(formData, 'archived') !== 'no',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await archiveReadingType(parsed.data.reading_type_id, parsed.data.archived);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, parsed.data.archived ? 'Archived.' : 'Restored.');
}

export async function applyStartersAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const place = await checkPlace(formData, null);
  if (!place) return bad(formData, BAD_ID);
  const parsed = startersApplySchema.safeParse({
    location_id: place.locationId,
    keys: formData.getAll('keys'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await applyStarterReadingTypes(place.locationId, parsed.data.keys);
  if (result.ok) revalidatePath(PATH);
  if (!result.ok) return bad(formData, result.message);
  const n = result.data.length;
  return fromResult(
    formData,
    result,
    n === 0
      ? 'Those starters are already here.'
      : `Added ${n} as drafts. Check them, then tap "Turn on".`,
  );
}
