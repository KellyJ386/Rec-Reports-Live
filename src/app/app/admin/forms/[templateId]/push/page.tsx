import Link from 'next/link';
import { notFound } from 'next/navigation';
import {
  getLocationsWithPermission,
  hasPermission,
  requireAdminArea,
} from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import { pushFormAction } from '@/experiences/admin/actions/push';
import { guidParam } from '@/experiences/admin/page-params';
import {
  ChooseLocations,
  chosenPlaces,
  expectText,
  pushedText,
} from '@/experiences/admin/push-form';
import { ErrorMessage } from '@/experiences/admin/ui';
import {
  formPushDoesSomething,
  formPushNotes,
  formPushText,
  getFormTemplate,
  listFormVersions,
  pushForm,
} from '@/domains/forms';
import { firstParam } from '@/lib/paging';

export const metadata = { title: 'Push to other locations | Rec Reports' };
export const dynamic = 'force-dynamic';

export default async function PushFormPage({
  params,
  searchParams,
}: {
  params: Promise<{ templateId: string }>;
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const templateId = guidParam((await params).templateId);
  const { orgId } = await requireAdminArea('canForms');
  const sp = await searchParams;
  const form = await getFormTemplate(orgId, templateId);
  if (!form.ok) return <ErrorMessage message={form.message} />;
  const template = form.data;
  if (!template || !template.location_id || template.archived_at) notFound();
  if (!(await hasPermission(orgId, template.location_id, 'forms', 'admin'))) notFound();

  const [all, versions] = await Promise.all([
    getLocationsWithPermission(orgId, 'forms', 'admin'),
    listFormVersions(orgId, templateId),
  ]);
  if (!all.ok) return <ErrorMessage message={all.message} />;
  if (!versions.ok) return <ErrorMessage message={versions.message} />;
  const places = all.data.filter((l) => l.id !== template.location_id);
  const latest = versions.data.find((v) => v.status === 'published') ?? null;
  const checklist = template.kind === 'checklist';
  const chosen = chosenPlaces(sp.to, places);
  const schedule = checklist && firstParam(sp.schedule) === 'yes';
  const publish = schedule || firstParam(sp.publish) === 'yes';
  const preview =
    latest && chosen.length > 0
      ? await pushForm({ template_id: templateId, location_ids: chosen, publish, schedule }, null)
      : null;

  const done = pushedText(firstParam(sp.pushed), firstParam(sp.left));

  return (
    <main>
      <h1>Push {template.name}</h1>
      <p>
        <Link href={`/app/admin/forms/${templateId}`}>Back to the form</Link>
      </p>
      {done ? <p role="status">{done}</p> : null}
      <p>
        This copies the version in use here to other locations you manage. A form there with the
        same name is changed; otherwise a new one is made. Each location owns its copy after that.
      </p>
      {!latest ? <p role="status">Publish the form here first.</p> : null}
      {latest && places.length === 0 ? <p>You manage forms at no other location.</p> : null}
      {latest && places.length > 0 ? (
        <ChooseLocations places={places} chosen={chosen}>
          <p>
            <label>
              <input type="checkbox" name="publish" value="yes" defaultChecked={publish} /> Publish
              it there too (otherwise it arrives as a draft)
            </label>
          </p>
          {checklist ? (
            <p>
              <label>
                <input type="checkbox" name="schedule" value="yes" defaultChecked={schedule} /> Copy
                its days and times too (this also publishes it)
              </label>
            </p>
          ) : null}
        </ChooseLocations>
      ) : null}

      {preview && !preview.ok ? <ErrorMessage message={preview.message} /> : null}
      {preview && preview.ok && latest ? (
        <>
          <h2>Preview</h2>
          <ul>
            {preview.data.map((row) => (
              <li key={row.location_id}>
                <strong>{row.location_name}:</strong> {formPushText(row, publish)}
                {formPushNotes(row).map((n) => (
                  <span key={n} className="block text-sm text-muted">
                    {n}
                  </span>
                ))}
              </li>
            ))}
          </ul>
          {formPushDoesSomething(preview.data) ? (
            <ActionForm action={pushFormAction} submitLabel="Push now">
              <input type="hidden" name="template_id" value={templateId} />
              <input type="hidden" name="expect" value={expectText(preview.data)} />
              {chosen.map((id) => (
                <input key={id} type="hidden" name="to" value={id} />
              ))}
              {publish ? <input type="hidden" name="publish" value="yes" /> : null}
              {schedule ? <input type="hidden" name="schedule" value="yes" /> : null}
            </ActionForm>
          ) : (
            <p role="status">Nothing to push. Every location you chose is up to date.</p>
          )}
        </>
      ) : null}
    </main>
  );
}
