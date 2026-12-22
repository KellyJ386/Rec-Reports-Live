'use server';

// Public links of a location's facility schedule (facility_schedule = admin there): turn a link
// on or make a new one (the old one stops working), turn it off, and what it shows. The location
// and kind come from hidden fields that the server checks against the caller's access; the
// database checks them again. A new link's address is returned once, to this form only: the
// database keeps only a SHA-256 of its token, so it can never be shown again. Never logged.
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import { getSiteUrl } from '@/lib/env';
import {
  BAD_ID,
  NOT_CONFIRMED,
  activeOrgId,
  bad,
  confirmed,
  good,
  guid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';
import {
  issuePublicLink,
  publicLinkKindLabel,
  publicLinkOptionsSchema,
  publicLinkTargetSchema,
  publicLinkUrl,
  setPublicLinkOptions,
  turnOffPublicLink,
} from '@/domains/scheduling';
import { readLinkDays } from '../public-link-form';

const PATH = '/app/admin/facility';

export type PublicLinkState = AdminFormState & { url?: string };

/** Turn on, or make a new link. Making a new one needs the box ticked (the old link stops working). */
export async function issuePublicLinkAction(
  _previous: PublicLinkState,
  formData: FormData,
): Promise<PublicLinkState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'admin');
  const parsed = publicLinkTargetSchema.safeParse({
    location_id: locationId,
    kind: str(formData, 'kind'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  if (str(formData, 'rotate') === 'yes' && !confirmed(formData))
    return bad(formData, NOT_CONFIRMED);
  const result = await issuePublicLink(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(PATH);
  return {
    ok: true,
    message: `${publicLinkKindLabel(parsed.data.kind)} is on. Copy the address now: it is shown only this once.`,
    url: publicLinkUrl(getSiteUrl(), parsed.data.kind, result.data),
  };
}

export async function turnOffPublicLinkAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'admin');
  const parsed = publicLinkTargetSchema.safeParse({
    location_id: locationId,
    kind: str(formData, 'kind'),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await turnOffPublicLink(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(PATH);
  return good(`${publicLinkKindLabel(parsed.data.kind)} is off. Its address no longer works.`);
}

export async function savePublicLinkOptionsAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'admin');
  const parsed = publicLinkOptionsSchema.safeParse({
    location_id: locationId,
    kind: str(formData, 'kind'),
    show_public_titles: str(formData, 'show_public_titles') === 'yes',
    days_ahead: readLinkDays(str(formData, 'days_ahead')),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await setPublicLinkOptions(parsed.data);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(PATH);
  return good('Saved.');
}
