'use server';

// "Push now" on the push screens (Phase 13): copy a form or checklist, or a workflow rule, to other
// locations. The database checks admin at the source and at every target and does all or nothing;
// it refuses when the source or a target changed after the preview.
import { redirect } from 'next/navigation';
import { revalidatePath } from 'next/cache';
import { requireOrgMember } from '@/lib/auth';
import { formPushSchema, pushForm } from '@/domains/forms';
import { pushWorkflowRule, rulePushSchema } from '@/domains/workflows';
import { readExpect } from '../push-form';
import { BAD_ID, activeOrgId, bad, str, zodProblem, type AdminFormState } from './helpers';

function chosen(formData: FormData): string[] {
  return formData.getAll('to').filter((v): v is string => typeof v === 'string');
}

export async function pushFormAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireOrgMember(orgId);
  const expect = readExpect(str(formData, 'expect'));
  if (!expect) return bad(formData, BAD_ID);
  const parsed = formPushSchema.safeParse({
    template_id: str(formData, 'template_id'),
    location_ids: chosen(formData),
    publish: str(formData, 'publish') === 'yes',
    schedule: str(formData, 'schedule') === 'yes',
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await pushForm(parsed.data, expect);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath('/app/admin/forms', 'layout');
  revalidatePath('/app/admin/checklists');
  const changed = result.data.filter(
    (r) => r.outcome === 'new' || r.outcome === 'change' || r.schedule_added > 0,
  ).length;
  const left = result.data.filter((r) => r.outcome === 'has_draft').length;
  // Back to step 1 with the result: the preview would say "already the same" now.
  redirect(`/app/admin/forms/${parsed.data.template_id}/push?pushed=${changed}&left=${left}`);
}

export async function pushWorkflowRuleAction(
  _previous: AdminFormState,
  formData: FormData,
): Promise<AdminFormState> {
  const orgId = await activeOrgId();
  await requireOrgMember(orgId);
  const expect = readExpect(str(formData, 'expect'));
  if (!expect) return bad(formData, BAD_ID);
  const parsed = rulePushSchema.safeParse({
    rule_id: str(formData, 'rule_id'),
    location_ids: chosen(formData),
  });
  if (!parsed.success) return zodProblem(formData, parsed.error);
  const result = await pushWorkflowRule(parsed.data, expect);
  if (!result.ok) return bad(formData, result.message);
  revalidatePath('/app/admin/workflow-rules', 'layout');
  revalidatePath('/app/admin/task-templates');
  const changed = result.data.filter((r) => r.outcome === 'new' || r.outcome === 'change').length;
  const left = result.data.filter((r) => r.outcome === 'several').length;
  redirect(`/app/admin/workflow-rules/${parsed.data.rule_id}/push?pushed=${changed}&left=${left}`);
}
