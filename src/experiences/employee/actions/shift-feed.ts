'use server';

// A person's own shift calendar feed: turn on, make a new address, turn off. The database acts on
// the caller's own person only. The address is returned once and never logged.
import { revalidatePath } from 'next/cache';
import { requireOrgMember } from '@/lib/auth';
import { getSiteUrl } from '@/lib/env';
import {
  NOT_CONFIRMED,
  activeOrgId,
  bad,
  confirmed,
  fromResult,
  str,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { issueMyShiftFeed, shiftFeedUrl, turnOffMyShiftFeed } from '@/domains/staffing';

const PATH = '/app/schedule/calendar';

export type ShiftFeedState = AdminFormState & { url?: string };

/** Turn on, or make a new address. A new one needs the box ticked (the old one stops working). */
export async function issueShiftFeedAction(
  _previous: ShiftFeedState,
  formData: FormData,
): Promise<ShiftFeedState> {
  const orgId = await activeOrgId();
  await requireOrgMember(orgId);
  if (str(formData, 'rotate') === 'yes' && !confirmed(formData))
    return bad(formData, NOT_CONFIRMED);
  const result = await issueMyShiftFeed(orgId);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(PATH);
  return {
    ok: true,
    message: 'Your shift calendar is on. Copy the address now: it is shown only this once.',
    url: shiftFeedUrl(getSiteUrl(), result.data),
  };
}

export async function turnOffShiftFeedAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  const orgId = await activeOrgId();
  await requireOrgMember(orgId);
  const result = await turnOffMyShiftFeed(orgId);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, 'Turned off. The address no longer works.');
}
