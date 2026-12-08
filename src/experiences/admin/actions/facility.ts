'use server';

// Booking task templates and coverage rules at a location (facility_schedule = admin there). The
// location comes from a hidden field that the server checks against the caller's access; the
// database checks it again. A row that is archived or restored must belong to that location.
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
import {
  archiveBookingTaskTemplate,
  archiveCoverageRule,
  coverageRuleArchiveSchema,
  coverageRuleSaveSchema,
  listBookingTaskTemplates,
  listCoverageRules,
  saveBookingTaskTemplate,
  saveCoverageRule,
  taskTemplateArchiveSchema,
  taskTemplateSaveSchema,
} from '@/domains/scheduling';

const PATH = '/app/admin/facility';

/** A whole number from a text box; NaN (refused by the schema) for anything else. */
function wholeNumber(text: string): number {
  const t = text.trim();
  return /^\d{1,5}$/.test(t) ? Number(t) : Number.NaN;
}

export async function saveBookingTaskAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'admin');
  const existing = optionalGuid(formData, 'booking_task_template_id');
  if (existing === undefined) return bad(formData, BAD_ID);
  const parsed = taskTemplateSaveSchema.safeParse({
    location_id: locationId,
    booking_kind: str(formData, 'booking_kind'),
    task_template_id: str(formData, 'task_template_id').trim(),
    anchor: str(formData, 'anchor'),
    offset_minutes: wholeNumber(str(formData, 'offset_minutes')),
    booking_task_template_id: existing,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveBookingTaskTemplate(parsed.data);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, existing ? 'Saved.' : 'Added.');
}

export async function archiveBookingTaskAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'admin');
  const parsed = taskTemplateArchiveSchema.safeParse({
    booking_task_template_id: str(formData, 'booking_task_template_id').trim(),
    archived: str(formData, 'archived') !== 'no',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const rows = await listBookingTaskTemplates(orgId, locationId, true);
  if (!rows.ok || !rows.data.some((r) => r.id === parsed.data.booking_task_template_id)) {
    return bad(formData, BAD_ID);
  }
  const result = await archiveBookingTaskTemplate(
    parsed.data.booking_task_template_id,
    parsed.data.archived,
  );
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, parsed.data.archived ? 'Archived.' : 'Restored.');
}

export async function saveCoverageRuleAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'admin');
  const existing = optionalGuid(formData, 'rule_id');
  const spaceId = optionalGuid(formData, 'space_id');
  const spaceKindId = optionalGuid(formData, 'space_kind_id');
  if (existing === undefined || spaceId === undefined || spaceKindId === undefined) {
    return bad(formData, BAD_ID);
  }
  const kind = str(formData, 'booking_kind').trim();
  const parsed = coverageRuleSaveSchema.safeParse({
    location_id: locationId,
    position_id: str(formData, 'position_id').trim(),
    min_staff: wholeNumber(str(formData, 'min_staff')),
    booking_kind: kind === '' ? null : kind,
    space_id: spaceId,
    space_kind_id: spaceKindId,
    rule_id: existing,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveCoverageRule(parsed.data);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, existing ? 'Saved.' : 'Added.');
}

export async function archiveCoverageRuleAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'facility_schedule', 'admin');
  const parsed = coverageRuleArchiveSchema.safeParse({
    rule_id: str(formData, 'rule_id').trim(),
    archived: str(formData, 'archived') !== 'no',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const rows = await listCoverageRules(orgId, locationId, true);
  if (!rows.ok || !rows.data.some((r) => r.id === parsed.data.rule_id)) {
    return bad(formData, BAD_ID);
  }
  const result = await archiveCoverageRule(parsed.data.rule_id, parsed.data.archived);
  if (result.ok) revalidatePath(PATH);
  return fromResult(formData, result, parsed.data.archived ? 'Archived.' : 'Restored.');
}
