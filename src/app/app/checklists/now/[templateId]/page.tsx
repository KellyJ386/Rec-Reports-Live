import Link from 'next/link';
import { notFound } from 'next/navigation';
import { z } from 'zod';
import { ErrorMessage } from '@/experiences/admin/ui';
import { guidParam } from '@/experiences/admin/page-params';
import { requireStaffArea } from '@/experiences/employee/access';
import { submitAdHocAction } from '@/experiences/employee/actions/checklists';
import { StaffNav } from '@/experiences/employee/ui';
import { FieldInputs } from '@/experiences/checklists/fields';
import { FillForm } from '@/experiences/checklists/fill-form';
import { newSubmissionId } from '@/experiences/checklists/ids';
import { requireModulePermission } from '@/lib/auth';
import { firstParam } from '@/lib/paging';
import { getFormTemplate, getLatestPublishedVersions } from '@/domains/forms';
import { getLocation } from '@/domains/organizations';
import { listSpaces } from '@/domains/resources';

export const metadata = { title: 'Do a checklist now | Rec Reports' };

export default async function DoChecklistNowFormPage({
  params,
  searchParams,
}: {
  params: Promise<{ templateId: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const templateId = guidParam((await params).templateId);
  const location = z.guid().safeParse(firstParam((await searchParams).location));
  if (!location.success) notFound();
  const { orgId, access } = await requireStaffArea();
  if (!access.checklistsEdit) notFound();
  await requireModulePermission(orgId, location.data, 'checklists', 'edit');
  const [form, place, spaces, versions] = await Promise.all([
    getFormTemplate(orgId, templateId),
    getLocation(orgId, location.data),
    listSpaces(orgId, location.data),
    getLatestPublishedVersions(orgId, [templateId]),
  ]);
  if (!form.ok) return <ErrorMessage message={form.message} />;
  if (!form.data || form.data.kind !== 'checklist' || form.data.archived_at) notFound();
  if (form.data.location_id !== null && form.data.location_id !== location.data) notFound();
  const version = versions.ok ? versions.data.get(templateId) : undefined;

  return (
    <main>
      <h1>{form.data.name}</h1>
      <StaffNav access={access} />
      <p>
        <Link href="/app/checklists/now">Pick another</Link>
        {place.ok && place.data ? ` | ${place.data.name}` : ''}
      </p>
      {!version ? (
        <p>This checklist is not published yet.</p>
      ) : (
        <FillForm action={submitAdHocAction} submitLabel="Submit">
          <input type="hidden" name="template_id" value={templateId} />
          <input type="hidden" name="location_id" value={location.data} />
          <input type="hidden" name="client_submission_id" value={newSubmissionId()} />
          {spaces.ok && spaces.data.length > 0 ? (
            <p>
              <label>
                Space (optional){' '}
                <select name="space_id" defaultValue="">
                  <option value="">Not a particular space</option>
                  {spaces.data
                    .filter((s) => !s.archived_at)
                    .map((s) => (
                      <option key={s.id} value={s.id}>
                        {s.name}
                      </option>
                    ))}
                </select>
              </label>
            </p>
          ) : null}
          <FieldInputs fields={version.fields} />
        </FillForm>
      )}
    </main>
  );
}
