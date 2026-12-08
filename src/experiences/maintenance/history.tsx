// The history of a work order and the form that adds to it. Server components with no state
// (the form is the ActionForm wrapper). Times are shown in the time zone of the location.
import { ActionForm } from '@/experiences/admin/action-form';
import { addWorkOrderUpdateAction } from '@/experiences/employee/actions/maintenance';
import { StatusSelect } from './ui';
import { describeUpdate, type WorkOrderUpdateRow } from '@/domains/maintenance';
import { formatInZone } from '@/lib/time';

/** Who wrote a line: you, a name the screen could look up, "The system" or "A team member". */
export function authorText(
  authorId: string | null,
  me: string | null,
  names: ReadonlyMap<string, string>,
): string {
  if (authorId === null) return 'The system';
  if (authorId === me) return 'You';
  return names.get(authorId) ?? 'A team member';
}

export function WorkOrderHistory({
  updates,
  timezone,
  me,
  names,
}: {
  updates: readonly WorkOrderUpdateRow[];
  timezone: string;
  me: string | null;
  names: ReadonlyMap<string, string>;
}) {
  if (updates.length === 0) return <p>Nothing yet.</p>;
  return (
    <ol>
      {updates.map((u) => (
        <li key={u.id}>
          <strong>{describeUpdate(u)}</strong>.{' '}
          {u.kind === 'assigned' && u.assigned_person_id
            ? `${names.get(u.assigned_person_id) ?? 'A team member'} is the owner. `
            : ''}
          {authorText(u.author_person_id, me, names)}, {formatInZone(u.created_at, timezone)}.
          {u.note ? (
            <>
              <br />
              {u.note}
            </>
          ) : null}
          {u.parts_used ? (
            <>
              <br />
              Parts used: {u.parts_used}
            </>
          ) : null}
        </li>
      ))}
    </ol>
  );
}

/** Add a note, change the status and / or list the parts used. */
export function WorkOrderNoteForm({
  workOrderId,
  status,
}: {
  workOrderId: string;
  status: string;
}) {
  return (
    <ActionForm action={addWorkOrderUpdateAction} submitLabel="Save">
      <input type="hidden" name="work_order_id" value={workOrderId} />
      <p>
        <label>
          Status <StatusSelect value={status} />
        </label>
      </p>
      <p>
        <label>
          Note
          <br />
          <textarea name="note" rows={3} maxLength={2000} />
        </label>
      </p>
      <p>
        <label>
          Parts used <input name="parts_used" maxLength={500} size={40} />
        </label>
      </p>
    </ActionForm>
  );
}
