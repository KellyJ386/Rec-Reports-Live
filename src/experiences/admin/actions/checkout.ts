'use server';

// What may be lent, and for how long. The database checks checkout admin at the equipment's location.
import { revalidatePath } from 'next/cache';
import { requireOrgMember } from '@/lib/auth';
import { lendingSchema, setAssetLending } from '@/domains/checkout';
import { activeOrgId, fromResult, str, zodProblem, type AdminFormState } from './helpers';

export async function setAssetLendingAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await requireOrgMember(await activeOrgId());
  const lendable = str(formData, 'lendable') === 'yes';
  const minutes = str(formData, 'loan_minutes').trim();
  const parsed = lendingSchema.safeParse({
    asset_id: str(formData, 'asset_id'),
    lendable,
    loan_minutes: lendable && minutes !== '' ? Number(minutes) : null,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await setAssetLending(parsed.data);
  revalidatePath('/app/admin/checkout');
  revalidatePath('/app/checkout');
  return fromResult(formData, result, lendable ? 'It can be lent.' : 'It is off the list.');
}
