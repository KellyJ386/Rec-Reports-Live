import { ModuleConsole } from '@/experiences/admin/module-console';
import Link from 'next/link';
import { getLocationsWithPermission, requireAdminArea } from '@/experiences/admin/access';
import { ActionForm } from '@/experiences/admin/action-form';
import {
  archiveAssignmentAction,
  saveAssignmentAction,
} from '@/experiences/admin/actions/checklists';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { ArchivedMark, ErrorMessage } from '@/experiences/admin/ui';
import { formatClock, ISO_WEEKDAYS, toTimeInput, weekdayLabel } from '@/lib/time';
import { buildHref, firstParam } from '@/lib/paging';
import { listAssignments, type AssignmentRow } from '@/domains/checklists';
import { getLatestPublishedVersions, listFormTemplates } from '@/domains/forms';
import { listJobTitles } from '@/domains/identity';
import { listSpaces } from '@/domains/resources';

export const metadata = { title: 'Checklist schedule | Rec Reports' };

const PATH = '/app/admin/checklists';

type Option = { id: string; name: string };

function AssignmentFields({
  forms,
  spaces,
  titles,
  current,
}: {
  forms: Option[];
  spaces: Option[];
  titles: Option[];
  current?: AssignmentRow;
}) {
  return (
    <>
      <p>
        <label>
          Checklist{' '}
          <select name="template_id" defaultValue={current?.template_id ?? forms[0]?.id} required>
            {forms.map((f) => (
              <option key={f.id} value={f.id}>
                {f.name}
              </option>
            ))}
          </select>
        </label>
      </p>
      <p>
        <label>
          Space (optional){' '}
          <select name="space_id" defaultValue={current?.space_id ?? ''}>
            <option value="">Not a particular space</option>
            {spaces.map((s) => (
              <option key={s.id} value={s.id}>
                {s.name}
              </option>
            ))}
          </select>
        </label>
      </p>
      <fieldset>
        <legend>Days</legend>
        {ISO_WEEKDAYS.map((d) => (
          <label key={d.value}>
            <input
              type="checkbox"
              name="days"
              value={d.value}
              defaultChecked={current ? current.days_of_week.includes(d.value) : false}
            />{' '}
            {d.label}{' '}
          </label>
        ))}
      </fieldset>
      <p>
        <label>
          Due at{' '}
          <input
            type="time"
            name="due_time"
            required
            defaultValue={current ? toTimeInput(current.due_time) : '09:00'}
          />
        </label>
      </p>
      <p>
        <label>
          Opens this many minutes before it is due (15 to 1440){' '}
          <input
            name="window_minutes"
            type="number"
            min={15}
            max={1440}
            required
            defaultValue={current?.window_minutes ?? 60}
          />
        </label>
      </p>
      <p>
        <label>
          Job title (optional){' '}
          <select name="job_title_id" defaultValue={current?.job_title_id ?? ''}>
            <option value="">Anyone</option>
            {titles.map((t) => (
              <option key={t.id} value={t.id}>
                {t.name}
              </option>
            ))}
          </select>
        </label>
      </p>
    </>
  );
}

