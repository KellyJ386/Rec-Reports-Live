'use server';

// The equipment desk: lend, give more time, take back. The database checks the checkout level at the
// equipment's own location and allows one open loan at a time. Borrowers are never logged.
import { redirect } from 'next/navigation';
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
} from '@/experiences/admin/actions/helpers';
import { getLocation } from '@/domains/organizations';
import {
  checkOutAsset,
  checkOutSchema,
  extendCheckout,
  extendSchema,
  returnAsset,
  returnSchema,
} from '@/domains/checkout';
import { zonedLocalToUtc } from '@/lib/time';

const PATH = '/app/checkout';

/** The place the form was shown for (checked), and the typed due time as an instant. */
async function placeAndDue(formData: FormData) {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return null;
  await requireModulePermission(orgId, locationId, 'checkout', 'edit');
  const location = await getLocation(orgId, locationId);
  if (!location.ok || !location.data) return null;
  const typed = str(formData, 'due_at').trim();
  return {
    locationId,
    typed,
    dueAt: typed === '' ? null : zonedLocalToUtc(typed, location.data.timezone),
  };
}

export async function checkOutAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const at = await placeAndDue(formData);
  if (!at) return bad(formData, BAD_ID);
  if (at.typed !== '' && at.dueAt === null) return bad(formData, 'Enter when it is due back.');
  const parsed = checkOutSchema.safeParse({
    asset_id: str(formData, 'asset_id'),
    borrower_kind: str(formData, 'borrower_kind'),
    borrower_name: str(formData, 'borrower_name'),
    borrower_contact: str(formData, 'borrower_contact'),
    due_at: at.dueAt,
    client_submission_id: str(formData, 'client_submission_id'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await checkOutAsset(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(PATH);
  redirect(`${PATH}?location=${at.locationId}&saved=out`);
}

export async function extendCheckoutAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const at = await placeAndDue(formData);
  if (!at) return bad(formData, BAD_ID);
  const parsed = extendSchema.safeParse({
    checkout_id: str(formData, 'checkout_id'),
    due_at: at.dueAt,
  });
  if (!parsed.success) return bad(formData, 'Enter when it is due back.');
  const result = await extendCheckout(parsed.data.checkout_id, parsed.data.due_at);
  revalidatePath(PATH);
  return fromResult(formData, result, 'New time saved.');
}

export async function returnAssetAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const at = await placeAndDue(formData);
  if (!at) return bad(formData, BAD_ID);
  const parsed = returnSchema.safeParse({
    checkout_id: str(formData, 'checkout_id'),
    condition: str(formData, 'condition'),
    note: str(formData, 'note'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await returnAsset(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(PATH);
  redirect(
    `${PATH}?location=${at.locationId}&saved=${parsed.data.condition === 'ok' ? 'in' : 'broken'}`,
  );
}
