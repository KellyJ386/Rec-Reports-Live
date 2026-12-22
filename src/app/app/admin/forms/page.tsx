import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import { applyStartersAction, createFormAction } from '@/experiences/admin/actions/forms';
import { ArchivedMark, ErrorMessage, ViewOnlyNote } from '@/experiences/admin/ui';
import {
  FORM_KINDS,
  STARTER_KEYS,
  STARTER_LABELS,
  formKindLabel,
  listFormTemplates,
} from '@/domains/forms';
import { listAllLocations } from '@/domains/organizations';

export const metadata = { title: 'Forms | Rec Reports' };

/** " (already added at 2 locations)" when this starter exists somewhere. */
function addedAt(
  forms: { starter_key: string | null; location_id: string | null }[],
  key: string,
): string {
  const n = forms.filter((f) => f.starter_key === key).length;
  return n > 0 ? ` (already added at ${n} ${n === 1 ? 'location' : 'locations'})` : '';
}

export default async function FormsPage() {
  const { orgId } = await requireAdminArea('canForms');
  const [forms, locations, places] = await Promise.all([
    listFormTemplates(orgId, { includeArchived: true }),
    listAllLocations(orgId, { includeArchived: true }),
    getLocationsWithPermission(orgId, 'forms', 'admin'),
  ]);
  if (!forms.ok) return <ErrorMessage message={forms.message} />;
  const locationName = new Map(locations.ok ? locations.data.map((l) => [l.id, l.name]) : []);
  const canCreate = places.ok && (places.orgWide || places.data.length > 0);
  const orgWide = places.ok && places.orgWide;

  return (
    <main>
      <ModuleConsole name="checklists" />
      <p>
        A form is a list of questions. A checklist is a form that staff fill in on a schedule. Write
        it, publish it, then put it on the schedule under{' '}
        <Link href="/app/admin/checklists">Checklist schedule</Link>.
      </p>
      {forms.data.length === 0 ? <p>No forms yet.</p> : null}
      <ul>
        {forms.data.map((f) => (
          <li key={f.id}>
            <Link href={`/app/admin/forms/${f.id}`}>{f.name}</Link>
            <ArchivedMark archivedAt={f.archived_at} />. {formKindLabel(f.kind)}.{' '}
            {f.location_id ? (locationName.get(f.location_id) ?? 'One location') : 'All locations'}.
          </li>
        ))}
      </ul>

      <h2>Add a form</h2>
      {canCreate ? (
        <ActionForm action={createFormAction} submitLabel="Add form">
          <p>
            <label>
              Name <input name="name" required maxLength={100} />
            </label>
          </p>
          <p>
            <label>
              Kind{' '}
              <select name="kind" defaultValue="checklist">
                {FORM_KINDS.map((k) => (
                  <option key={k} value={k}>
                    {formKindLabel(k)}
                  </option>
                ))}
              </select>
            </label>
          </p>
          <p>
            <label>
              Where{' '}
              <select
                name="location_id"
                defaultValue={orgWide ? '' : places.ok ? places.data[0]?.id : ''}
              >
                {orgWide ? <option value="">All locations</option> : null}
                {places.ok
                  ? places.data.map((l) => (
                      <option key={l.id} value={l.id}>
                        {l.name}
                      </option>
                    ))
                  : null}
              </select>
            </label>
          </p>
        </ActionForm>
      ) : (
        <ViewOnlyNote />
      )}

      <h2>Starter checklists</h2>
      <p>
        Start from a ready-made checklist. They are added as drafts for one location. Open each one,
        change what you need, then publish it.
      </p>
      {places.ok && places.data.length > 0 ? (
        <ActionForm action={applyStartersAction} submitLabel="Add starter checklists">
          <p>
            <label>
              Location{' '}
              <select name="location_id" required defaultValue={places.data[0]?.id}>
                {places.data.map((l) => (
                  <option key={l.id} value={l.id}>
                    {l.name}
                  </option>
                ))}
              </select>
            </label>
          </p>
          <fieldset>
            <legend>Which ones</legend>
            {STARTER_KEYS.map((k) => (
              <p key={k}>
                <label>
                  <input type="checkbox" name="keys" value={k} /> {STARTER_LABELS[k]}
                  {addedAt(forms.data, k)}
                </label>
              </p>
            ))}
          </fieldset>
        </ActionForm>
      ) : (
        <ViewOnlyNote />
      )}
    </main>
  );
}
