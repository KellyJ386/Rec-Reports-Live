import { ModuleConsole } from '@/experiences/admin/module-console';
import { requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import {
  archiveLookupAction,
  moveLookupAction,
  saveLookupAction,
} from '@/experiences/admin/actions/incidents';
import { ArchivedMark, ErrorMessage } from '@/experiences/admin/ui';
import { LOOKUP_KINDS, listLookups, type LookupKind } from '@/domains/incidents';

export const metadata = { title: 'Report choices | Rec Reports' };

const TITLES: Record<LookupKind, { title: string; help: string }> = {
  incident_type: { title: 'Incident types', help: 'What kind of incident it was.' },
  severity: { title: 'How serious', help: 'From small to serious.' },
  activity: { title: 'Activities', help: 'What was going on.' },
};

export default async function IncidentChoicesPage() {
  const { orgId } = await requireAdminArea('canIncidentChoices');
  const lookups = await listLookups(orgId, true);
  if (!lookups.ok) return <ErrorMessage message={lookups.message} />;
  return (
    <main>
      <ModuleConsole name="incidents" />
      <p>
        The lists staff pick from on incident and accident reports. Old reports keep their choice.
      </p>
      {LOOKUP_KINDS.map((kind) => {
        const rows = lookups.data.filter((l) => l.kind === kind);
        return (
          <section key={kind}>
            <h2>{TITLES[kind].title}</h2>
            <p>{TITLES[kind].help}</p>
            <ul>
              {rows.map((l) => (
                <li key={l.id}>
                  <p>
                    {l.label}
                    <ArchivedMark archivedAt={l.archived_at} />
                  </p>
                  {l.archived_at ? null : (
                    <>
                      <ActionForm action={saveLookupAction} submitLabel="Rename">
                        <input type="hidden" name="kind" value={kind} />
                        <input type="hidden" name="lookup_id" value={l.id} />
                        <p>
                          <label>
                            New name{' '}
                            <input name="label" required maxLength={100} defaultValue={l.label} />
                          </label>
                        </p>
                      </ActionForm>
                      <ActionForm action={moveLookupAction} submitLabel="Move up">
                        <input type="hidden" name="lookup_id" value={l.id} />
                        <input type="hidden" name="direction" value="up" />
                      </ActionForm>
                      <ActionForm action={moveLookupAction} submitLabel="Move down">
                        <input type="hidden" name="lookup_id" value={l.id} />
                        <input type="hidden" name="direction" value="down" />
                      </ActionForm>
                    </>
                  )}
                  <ActionForm
                    action={archiveLookupAction}
                    submitLabel={l.archived_at ? 'Restore' : 'Archive'}
                  >
                    <input type="hidden" name="lookup_id" value={l.id} />
                    <input type="hidden" name="archived" value={l.archived_at ? 'no' : 'yes'} />
                  </ActionForm>
                </li>
              ))}
            </ul>
            <h3>Add one</h3>
            <ActionForm action={saveLookupAction} submitLabel="Add">
              <input type="hidden" name="kind" value={kind} />
              <p>
                <label>
                  Name <input name="label" required maxLength={100} />
                </label>
              </p>
            </ActionForm>
          </section>
        );
      })}
    </main>
  );
}
