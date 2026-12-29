import Link from 'next/link';
import { notFound } from 'next/navigation';
import { hasPermission, requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import {
  archiveFormAction,
  publishFormAction,
  renameFormAction,
  saveFormDraftAction,
} from '@/experiences/admin/actions/forms';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { guidParam } from '@/experiences/admin/page-params';
import { ArchivedMark, ErrorMessage, ViewOnlyNote } from '@/experiences/admin/ui';
import { FormFieldEditor, type AssetChoice } from '@/experiences/admin/form-field-editor';
import { FillForm } from '@/experiences/checklists/fill-form';
import { formatInZone } from '@/lib/time';
import { fieldTypeLabel, formKindLabel, getFormTemplate, listFormVersions } from '@/domains/forms';
import { getLocation } from '@/domains/organizations';
import { assetOptionLabel, listAssets } from '@/domains/maintenance';

export const metadata = { title: 'Form | Rec Reports' };

export default async function FormPage({ params }: { params: Promise<{ templateId: string }> }) {
  const templateId = guidParam((await params).templateId);
  const { orgId } = await requireAdminArea('canForms');
  const form = await getFormTemplate(orgId, templateId);
  if (!form.ok) return <ErrorMessage message={form.message} />;
  if (!form.data) notFound();
  const template = form.data;
  const [versions, canEdit, place] = await Promise.all([
    listFormVersions(orgId, templateId),
    hasPermission(orgId, template.location_id, 'forms', 'admin'),
    template.location_id ? getLocation(orgId, template.location_id) : Promise.resolve(null),
  ]);
  if (!versions.ok) return <ErrorMessage message={versions.message} />;
  // Only a checklist opens work orders. The asset picker lists the assets of the form's location
  // (a form for every location names no asset: no picker, and an old one is dropped on save).
  // Whoever may not see assets gets an empty list: a saved asset is kept.
  const workOrders = template.kind === 'checklist';
  let assets: AssetChoice[] | null = null;
  if (workOrders && template.location_id) {
    const list = await listAssets(orgId, template.location_id);
    assets = (list.ok ? list.data : [])
      .filter((a) => a.status !== 'retired')
      .map((a) => ({ id: a.id, label: assetOptionLabel(a) }));
  }
  const zone = place && place.ok && place.data ? place.data.timezone : 'UTC';
  const draft = versions.data.find((v) => v.status === 'draft') ?? null;
  const published = versions.data.filter((v) => v.status === 'published');
  const latest = published[0] ?? null;
  // The editor starts from the draft, or from the newest published version (saving then makes
  // a new draft: a published version never changes).
  const startFrom = draft && draft.fields.length > 0 ? draft : latest;
  const startFields = startFrom ? startFrom.fields : [];
  const archived = template.archived_at !== null;

  return (
    <main>
      <h1>
        {template.name}
        <ArchivedMark archivedAt={template.archived_at} />
      </h1>
      <p>
        <Link href="/app/admin/forms">All forms</Link>
      </p>
      <p>
        {formKindLabel(template.kind)}.{' '}
        {template.location_id
          ? place && place.ok && place.data
            ? place.data.name
            : 'One location'
          : 'All locations'}
        .
      </p>
      {!canEdit ? <ViewOnlyNote /> : null}

      <h2>Versions</h2>
      <ul>
        {draft ? (
          <li>
            Draft{draft.fields.length === 0 ? ' (empty)' : ` with ${draft.fields.length} fields`}.
            Not in use yet.
          </li>
        ) : null}
        {published.map((v, i) => (
          <li key={v.id}>
            Version {v.version}
            {i === 0 ? ' (in use)' : ''}, published{' '}
            {v.published_at ? formatInZone(v.published_at, zone) : ''}. {v.fields.length} fields.
          </li>
        ))}
      </ul>
      {versions.data.length === 0 ? <p>No versions yet. Add fields below and save.</p> : null}

      <h2>Fields</h2>
      {canEdit && !archived ? (
        <>
          <p>
            Saving makes a draft. People keep using the published version until you publish the
            draft. To remove a field, tick Remove and save.
          </p>
          <p>
            &quot;Make a task when this fails&quot; works once a workflow rule for &quot;A checklist
            item fails&quot; is switched on. The rule says which task, and its template says who
            gets it. Set one up under <Link href="/app/admin/workflow-rules">Workflow rules</Link>.
          </p>
          <FillForm
            key={JSON.stringify(startFields)}
            action={saveFormDraftAction}
            submitLabel="Save draft"
          >
            <input type="hidden" name="template_id" value={template.id} />
            <FormFieldEditor fields={startFields} workOrders={workOrders} assets={assets} />
          </FillForm>

          {draft && draft.fields.length > 0 ? (
            <>
              <h2>Publish</h2>
              <p>
                Publishing locks the draft as version {(latest?.version ?? 0) + 1}. A published
                version cannot be changed, but you can edit a new draft.
              </p>
              <ActionForm action={publishFormAction} submitLabel="Publish draft">
                <input type="hidden" name="template_id" value={template.id} />
                <p>
                  <label>
                    <input type="checkbox" name="confirm" value="yes" required /> Yes, publish the
                    saved draft
                  </label>
                </p>
              </ActionForm>
            </>
          ) : null}
        </>
      ) : (
        <ul>
          {startFields.map((f) => (
            <li key={f.key}>
              {f.label}. {fieldTypeLabel(f.type)}
              {f.required ? ', required' : ''}
              {f.type === 'pass_fail' && f.fail_creates_task ? ', makes a task when it fails' : ''}
              {f.type === 'pass_fail' && f.fail_creates_work_order
                ? ', opens a work order when it fails'
                : ''}
            </li>
          ))}
          {startFields.length === 0 ? <li>No fields yet.</li> : null}
        </ul>
      )}

      {canEdit ? (
        <>
          {template.location_id && !archived && latest ? (
            <>
              <h2>Other locations</h2>
              <p>
                <Link href={`/app/admin/forms/${template.id}/push`}>Push to other locations</Link>
              </p>
            </>
          ) : null}

          <h2>Name</h2>
          <ActionForm action={renameFormAction} submitLabel="Rename">
            <input type="hidden" name="template_id" value={template.id} />
            <p>
              <label>
                Name <input name="name" defaultValue={template.name} required maxLength={100} />
              </label>
            </p>
          </ActionForm>

          <h2>{archived ? 'Restore' : 'Archive'}</h2>
          {archived ? (
            <ActionForm action={archiveFormAction} submitLabel="Restore this form">
              <input type="hidden" name="template_id" value={template.id} />
              <input type="hidden" name="archived" value="no" />
            </ActionForm>
          ) : (
            <>
              <p>An archived form takes no new schedule entries. Past results stay.</p>
              <ConfirmAction
                action={archiveFormAction}
                label="Archive this form"
                question="Yes, archive this form"
                fields={{ template_id: template.id }}
              />
            </>
          )}
        </>
      ) : null}
    </main>
  );
}
