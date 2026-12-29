// Plain shared pieces for the staff screens. Server components with no state, except the
// ActionForm they wrap (which only shows the result of a Server Action).
import Link from 'next/link';
import { ActionForm } from '@/experiences/admin/action-form';
import { formatInZone } from '@/lib/time';
import { Chip, type ChipTone } from '@/experiences/ui/chip';
import {
  describeAssignee,
  priorityLabel,
  statusLabel,
  type TaskActions,
  type TaskRow,
} from '@/domains/workflows';
import {
  commentTaskAction,
  completeTaskAction,
  reopenTaskAction,
  startTaskAction,
} from './actions/tasks';

/** Text with blank lines becomes paragraphs and single line breaks stay line breaks. */
export function Paragraphs({ text }: { text: string }) {
  return (
    <>
      {text
        .split(/\n{2,}/)
        .map((block) => block.trim())
        .filter((block) => block !== '')
        .map((block, i) => (
          <p key={i}>
            {block.split('\n').map((line, j) => (
              <span key={j}>
                {j > 0 ? <br /> : null}
                {line}
              </span>
            ))}
          </p>
        ))}
    </>
  );
}

export type TaskContext = {
  locationName: string;
  timezone: string;
  assigneeName: string | null;
  jobTitleName: string | null;
};

export function dueText(task: Pick<TaskRow, 'due_at'>, timezone: string): string {
  return task.due_at ? formatInZone(task.due_at, timezone) : 'No due date';
}

const STATUS_TONE: Record<string, ChipTone> = {
  open: 'neutral',
  in_progress: 'brand',
  done: 'ok',
  cancelled: 'neutral',
};
const PRIORITY_TONE: Record<string, ChipTone> = { high: 'warn', urgent: 'danger' };

/** One task in a list: what it is, where, when it is due, and the buttons this person may use. */
export function TaskItem({
  task,
  context,
  actions,
}: {
  task: TaskRow;
  context: TaskContext;
  actions: TaskActions;
}) {
  const priorityTone = PRIORITY_TONE[task.priority];
  return (
    <li>
      <p className="font-bold">
        <Link href={`/app/tasks/${task.id}`} className="text-ink no-underline hover:underline">
          {task.title}
        </Link>
      </p>
      <p className="mt-1.5 flex flex-wrap items-center gap-1.5 text-sm">
        <Chip tone={STATUS_TONE[task.status] ?? 'neutral'}>{statusLabel(task.status)}</Chip>
        {priorityTone ? <Chip tone={priorityTone}>{priorityLabel(task.priority)}</Chip> : null}
        <span className="text-muted">Due {dueText(task, context.timezone)}</span>
      </p>
      <p className="mt-1 text-sm text-muted">
        {context.locationName} · For{' '}
        {describeAssignee(
          context.assigneeName,
          context.jobTitleName,
          task.status,
          task.on_shift_state === 'waiting',
        )}
        {priorityTone ? null : ` · ${priorityLabel(task.priority)} priority`}
      </p>
      <TaskButtons taskId={task.id} actions={actions} withComment={false} />
      <p className="mt-1 text-sm">
        <Link href={`/app/tasks/${task.id}`}>Details and comments</Link>
      </p>
    </li>
  );
}

/** The forms for the actions a person may take. Each one asks the database, which has the final say. */
export function TaskButtons({
  taskId,
  actions,
  withComment,
}: {
  taskId: string;
  actions: TaskActions;
  withComment: boolean;
}) {
  return (
    <>
      {actions.start ? (
        <ActionForm action={startTaskAction} submitLabel="Start">
          <input type="hidden" name="task_id" value={taskId} />
        </ActionForm>
      ) : null}
      {actions.complete ? (
        <ActionForm action={completeTaskAction} submitLabel="Done">
          <input type="hidden" name="task_id" value={taskId} />
          <p>
            <label>
              Note (optional) <input name="note" maxLength={2000} />
            </label>
          </p>
        </ActionForm>
      ) : null}
      {actions.reopen ? (
        <ActionForm action={reopenTaskAction} submitLabel="Reopen">
          <input type="hidden" name="task_id" value={taskId} />
          <p>
            <label>
              Why (optional) <input name="reason" maxLength={2000} />
            </label>
          </p>
        </ActionForm>
      ) : null}
      {withComment && actions.comment ? (
        <ActionForm action={commentTaskAction} submitLabel="Add comment">
          <input type="hidden" name="task_id" value={taskId} />
          <p>
            <label>
              Comment <textarea name="body" required maxLength={2000} rows={3} />
            </label>
          </p>
        </ActionForm>
      ) : null}
    </>
  );
}
