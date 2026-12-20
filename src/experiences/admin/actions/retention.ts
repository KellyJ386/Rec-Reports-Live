'use server';

// Keep periods, legal holds and audit log deletions (audit_log admin). The organization comes from
// the session, never from the form. Each action checks the caller's level first (a 404 otherwise),
// then the database checks everything again: the floors, the hold cap, two different approvers.
// A hold reason is never logged here.
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import {
  BAD_ID,
  NOT_CONFIRMED,
  activeOrgId,
  bad,
  confirmed,
  fromResult,
  good,
  guid,
  optionalGuid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';
import {
  approveAuditDestruction,
  cancelAuditDestruction,
  getLegalHold,
  parseKeepDays,
  placeHoldSchema,
  placeLegalHold,
  releaseHoldSchema,
  releaseLegalHold,
  retentionSettingSchema,
  setRetentionSetting,
} from '@/domains/retention';

const RETENTION = '/app/admin/retention';
const HOLDS = '/app/admin/legal-hold';

export async function setRetentionAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = optionalGuid(formData, 'location_id');
  if (locationId === undefined) return bad(formData, 'Choose a location.');
  await requireModulePermission(orgId, null, 'audit_log', 'admin');
  const keep = str(formData, 'keep_days');
  const reset = keep === 'default';
  const keepDays = reset ? null : parseKeepDays(keep);
  if (keepDays === undefined) return bad(formData, 'Choose how long to keep it.');
  const parsed = retentionSettingSchema.safeParse({
    organization_id: orgId,
    location_id: locationId,
    record_type: str(formData, 'record_type'),
    keep_days: keepDays,
    auto_purge: formData.get('auto_purge') === 'on',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await setRetentionSetting(parsed.data);
  if (result.ok) revalidatePath(RETENTION);
  return fromResult(formData, result, reset ? 'Back to the default.' : 'Saved.');
}

export async function approveDestructionAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const id = guid(formData, 'destruction_id');
  if (!id) return bad(formData, BAD_ID);
  if (!confirmed(formData)) return bad(formData, NOT_CONFIRMED);
  await requireModulePermission(orgId, null, 'audit_log', 'admin');
  const result = await approveAuditDestruction(id);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath(RETENTION);
  return good(
    result.data === 'destroyed'
      ? 'Approved. Those audit log rows are deleted; their archive stays.'
      : 'Approved. A second admin must approve before anything is deleted.',
  );
}

export async function cancelDestructionAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const id = guid(formData, 'destruction_id');
  if (!id) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, null, 'audit_log', 'admin');
  const result = await cancelAuditDestruction(id);
  if (result.ok) revalidatePath(RETENTION);
  return fromResult(formData, result, 'Cancelled. Nothing was deleted.');
}

export async function placeHoldAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const scope = str(formData, 'scope') === 'record' ? 'record' : 'range';
  const reason = str(formData, 'reason');
  let input: unknown;
  if (scope === 'record') {
    input = {
      scope,
      organization_id: orgId,
      record_type: str(formData, 'record_type'),
      record_id: str(formData, 'record_id'),
      reason,
    };
  } else {
    const locationId = optionalGuid(formData, 'location_id');
    if (locationId === undefined) return bad(formData, 'Choose a location.');
    // A hold on every location needs audit_log admin for the organization; one location, there.
    await requireModulePermission(orgId, locationId, 'audit_log', 'admin');
    const type = str(formData, 'record_type').trim();
    input = {
      scope,
      organization_id: orgId,
      location_id: locationId,
      record_type: type === '' ? null : type,
      from_date: str(formData, 'from_date'),
      until_date: str(formData, 'until_date'),
      reason,
    };
  }
  const parsed = placeHoldSchema.safeParse(input);
  if (!parsed.success) return zodProblem(formData, parsed.error);
  // A record hold: the database finds the record's location and checks audit_log admin there.
  const result = await placeLegalHold(parsed.data);
  if (result.ok) revalidatePath(HOLDS);
  return fromResult(formData, result, 'Legal hold placed. Those records will not be deleted.');
}

export async function releaseHoldAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const id = guid(formData, 'hold_id');
  if (!id) return bad(formData, BAD_ID);
  const hold = await getLegalHold(orgId, id);
  if (!hold.ok) return bad(formData, hold.message);
  if (!hold.data) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, hold.data.location_id, 'audit_log', 'admin');
  const parsed = releaseHoldSchema.safeParse({ hold_id: id, reason: str(formData, 'reason') });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await releaseLegalHold(parsed.data);
  if (result.ok) revalidatePath(HOLDS);
  return fromResult(formData, result, 'Released. Those records follow their keep period again.');
}
