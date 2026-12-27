// Pure rules for what this phone keeps while offline (slice 5d). No browser APIs here, so vitest
// can test them; src/lib/offline/store.ts does the IndexedDB work and public/sw.js mirrors the
// replay part for Background Sync.
//
// What is kept, all of it scoped to the signed-in account (`owner`, the auth user id):
// - queued submissions: a checklist run, an incident report, a daily log entry or handoff, a
//   headcount, a maintenance problem report, a reading or a found item that was sent while offline
//   (the last five since Phase 14; a correction of a log entry or a reading is never queued);
// - incident drafts: only when the person presses "Save draft on this phone";
// - the form of a checklist run the person opened (its fields), to name queued items.
// Accidents are never kept: no draft, no queue, no cache (src/lib/accident-offline-guard.test.ts).

/** Drafts and kept checklist forms older than this are dropped when the app loads. */
export const MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000;

/** At most this many queued items go in one request to /api/offline-sync. */
export const SYNC_BATCH = 20;

/** Limits that the server checks again (src/experiences/employee/offline-sync/core.ts). */
export const MAX_ENTRIES = 300;
export const MAX_NAME = 100;
export const MAX_VALUE = 4000;

/** One form value as typed: [input name, text]. Files are never kept. */
export type Entry = [string, string];

export type QueueKind =
  'checklist' | 'incident' | 'log_entry' | 'headcount' | 'problem_report' | 'reading' | 'lost_item';

/** Every kind the queue holds. public/sw.js sends exactly these (and skips any other). */
export const QUEUE_KINDS: readonly QueueKind[] = [
  'checklist',
  'incident',
  'log_entry',
  'headcount',
  'problem_report',
  'reading',
  'lost_item',
];

/**
 * The fixed words that name a queued item on the phone. Never what was typed: a log entry, a
 * note or a problem summary stays out of the label (incidents keep the 5d label, the start of the
 * summary, which stays on this phone only). A reading adds its type's name, as the admin set it.
 */
export const QUEUE_LABELS: Record<Exclude<QueueKind, 'checklist' | 'incident'>, string> = {
  log_entry: 'Log entry',
  headcount: 'Headcount',
  problem_report: 'Problem report',
  reading: 'Reading',
  lost_item: 'Found item',
};

export type QueueItem = {
  /** The form's own submission id. The database treats a repeat as the same submission. */
  clientSubmissionId: string;
  owner: string;
  orgId: string;
  kind: QueueKind;
  /** The run for a checklist; null for every other kind (its location is in the answers). */
  runId: string | null;
  /** Short words for the list on the phone: the checklist name, or the kind's QUEUE_LABELS. */
  label: string;
  /** The filled-in form, as typed. */
  answers: Entry[];
  savedAt: number;
  /** Waiting to send, or refused by the server (shown with its message until discarded). */
  status: 'waiting' | 'refused';
  message: string | null;
};

export type Draft = {
  id: string;
  owner: string;
  orgId: string;
  locationId: string;
  label: string;
  answers: Entry[];
  savedAt: number;
};

export type KeptRun = {
  /** `${owner}:${runId}` */
  key: string;
  owner: string;
  orgId: string;
  runId: string;
  templateName: string;
  fields: unknown[];
  savedAt: number;
};

export type SyncStatus = 'ok' | 'replayed' | 'refused' | 'retry';

export type SyncResult = {
  client_submission_id: string;
  status: SyncStatus;
  message?: string;
  id?: string;
};

/** Form names that are never kept: React's action fields and the per-form submission id. */
export function keepEntryName(name: string): boolean {
  return !name.startsWith('$ACTION') && name !== 'client_submission_id';
}

/**
 * The text values of a form, in order, without React's action fields or the submission id, and
 * within the limits the server accepts. Non-text values (files) are dropped.
 */
export function entriesFrom(data: Iterable<[string, FormDataEntryValue | string]>): Entry[] {
  const out: Entry[] = [];
  for (const [name, value] of data) {
    if (typeof value !== 'string' || !keepEntryName(name)) continue;
    if (name.length > MAX_NAME) continue;
    out.push([name, value.slice(0, MAX_VALUE)]);
    if (out.length >= MAX_ENTRIES) break;
  }
  return out;
}

