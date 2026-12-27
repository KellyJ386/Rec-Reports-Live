'use server';

// Lost and found for admins of the module: give an item away once its holding time is over, reopen a
// closed one, and set the holding time. The database checks the level at the item's own location.
import { revalidatePath } from 'next/cache';
import { requireModuleAdmin, requireOrgMember } from '@/lib/auth';
import {
  disposeLostItem,
  holdDaysSchema,
  lostItemDisposeSchema,
  reopenLostItem,
  setHoldDays,
} from '@/domains/lost-found';
import {
  BAD_ID,
  NOT_CONFIRMED,
  activeOrgId,
  bad,
  confirmed,
  fromResult,
  guid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';

function refresh() {
  revalidatePath('/app/lost-found');
  revalidatePath('/app/admin/lost-found');
}

export async function disposeLostItemAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await requireOrgMember(await activeOrgId());
  const parsed = lostItemDisposeSchema.safeParse({
    item_id: str(formData, 'item_id'),
    disposal: str(formData, 'disposal'),
    note: str(formData, 'note'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await disposeLostItem(parsed.data);
  refresh();
  return fromResult(formData, result, 'Closed.');
}

export async function reopenLostItemAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await requireOrgMember(await activeOrgId());
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const id = guid(formData, 'item_id');
  if (!id) return bad(formData, BAD_ID);
  const result = await reopenLostItem(id);
  refresh();
  return fromResult(formData, result, 'The item is held again.');
}

export async function setHoldDaysAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const parsed = holdDaysSchema.safeParse({
    location_id: str(formData, 'location_id'),
    hold_days: str(formData, 'hold_days'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  await requireModuleAdmin(orgId, parsed.data.location_id, 'lost_found');
  const result = await setHoldDays(parsed.data.location_id, parsed.data.hold_days);
  refresh();
  return fromResult(formData, result, 'Holding time saved.');
}
