'use client';

// The fill-in form for a checklist run or an incident report, with offline support (slice 5d), and
// since Phase 14 for a daily log entry or handoff (never a correction), a headcount and a
// maintenance problem report, a reading (never a correction) and a found item.
// Online it calls the same Server Action as FillForm. Offline (or when the send fails for lack
// of a network) it keeps the form on this phone in the IndexedDB queue under its submission id,
// and the queue is sent later through /api/offline-sync, which replays it with that same id.
//
// Incident reports can also be kept as a draft ("Save draft on this phone"): the draft never
// leaves the phone until the person presses Send. A draft is resumed with ?draft=<id>.
//
// Never used for accidents: they keep nothing on the phone (src/lib/accident-offline-guard.test.ts).
import {
  Fragment,
  useActionState,
  useEffect,
  useRef,
  useState,
  useSyncExternalStore,
  useTransition,
} from 'react';
import type { AdminFormState } from '@/experiences/admin/actions/helpers';
import { RestoredPartiesContext } from '@/experiences/incidents/restore-context';
import { fillForm } from '@/lib/offline/fill-form-dom';
import {
  QUEUE_LABELS,
  draftLabel,
  entriesFrom,
  entryValue,
  partyNumbers,
  type Entry,
  type QueueKind,
} from '@/lib/offline/queue-logic';
import {
  addToQueue,
  deleteDraft,
  getDraft,
  keepRun,
  listQueue,
  offlineStorageAvailable,
  queueGateFor,
  saveDraft,
} from '@/lib/offline/store';
import { PHONE_FULL, SIGN_IN_AGAIN, type QueueGate } from '@/lib/offline/owners';
import { readingProblem, type ReadingRange } from '@/lib/offline/reading-check';
import { requestBackgroundSync, syncNow } from '@/lib/offline/sync';

type Action = (previous: AdminFormState, formData: FormData) => Promise<AdminFormState>;

type Props = {
  action: Action;
  submitLabel: string;
  /** The signed-in account (auth user id): everything kept is tagged with it. */
  owner: string;
  orgId: string;
  kind: QueueKind;
  /** For a checklist run: the run, its name and its form fields (kept for 7 days). */
  run?: { id: string; name: string; fields: unknown[] };
  /** For an incident report: its location. Turns on "Save draft on this phone". */
  draftLocationId?: string;
  /**
   * After a form is kept on the phone, empty it and give it a new submission id, so the next one
   * typed into it is a new item instead of replacing the kept one (log entries, headcounts and
   * problem reports: several in a row is the usual case).
   */
  freshAfterQueue?: boolean;
  /**
   * For a reading: the safe range of each reading type, so an out-of-range value with nothing
   * under "What was done" is caught now and not when it is sent.
   */
  readingRanges?: Record<string, ReadingRange>;
  /** For a reading: the location's time zone, to check a typed time. */
  readingTimeZone?: string;
  children?: React.ReactNode;
};

const QUEUED: Record<QueueKind, string> = {
  checklist: "Saved on this phone. It will send when you're back online.",
  incident: "Saved on this phone. The report will send when you're back online.",
  log_entry: "Saved on this phone. It goes in the log when you're back online.",
  headcount: "Saved on this phone. The count will send when you're back online.",
  problem_report: "Saved on this phone. The report will send when you're back online.",
  reading:
    "Saved on this phone. It will send when you're back online, if that is within 4 hours of the reading. Note it on paper too.",
  lost_item: "Saved on this phone. The item will be logged when you're back online.",
};

/** The words that name a queued item on this phone. Never typed text for the Phase 14 kinds. */
function labelFor(
  kind: QueueKind,
  runName: string | undefined,
  answers: Entry[],
  ranges: Record<string, ReadingRange> = {},
): string {
  if (kind === 'checklist') return runName ?? 'Checklist';
  if (kind === 'incident') return draftLabel(answers);
  const reading = kind === 'reading' ? ranges[entryValue(answers, 'reading_type_id')]?.name : '';
  return reading ? `${QUEUE_LABELS[kind]}, ${reading}` : QUEUE_LABELS[kind];
}
const NOT_KEPT = 'This phone could not keep it. Try again when you are back online.';