/** The first value of a name in kept entries, or ''. */
export function entryValue(entries: readonly Entry[], name: string): string {
  return entries.find(([n]) => n === name)?.[1] ?? '';
}

/** Adds an item, or replaces the one with the same submission id (a second Submit of one form). */
export function enqueue(items: readonly QueueItem[], item: QueueItem): QueueItem[] {
  return [...items.filter((i) => i.clientSubmissionId !== item.clientSubmissionId), item];
}

/** Older than MAX_AGE_MS (or saved in the future, which only a wrong clock does). */
export function isExpired(savedAt: number, now: number, maxAgeMs = MAX_AGE_MS): boolean {
  return now - savedAt > maxAgeMs || savedAt - now > 24 * 60 * 60 * 1000;
}

/** The items that are this person's and waiting, oldest first, cut into request-sized batches. */
export function batchesToSend(items: readonly QueueItem[], owner: string): QueueItem[][] {
  const waiting = items
    .filter((i) => i.owner === owner && i.status === 'waiting' && QUEUE_KINDS.includes(i.kind))
    .sort((a, b) => a.savedAt - b.savedAt);
  const out: QueueItem[][] = [];
  for (let i = 0; i < waiting.length; i += SYNC_BATCH) out.push(waiting.slice(i, i + SYNC_BATCH));
  return out;
}

/** One queued item as /api/offline-sync reads it. public/sw.js bodyFor() builds the same. */
export function syncItem(i: QueueItem) {
  const base = {
    client_submission_id: i.clientSubmissionId,
    org_id: i.orgId,
    answers: i.answers,
  };
  switch (i.kind) {
    case 'checklist':
      return { kind: 'checklist' as const, ...base, run_id: i.runId ?? '' };
    case 'headcount':
      // The count was taken when the person pressed Save, not when the phone got a connection.
      return { kind: 'headcount' as const, ...base, counted_at: new Date(i.savedAt).toISOString() };
    case 'reading':
    case 'lost_item':
      // Taken or found when the person pressed Save, unless the form says another time.
      return { kind: i.kind, ...base, saved_at: new Date(i.savedAt).toISOString() };
    default:
      return { kind: i.kind, ...base };
  }
}

/**
 * The request body for one batch. `sentAt` is the phone's clock at the moment of sending: the
 * server compares it with its own, so a phone whose clock is wrong still gets true times.
 */
export function syncBody(owner: string, items: readonly QueueItem[], sentAt: number) {
  return { owner, sent_at: new Date(sentAt).toISOString(), items: items.map(syncItem) };
}

export type QueueChange = { remove: string[]; update: QueueItem[] };

/**
 * What to do with the queue after the server answered: sent or already sent items are removed,
 * refused items stay with the server's message, and anything else (retry, or no answer for an
 * item) stays waiting.
 */
export function applyResults(
  items: readonly QueueItem[],
  results: readonly SyncResult[],
): QueueChange {
  const byId = new Map(results.map((r) => [r.client_submission_id, r]));
  const change: QueueChange = { remove: [], update: [] };
  for (const item of items) {
    const r = byId.get(item.clientSubmissionId);
    if (!r) continue;
    if (r.status === 'ok' || r.status === 'replayed') change.remove.push(item.clientSubmissionId);
    else if (r.status === 'refused')
      change.update.push({
        ...item,
        status: 'refused',
        message: r.message?.slice(0, 300) || 'This could not be sent.',
      });
  }
  return change;
}

/** A short label for an incident draft: the start of the summary. */
export function draftLabel(entries: readonly Entry[]): string {
  const summary = entryValue(entries, 'summary').trim().replace(/\s+/g, ' ');
  if (!summary) return 'Incident report';
  return summary.length > 60 ? `${summary.slice(0, 57)}...` : summary;
}

/** The witness row numbers in a saved incident form (party_name_3 -> 3), sorted. */
export function partyNumbers(entries: readonly Entry[]): number[] {
  const out = new Set<number>();
  for (const [name] of entries) {
    const m = /^party_(?:role|name|phone|email|minor)_(\d{1,4})$/.exec(name);
    if (m) out.add(Number(m[1]));
  }
  return [...out].sort((a, b) => a - b);
}
