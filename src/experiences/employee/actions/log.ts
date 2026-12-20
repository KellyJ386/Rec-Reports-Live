'use server';

// The daily log: adding an entry (or a handoff, or a correction) and marking a handoff read. The
// location comes from a hidden field that the server checks against the caller's access. An entry
// body is free text: nothing here logs it or puts it in a URL.
import { redirect } from 'next/navigation';
import { notFound } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import {
  BAD_ID,
  activeOrgId,
  bad,
  guid,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import { logEntryFromForm } from '@/experiences/employee/log-input';
import { getEntry, markHandoffRead, postEntry } from '@/domains/daily-log';

function refresh() {
  revalidatePath('/app/log');
  revalidatePath('/app');
}

/**
 * Add to the log. A repeat with the same submission id returns the first entry. The form is read
 * by logEntryFromForm, which the offline sync uses too (corrections stay online only there).
 */
export async function postEntryAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const locationId = guid(formData, 'location_id');
  if (!locationId) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, locationId, 'daily_log', 'edit');
  const parsed = logEntryFromForm(formData, { locationId, allowCorrection: true });
  if (!parsed.ok) return bad(formData, parsed.message);
  const result = await postEntry(parsed.value);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`/app/log?location=${locationId}&added=1`);
}

/** Mark a handoff read by the caller. */
export async function markReadAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const id = guid(formData, 'entry_id');
  if (!id) return bad(formData, BAD_ID);
  const entry = await getEntry(orgId, id);
  if (!entry.ok || !entry.data) notFound();
  await requireModulePermission(orgId, entry.data.location_id, 'daily_log', 'view');
  const result = await markHandoffRead(id);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  return { ok: true, message: 'Marked read.' };
}