/** Why the phone will not keep a form now (src/lib/offline/owners.ts queueGate). */
function gateMessage(gate: QueueGate): string | null {
  return gate === 'ok' ? null : gate === 'full' ? PHONE_FULL : SIGN_IN_AGAIN;
}

/** Next.js redirect and not-found signals carry a digest; they must reach the router. */
function isFrameworkSignal(error: unknown): error is { digest: string } {
  return (
    typeof error === 'object' &&
    error !== null &&
    typeof (error as { digest?: unknown }).digest === 'string'
  );
}

function isRedirect(error: { digest: string }): boolean {
  return error.digest.startsWith('NEXT_REDIRECT');
}

const noSubscribe = () => () => {};

function newId(): string {
  return crypto.randomUUID();
}

export function OfflineFillForm({
  action,
  submitLabel,
  owner,
  orgId,
  kind,
  run,
  draftLocationId,
  freshAfterQueue = false,
  readingRanges,
  readingTimeZone = 'UTC',
  children,
}: Props) {
  // Without JavaScript the form still posts to the Server Action (progressive enhancement).
  const [noScriptState, noScriptAction] = useActionState<AdminFormState, FormData>(action, {});
  const [state, setState] = useState<AdminFormState>({});
  const [pending, startTransition] = useTransition();
  const [waiting, setWaiting] = useState(false);
  const [restore, setRestore] = useState<{ key: number; entries: Entry[]; parties: number[] }>({
    key: 0,
    entries: [],
    parties: [],
  });
  const draftId = useRef<string | null>(null);
  const formRef = useRef<HTMLFormElement>(null);
  // False on the server and during hydration, so the first render matches the HTML.
  const storage = useSyncExternalStore(noSubscribe, offlineStorageAvailable, () => false);

  // Keep the run's form for this person, and say so if this run is already waiting to send.
  useEffect(() => {
    if (!storage || !run) return;
    void queueGateFor(owner)
      .then((gate) =>
        gate === 'ok'
          ? keepRun({
              key: `${owner}:${run.id}`,
              owner,
              orgId,
              runId: run.id,
              templateName: run.name,
              fields: run.fields,
              savedAt: Date.now(),
            })
          : undefined,
      )
      .catch(() => null);
    void listQueue(owner)
      .then((items) => setWaiting(items.some((i) => i.runId === run.id && i.status === 'waiting')))
      .catch(() => null);
  }, [storage, owner, orgId, run]);

  // Resume a draft named in the address (?draft=<id>).
  useEffect(() => {
    if (!storage || !draftLocationId) return;
    const id = new URLSearchParams(window.location.search).get('draft');
    if (!id) return;
    void getDraft(owner, id)
      .then((draft) => {
        if (!draft || draft.locationId !== draftLocationId || draft.orgId !== orgId) return;
        draftId.current = draft.id;
        setRestore((r) => ({
          key: r.key + 1,
          entries: draft.answers,
          parties: partyNumbers(draft.answers),
        }));
        setState({ ok: true, message: 'Draft opened. Press Send when you are ready.' });
      })
      .catch(() => null);
  }, [storage, owner, orgId, draftLocationId]);

  // After the remount below, put the draft's values back into the fresh inputs.
  useEffect(() => {
    if (restore.key > 0 && formRef.current) fillForm(formRef.current, restore.entries);
  }, [restore]);

  async function queue(data: FormData, pressedAt: number): Promise<AdminFormState> {
    if (!storage) return { ok: false, message: NOT_KEPT };
    // The page may be a copy the worker kept for someone else's eyes: keep the form only for the
    // phone's current owner, verified online in the last 12 hours.
    const refusal = gateMessage(await queueGateFor(owner).catch((): QueueGate => 'sign_in'));
    if (refusal) return { ok: false, message: refusal };
    if (kind === 'reading') {
      const value = (name: string) => {
        const v = data.get(name);
        return typeof v === 'string' ? v : '';
      };
      const problem = readingProblem(value, readingRanges ?? {}, {
        nowMs: pressedAt,
        timeZone: readingTimeZone,
      });
      if (problem) return { ok: false, message: problem };
    }
    const typed = data.get('client_submission_id');
    const csid = typeof typed === 'string' && typed ? typed : newId();
    const answers = entriesFrom(data.entries());
    try {
      await addToQueue({
        clientSubmissionId: csid,
        owner,
        orgId,
        kind,
        runId: run?.id ?? null,
        label: labelFor(kind, run?.name, answers, readingRanges),
        answers,
        savedAt: pressedAt,
        status: 'waiting',
        message: null,
      });
      if (draftId.current) {
        await deleteDraft(draftId.current);
        draftId.current = null;
      }
    } catch {
      return { ok: false, message: NOT_KEPT };
    }
    // A fresh form is a new one: only a form that stays as typed is "waiting".
    if (!freshAfterQueue) setWaiting(true);
    if (freshAfterQueue && formRef.current) {
      formRef.current.reset();
      const id = formRef.current.elements.namedItem('client_submission_id');
      if (id instanceof HTMLInputElement) id.value = newId();
    }
    void requestBackgroundSync();
    return { ok: true, message: QUEUED[kind] };
  }

  async function send(data: FormData): Promise<AdminFormState> {
    // A send can take a minute to fail: the form was filled in now, not then.
    const pressedAt = Date.now();
    if (!navigator.onLine) return queue(data, pressedAt);
    try {
      const result = await action({}, data);
      return result;
    } catch (error) {
      if (isFrameworkSignal(error)) {
        // Sent: the action redirects to the saved run or report. Drop the draft first.
        if (isRedirect(error) && draftId.current && storage)
          await deleteDraft(draftId.current).catch(() => null);
        throw error;
      }
      // No network after all (a fetch failure): keep it on the phone instead.
      if (!navigator.onLine || error instanceof TypeError) return queue(data, pressedAt);
      throw error;
    }
  }

  async function keepDraft() {
    const form = formRef.current;
    if (!form || !draftLocationId || !storage) return;
    const answers = entriesFrom(new FormData(form).entries());
    const id = draftId.current ?? newId();
    const refusal = gateMessage(await queueGateFor(owner).catch((): QueueGate => 'sign_in'));
    if (refusal) {
      setState({ ok: false, message: refusal });
      return;
    }
    try {
      await saveDraft({
        id,
        owner,
        orgId,
        locationId: draftLocationId,
        label: draftLabel(answers),
        answers,
        savedAt: Date.now(),
      });
      draftId.current = id;
      setState({ ok: true, message: 'Draft saved on this phone. It is not sent yet.' });
    } catch {
      setState({ ok: false, message: 'This phone could not keep the draft.' });
    }
  }

  const shown = state.message ? state : noScriptState;

  return (
    <form
      ref={formRef}
      action={noScriptAction}
      onSubmit={(event) => {
        event.preventDefault();
        const data = new FormData(event.currentTarget);
        startTransition(async () => {
          const next = await send(data);
          startTransition(() => setState(next));
          if (next.ok && navigator.onLine) void syncNow(owner).catch(() => null);
        });
      }}
    >
      {waiting ? <p role="status">This is waiting on this phone to send.</p> : null}
      <RestoredPartiesContext.Provider value={restore.key > 0 ? restore.parties : null}>
        <Fragment key={restore.key}>{children}</Fragment>
      </RestoredPartiesContext.Provider>
      {shown.message ? <p role={shown.ok ? 'status' : 'alert'}>{shown.message}</p> : null}
      <button type="submit" disabled={pending}>
        {pending ? 'Saving...' : submitLabel}
      </button>
      {draftLocationId && storage ? (
        <>
          {' '}
          <button type="button" onClick={() => void keepDraft()} disabled={pending}>
            Save draft on this phone
          </button>
        </>
      ) : null}
    </form>
  );
}
