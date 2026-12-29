import { ActionForm } from '@/experiences/admin/action-form';
import { requireAdminArea } from '@/experiences/admin/access';
import { saveReminderAction, setReminderStatusAction } from '@/experiences/admin/actions/reminders';
import { ConfirmAction } from '@/experiences/admin/confirm-action';
import { ModuleConsole } from '@/experiences/admin/module-console';
import { ErrorMessage } from '@/experiences/admin/ui';
import { LocationLinks } from '@/experiences/facility/ui';
import { choosePlace } from '@/experiences/maintenance/places';
import { Chip } from '@/experiences/ui/chip';
import { listJobTitles } from '@/domains/identity';
import {
  AUDIENCES,
  AUDIENCE_LABELS,
  MAX_BODY,
  MAX_TITLE,
  SCREENS,
  SCREEN_LABELS,
  listReminders,
  repeatText,
  type Audience,
  type ReminderRow,
} from '@/domains/reminders';
import { firstParam } from '@/lib/paging';
import { ISO_WEEKDAYS, formatInZone, toTimeInput } from '@/lib/time';

export const metadata = { title: 'Reminders | Rec Reports' };
export const dynamic = 'force-dynamic';

const PATH = '/app/admin/reminders';
type Title = { id: string; name: string };

export default async function AdminRemindersPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const { orgId } = await requireAdminArea('canNotices');
  const sp = await searchParams;
  const choice = await choosePlace(orgId, 'communications', 'admin', firstParam(sp.location));
  if (!choice.ok) return <ErrorMessage message={choice.message} />;
  if (choice.none) return <p>You do not manage reminders at any location.</p>;
  const { location, places } = choice;
  const [reminders, titles] = await Promise.all([
    listReminders(orgId, location.id),
    listJobTitles(orgId),
  ]);
  const jobTitles: Title[] = titles.ok ? titles.data : [];
  const titleName = new Map(jobTitles.map((t) => [t.id, t.name]));

  return (
    <main>
      <ModuleConsole name="notices" />
      <h2>Reminders</h2>
      <p>
        A reminder repeats by itself and shows up in people&apos;s notifications. It can arrive up
        to 20 minutes after the time you set. If the app itself was down for more than two hours, a
        reminder due in that time is skipped. Times are in the time zone of the location (
        {location.timezone}).
      </p>
      <LocationLinks places={places} currentId={location.id} path={PATH} />
      {!reminders.ok ? <ErrorMessage message={reminders.message} /> : null}
      {reminders.ok && reminders.data.length === 0 ? <p>There are no reminders here yet.</p> : null}
      <ul className="grid gap-3">
        {(reminders.ok ? reminders.data : []).map((r) => {
          const last = r.reminder_runs[0]?.due_at;
          return (
            <li key={r.id} className="card p-4">
              <p>
                <strong>{r.title}</strong>{' '}
                {r.status === 'paused' ? <Chip tone="warn">Paused</Chip> : null}
              </p>
              <p className="text-sm text-muted">
                {repeatText(r)}.{' '}
                {r.audience === 'job_title'
                  ? `For: ${titleName.get(r.job_title_id ?? '') ?? 'a job title that is no longer used'}`
                  : AUDIENCE_LABELS[r.audience as Audience]}
                .{last ? ` Last sent ${formatInZone(last, location.timezone)}.` : ' Not sent yet.'}
              </p>
              <details>
                <summary>Change</summary>
                <ActionForm action={saveReminderAction} submitLabel="Save">
                  <input type="hidden" name="location_id" value={location.id} />
                  <input type="hidden" name="reminder_id" value={r.id} />
                  <ReminderFields titles={jobTitles} reminder={r} />
                </ActionForm>
              </details>
              <StatusButton
                id={r.id}
                status={r.status === 'paused' ? 'active' : 'paused'}
                label={r.status === 'paused' ? 'Turn on' : 'Pause'}
              />
              <ConfirmAction
                action={setReminderStatusAction}
                label="Delete"
                question="Yes, delete this reminder"
                fields={{ reminder_id: r.id, status: 'archived' }}
              />
            </li>
          );
        })}
      </ul>

      <section className="card my-4 p-4">
        <h2 className="text-lg font-bold">Add a reminder</h2>
        <ActionForm action={saveReminderAction} submitLabel="Add reminder">
          <input type="hidden" name="location_id" value={location.id} />
          <ReminderFields titles={jobTitles} />
        </ActionForm>
      </section>
    </main>
  );
}

function StatusButton({ id, status, label }: { id: string; status: string; label: string }) {
  return (
    <ActionForm action={setReminderStatusAction} submitLabel={label}>
      <input type="hidden" name="reminder_id" value={id} />
      <input type="hidden" name="status" value={status} />
    </ActionForm>
  );
}

function ReminderFields({
  titles,
  reminder,
}: {
  titles: readonly Title[];
  reminder?: ReminderRow;
}) {
  const days = new Set(reminder?.days_of_week ?? []);
  return (
    <>
      <p>
        <label>
          Remind people to{' '}
          <input name="title" required maxLength={MAX_TITLE} defaultValue={reminder?.title ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Details (optional)
          <br />
          <textarea name="body" rows={2} maxLength={MAX_BODY} defaultValue={reminder?.body ?? ''} />
        </label>
      </p>
      <p>
        <label>
          Who gets it{' '}
          <select name="audience" defaultValue={reminder?.audience ?? 'on_shift'}>
            {AUDIENCES.map((a) => (
              <option key={a} value={a}>
                {AUDIENCE_LABELS[a]}
              </option>
            ))}
          </select>
        </label>
      </p>
      <p>
        <label>
          Job title (only for one job title){' '}
          <select name="job_title_id" defaultValue={reminder?.job_title_id ?? ''}>
            <option value="">None</option>
            {titles.map((t) => (
              <option key={t.id} value={t.id}>
                {t.name}
              </option>
            ))}
          </select>
        </label>
      </p>
      <p>
        <label>
          Repeats{' '}
          <select name="repeats" defaultValue={reminder?.repeats ?? 'weekly'}>
            <option value="weekly">On days of the week</option>
            <option value="monthly">On a day of the month</option>
          </select>
        </label>
      </p>
      <fieldset>
        <legend>Days of the week</legend>
        {ISO_WEEKDAYS.map((d) => (
          <label key={d.value}>
            <input
              type="checkbox"
              name="days_of_week"
              value={d.value}
              defaultChecked={days.has(d.value)}
            />{' '}
            {d.label}{' '}
          </label>
        ))}
      </fieldset>
      <p>
        <label>
          Day of the month (31 means the last day){' '}
          <input
            name="day_of_month"
            type="number"
            min={1}
            max={31}
            defaultValue={reminder?.day_of_month ?? ''}
          />
        </label>
      </p>
      <p>
        <label>
          At{' '}
          <input
            name="at_time"
            type="time"
            required
            defaultValue={reminder ? toTimeInput(reminder.at_time) : '09:00'}
          />
        </label>
      </p>
      <p>
        <label>
          Open this screen{' '}
          <select name="screen" defaultValue={reminder?.screen ?? ''}>
            <option value="">Home</option>
            {SCREENS.map((s) => (
              <option key={s} value={s}>
                {SCREEN_LABELS[s]}
              </option>
            ))}
          </select>
        </label>
      </p>
    </>
  );
}
