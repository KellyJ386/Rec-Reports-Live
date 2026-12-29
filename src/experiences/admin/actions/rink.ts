'use server';

// The RinkReports add-on (ADR-0010): allow it (platform admins), link a location to a rink with a
// pairing code, choose which rink alerts open work orders, and unlink. The database checks every
// permission again (two-step sign-in included); nothing here logs a code, a secret or a pass.
import { revalidatePath } from 'next/cache';
import { z } from 'zod';
import { requireOrgMember } from '@/lib/auth';
import {
  BAD_ID,
  NOT_CONFIRMED,
  activeOrgId,
  bad,
  confirmed,
  fromResult,
  good,
  guid,
  str,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { listAllLocations } from '@/domains/organizations';
import {
  RINK_ALERT_KINDS,
  confirmRinkLink,
  endRinkLink,
  previewRinkCode,
  setRinkAddon,
  setRinkAlertWorkOrders,
} from '@/domains/rink-link';

const PATH = '/app/admin/rink';

export async function setRinkAddonAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireOrgMember(orgId);
  const allowed = str(formData, 'allowed') === 'yes';
  if (!allowed && !confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const result = await setRinkAddon(orgId, allowed);
  if (result.ok) revalidatePath(PATH);
  return fromResult(
    formData,
    result,
    allowed
      ? 'The RinkReports add-on is on for this organization.'
      : 'The RinkReports add-on is off. Every rink link has ended.',
  );
}

export async function previewRinkCodeAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await requireOrgMember(await activeOrgId());
  const result = await previewRinkCode(str(formData, 'code'));
  if (!result.ok) return bad(formData, result.message);
  return {
    ok: true,
    message: `That code is for "${result.data.rinkName}". If that is the right rink, link it below.`,
    values: { code: result.data.code },
  };
}

export async function linkRinkAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const membership = await requireOrgMember(orgId);
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, 'Choose a location.');
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const locations = await listAllLocations(orgId);
  const location = locations.ok ? locations.data.find((l) => l.id === locationId) : undefined;
  if (!location) return bad(formData, BAD_ID);
  const result = await confirmRinkLink({
    locationId,
    code: str(formData, 'code'),
    organizationName: membership.organizationName ?? '',
    locationName: location.name,
  });
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(PATH);
  return good(
    `Sent to RinkReports. A manager of "${result.data.rinkName}" must confirm it there within 7 days.`,
  );
}

export async function endRinkLinkAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  await requireOrgMember(await activeOrgId());
  const linkId = guid(formData, 'link_id');
  if (!linkId) return bad(formData, BAD_ID);
  const result = await endRinkLink(linkId);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, 'Unlinked. The rink tiles stop working at once.');
}

const kindsSchema = z.array(z.enum(RINK_ALERT_KINDS)).max(RINK_ALERT_KINDS.length);

export async function setRinkWorkOrdersAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await requireOrgMember(await activeOrgId());
  const linkId = guid(formData, 'link_id');
  if (!linkId) return bad(formData, BAD_ID);
  const kinds = kindsSchema.safeParse(formData.getAll('kind'));
  if (!kinds.success) return bad(formData, 'Choose from the list.');
  const result = await setRinkAlertWorkOrders(linkId, [...new Set(kinds.data)]);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, 'Saved.');
}
