'use server';

import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireModulePermission } from '@/lib/auth';
import {
  BAD_ID,
  activeOrgId,
  bad,
  guid,
  optionalGuid,
  str,
  type AdminFormState,
} from '@/experiences/admin/actions/helpers';
import {
  answersFromForm,
  clientSubmissionIdSchema,
  getRun,
  runTargetSchema,
  submitAdHocRun,
  submitRun,
} from '@/domains/checklists';
import {
  buildAnswersSchema,
  getFormVersionsByIds,
  getLatestPublishedVersions,
  type FormField,
} from '@/domains/forms';

function refresh() {
  revalidatePath('/app/checklists', 'layout');
  revalidatePath('/app');
  revalidatePath('/app/admin');
}

/**
 * Checks the answers against the fields the database will use, in plain words. The fields come
 * from the server (the run's own version, or the newest published one), never from the browser.
 */
function checkAnswers(
  formData: FormData,
  fields: readonly FormField[],
): { ok: true; answers: Record<string, unknown> } | { ok: false; state: AdminFormState } {
  const parsed = buildAnswersSchema(fields).safeParse(answersFromForm(fields, formData));
  if (!parsed.success) {
    return {
      ok: false,
      state: bad(formData, parsed.error.issues[0]?.message ?? 'Check your answers and try again.'),
    };
  }
  return { ok: true, answers: parsed.data };
}

/** Fill in a scheduled run. Done once: a second try is refused by the database. */
export async function submitRunAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const target = runTargetSchema.safeParse({ run_id: guid(formData, 'run_id') });
  const submission = clientSubmissionIdSchema.safeParse(str(formData, 'client_submission_id'));
  if (!target.success || !('run_id' in target.data) || !submission.success)
    return bad(formData, BAD_ID);
  const run = await getRun(orgId, target.data.run_id);
  if (!run.ok || !run.data) return bad(formData, BAD_ID);
  await requireModulePermission(orgId, run.data.location_id, 'checklists', 'edit');
  const versions = await getFormVersionsByIds(orgId, [run.data.template_version_id]);
  const version = versions.ok ? versions.data[0] : undefined;
  if (!version) return bad(formData, BAD_ID);
  const checked = checkAnswers(formData, version.fields);
  if (!checked.ok) return checked.state;
  const result = await submitRun(target.data.run_id, checked.answers, submission.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`/app/checklists/${result.data}?saved=1`);
}

/** Do a checklist now: no schedule, the newest published version of the form. */
export async function submitAdHocAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  const spaceId = optionalGuid(formData, 'space_id');
  const target = runTargetSchema.safeParse({
    template_id: guid(formData, 'template_id'),
    location_id: guid(formData, 'location_id'),
    space_id: spaceId ?? null,
  });
  const submission = clientSubmissionIdSchema.safeParse(str(formData, 'client_submission_id'));
  if (
    spaceId === undefined ||
    !target.success ||
    !('template_id' in target.data) ||
    !submission.success
  ) {
    return bad(formData, BAD_ID);
  }
  await requireModulePermission(orgId, target.data.location_id, 'checklists', 'edit');
  const latest = await getLatestPublishedVersions(orgId, [target.data.template_id]);
  const version = latest.ok ? latest.data.get(target.data.template_id) : undefined;
  if (!version) return bad(formData, 'This checklist is not published yet.');
  const checked = checkAnswers(formData, version.fields);
  if (!checked.ok) return checked.state;
  const result = await submitAdHocRun(target.data, checked.answers, submission.data);
  if (!result.ok) return bad(formData, result.message);
  refresh();
  redirect(`/app/checklists/${result.data}?saved=1`);
}
