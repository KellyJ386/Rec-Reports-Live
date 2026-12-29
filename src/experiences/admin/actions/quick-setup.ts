'use server';

// A new customer (platform admins) and the starting set of a location (organization admins). The
// database checks who is asking in both. Names and emails are never logged.
import { cookies } from 'next/headers';
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { getSessionContext, redirectIfMfaPending, requireAdmin } from '@/lib/auth';
import { ACTIVE_ORG_COOKIE } from '@/lib/auth/active-org';
import { DENIED_ERROR } from '@/lib/db-errors';
import { canManagePersonAccount, inviteAccount } from '@/domains/identity';
import {
  applyQuickSetup,
  createCustomerOrganization,
  customerSchema,
  isEmptyPlan,
  planFromForm,
  quickSetupSchema,
  resultParam,
} from '@/domains/quick-setup';
import { BAD_ID, activeOrgId, bad, guid, str, zodProblem, type AdminFormState } from './helpers';

/**
 * Creates the customer, opens it as the active organization, and emails its first admin an invite
 * when asked. The invite goes the same way as every other one: the database says yes first, then
 * the provisioning module. A failed invite does not undo the customer; the person's page resends.
 */
export async function createCustomerAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await redirectIfMfaPending();
  const ctx = await getSessionContext();
  if (!ctx.isPlatformAdmin) return bad(formData, DENIED_ERROR);
  const parsed = customerSchema.safeParse({
    name: str(formData, 'name'),
    location_name: str(formData, 'location_name'),
    timezone: str(formData, 'timezone'),
    first_name: str(formData, 'first_name'),
    last_name: str(formData, 'last_name'),
    email: str(formData, 'email').trim(),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const made = await createCustomerOrganization(parsed.data);
  if (!made.ok) return bad(formData, made.message);
  const { organizationId, locationId, personId } = made.data;

  let invite = 'later';
  if (str(formData, 'send_invite') === 'yes') {
    const allowed = await canManagePersonAccount(organizationId, personId);
    const sent = allowed
      ? await inviteAccount({ organizationId, personId, email: parsed.data.email.toLowerCase() })
      : null;
    invite = sent?.ok ? 'sent' : 'failed';
  }
  (await cookies()).set(ACTIVE_ORG_COOKIE, organizationId, {
    httpOnly: true,
    sameSite: 'lax',
    secure: process.env.NODE_ENV === 'production',
    path: '/',
    maxAge: 60 * 60 * 24 * 365,
  });
  redirect(`/app/admin/setup?location=${locationId}&invite=${invite}&person=${personId}`);
}

export async function applyQuickSetupAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await requireAdmin(await activeOrgId());
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  const plan = planFromForm({
    get: (name) => str(formData, name),
    all: (name) => formData.getAll(name).filter((v): v is string => typeof v === 'string'),
  });
  if (isEmptyPlan(plan)) return bad(formData, 'Tick something to add first.');
  const parsed = quickSetupSchema.safeParse({ location_id: locationId, plan });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await applyQuickSetup(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath('/app/admin', 'layout');
  // Away from the form, which would otherwise start again from the suggestions.
  redirect(`/app/admin/setup?location=${locationId}&done=${resultParam(result.data)}`);
}
