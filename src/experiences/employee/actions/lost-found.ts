'use server';

// Lost and found for staff: log a found item, correct it, hand it back. The location comes from a
// hidden field that the server checks against the caller's level; an item's own location is checked
// by the database. What was found and who collected it are never logged.
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission, requireOrgMember } from '@/lib/auth';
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
} from '@/experiences/admin/actions/helpers';
import { getLocation } from '@/domains/organizations';
import {
  lostItemRecordSchema,
  lostItemReturnSchema,
  lostItemUpdateSchema,
  recordLostItem,
  returnLostItem,
  updateLostItem,
} from '@/domains/lost-found';
import { zonedLocalToUtc } from '@/lib/time';

const PATH = '/app/lost-found';

export async function recordLostItemAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'lost_found', 'edit');
  const location = await getLocation(orgId, locationId);
  if (!location.ok || !location.data) return bad(formData, BAD_ID);
  const typed = str(formData, 'found_at').trim();
  const foundAt = typed === '' ? null : zonedLocalToUtc(typed, location.data.timezone);
  if (typed !== '' && foundAt === null) {
    return bad(formData, 'Enter the date and time it was found.');
  }
  const parsed = lostItemRecordSchema.safeParse({
    location_id: locationId,
    client_submission_id: str(formData, 'client_submission_id'),
    found_at: foundAt,
    category: str(formData, 'category'),
    description: str(formData, 'description'),
    space_id: optionalGuid(formData, 'space_id') ?? null,
    found_place: str(formData, 'found_place'),
    kept_at: str(formData, 'kept_at'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await recordLostItem(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(PATH);
  redirect(`${PATH}?location=${locationId}&saved=1`);
}

export async function updateLostItemAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await requireOrgMember(await activeOrgId());
  const parsed = lostItemUpdateSchema.safeParse({
    item_id: str(formData, 'item_id'),
    category: str(formData, 'category'),
    description: str(formData, 'description'),
    space_id: optionalGuid(formData, 'space_id') ?? null,
    found_place: str(formData, 'found_place'),
    kept_at: str(formData, 'kept_at'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await updateLostItem(parsed.data);
  revalidatePath(PATH);
  return fromResult(formData, result, 'Saved.');
}

export async function returnLostItemAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await requireOrgMember(await activeOrgId());
  const parsed = lostItemReturnSchema.safeParse({
    item_id: str(formData, 'item_id'),
    returned_to: str(formData, 'returned_to'),
    note: str(formData, 'note'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await returnLostItem(parsed.data);
  revalidatePath(PATH);
  return fromResult(formData, result, 'Handed back.');
}