export default async function ChecklistSchedulePage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canChecklists');
  const places = await getLocationsWithPermission(orgId, 'checklists', 'admin');
  if (!places.ok) return <ErrorMessage message={places.message} />;
  const wanted = firstParam((await searchParams).location);
  const location = places.data.find((l) => l.id === wanted) ?? places.data[0];
  if (!location) {
    return (
      <main>
        <ModuleConsole name="checklists" />
        <p>You cannot manage checklists at any location.</p>
      </main>
    );
  }

  const [assignments, forms, spaces, titles] = await Promise.all([
    listAssignments(orgId, location.id, true),
    listFormTemplates(orgId, { kind: 'checklist', locationId: location.id, includeArchived: true }),
    listSpaces(orgId, location.id),
    listJobTitles(orgId),
  ]);
  if (!assignments.ok) return <ErrorMessage message={assignments.message} />;
  if (!forms.ok) return <ErrorMessage message={forms.message} />;
  const latest = await getLatestPublishedVersions(
    orgId,
    forms.data.map((f) => f.id),
  );
  const published = latest.ok ? latest.data : new Map();
  const formName = new Map(forms.data.map((f) => [f.id, f.name]));
  const usable = forms.data
    .filter((f) => !f.archived_at && published.has(f.id))
    .map((f) => ({ id: f.id, name: f.name }));
  const spaceOptions = spaces.ok
    ? spaces.data.filter((s) => !s.archived_at).map((s) => ({ id: s.id, name: s.name }))
    : [];
  const spaceName = new Map(spaces.ok ? spaces.data.map((s) => [s.id, s.name]) : []);
  const titleOptions = titles.ok
    ? titles.data.filter((t) => !t.archived_at).map((t) => ({ id: t.id, name: t.name }))
    : [];
  const titleName = new Map(titles.ok ? titles.data.map((t) => [t.id, t.name]) : []);

  return (
    <main>
      <ModuleConsole name="checklists" />
      <p>
        Each line makes a checklist for staff on the days you pick. Write the checklist first under{' '}
        <Link href="/app/admin/forms">Forms</Link>. Times are in the time zone of the location:{' '}
        {location.timezone}.
      </p>
      {places.data.length > 1 ? (
        <nav aria-label="Locations">
          <ul>
            {places.data.map((l) => (
              <li key={l.id}>
                {l.id === location.id ? (
                  <strong>{l.name}</strong>
                ) : (
                  <Link href={buildHref(PATH, { location: l.id })}>{l.name}</Link>
                )}
              </li>
            ))}
          </ul>
        </nav>
      ) : (
        <p>{location.name}</p>
      )}

      {assignments.data.length === 0 ? <p>Nothing is scheduled here yet.</p> : null}
      <ul>
        {assignments.data.map((a) => (
          <li key={a.id}>
            <p>
              {formName.get(a.template_id) ?? 'A checklist'}
              <ArchivedMark archivedAt={a.archived_at} />.{' '}
              {a.days_of_week.map((d) => weekdayLabel(d).slice(0, 3)).join(', ')} at{' '}
              {formatClock(a.due_time)}, opens {a.window_minutes} minutes before.{' '}
              {a.space_id ? `${spaceName.get(a.space_id) ?? 'A space'}. ` : ''}
              {a.job_title_id ? `${titleName.get(a.job_title_id) ?? 'A job title'}.` : ''}
            </p>
            {a.archived_at ? (
              <ActionForm action={archiveAssignmentAction} submitLabel="Restore">
                <input type="hidden" name="assignment_id" value={a.id} />
                <input type="hidden" name="location_id" value={location.id} />
                <input type="hidden" name="archived" value="no" />
              </ActionForm>
            ) : (
              <>
                <details>
                  <summary>Edit</summary>
                  <ActionForm action={saveAssignmentAction} submitLabel="Save">
                    <input type="hidden" name="assignment_id" value={a.id} />
                    <input type="hidden" name="location_id" value={location.id} />
                    <AssignmentFields
                      forms={
                        usable.some((f) => f.id === a.template_id)
                          ? usable
                          : [
                              {
                                id: a.template_id,
                                name: formName.get(a.template_id) ?? 'This checklist',
                              },
                              ...usable,
                            ]
                      }
                      spaces={spaceOptions}
                      titles={titleOptions}
                      current={a}
                    />
                  </ActionForm>
                </details>
                <ConfirmAction
                  action={archiveAssignmentAction}
                  label="Archive"
                  question="Yes, stop making this checklist"
                  fields={{ assignment_id: a.id, location_id: location.id }}
                />
              </>
            )}
          </li>
        ))}
      </ul>

      <h2>Add to the schedule</h2>
      {usable.length === 0 ? (
        <p>
          There is no published checklist for this location yet. Publish one under{' '}
          <Link href="/app/admin/forms">Forms</Link>.
        </p>
      ) : (
        <ActionForm action={saveAssignmentAction} submitLabel="Add">
          <input type="hidden" name="location_id" value={location.id} />
          <AssignmentFields forms={usable} spaces={spaceOptions} titles={titleOptions} />
        </ActionForm>
      )}
    </main>
  );
}
