'use server';

// Recurring reminders (admins of communications). The database checks the level at the location.
import { revalidatePath } from 'next/cache';
import { requireModuleAdmin, requireOrgMember } from '@/lib/auth';
import {
  reminderSaveSchema,
  reminderStatusSchema,
  saveReminder,
  setReminderStatus,
} from '@/domains/reminders';
import {
  BAD_ID,
  NOT_CONFIRMED,
  activeOrgId,
  bad,
  confirmed,
  fromResult,
  guid,
  optionalGuid,
  str,
  zodProblem,
  type AdminFormState,
} from './helpers';

const PATH = '/app/admin/reminders';

export async function saveReminderAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  const reminderId = optionalGuid(formData, 'reminder_id');
  if (!locationId || reminderId === undefined) return bad(formData, BAD_ID);
  await requireModuleAdmin(orgId, locationId, 'communications');
  const day = str(formData, 'day_of_month').trim();
  const screen = str(formData, 'screen');
  const parsed = reminderSaveSchema.safeParse({
    location_id: locationId,
    reminder_id: reminderId,
    title: str(formData, 'title'),
    body: str(formData, 'body'),
    audience: str(formData, 'audience'),
    job_title_id: optionalGuid(formData, 'job_title_id') ?? null,
    repeats: str(formData, 'repeats'),
    days_of_week: formData.getAll('days_of_week').map(Number),
    day_of_month: day === '' ? null : Number(day),
    at_time: str(formData, 'at_time').slice(0, 5),
    screen: screen === '' ? null : screen,
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await saveReminder(parsed.data);
  revalidatePath(PATH);
  return fromResult(formData, result, reminderId ? 'Saved.' : 'Reminder added.');
}

export async function setReminderStatusAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  await requireOrgMember(await activeOrgId());
  const parsed = reminderStatusSchema.safeParse({
    reminder_id: str(formData, 'reminder_id'),
    status: str(formData, 'status'),
  });
  if (!parsed.success) return bad(formData, BAD_ID);
  if (parsed.data.status === 'archived' && !confirmed(formData)) {
    return bad(formData, NOT_CONFIRMED);
  }
  const result = await setReminderStatus(parsed.data.reminder_id, parsed.data.status);
  revalidatePath(PATH);
  return fromResult(formData, result, 'Saved.');
}
