// IndexedDB for slice 5d (browser only; import from 'use client' files). One database per
// browser, every record tagged with its owner (the signed-in auth user id) and partitioned by it:
// the rules of who may delete what are in ./owners.ts. public/sw.js opens the
// same database with the same version and stores for Background Sync: change both together.
//
// Never import this from accident code: src/lib/accident-offline-guard.test.ts refuses it.
import {
  META_OWNER,
  hasRoomFor,
  metaSeenKey,
  metaVerifiedKey,
  prunePlan,
  queueGate,
  signOutPlan,
  type DeletePlan,
  type PhoneRecords,
  type QueueGate,
} from './owners';
import { isExpired, type Draft, type KeptRun, type QueueItem } from './queue-logic';

export const DB_NAME = 'rec-reports-offline';
const DB_VERSION = 1;
type StoreName = 'queue' | 'drafts' | 'runs' | 'meta';

/** Fired on window when the queue or drafts change (here, after a sync, or from the worker). */
export const CHANGE_EVENT = 'rr-offline-change';

export function offlineStorageAvailable(): boolean {
  return typeof window !== 'undefined' && 'indexedDB' in window;
}

function open(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, DB_VERSION);
    req.onupgradeneeded = () => {
      const db = req.result;
      if (!db.objectStoreNames.contains('queue'))
        db.createObjectStore('queue', { keyPath: 'clientSubmissionId' });
      if (!db.objectStoreNames.contains('drafts'))
        db.createObjectStore('drafts', { keyPath: 'id' });
      if (!db.objectStoreNames.contains('runs')) db.createObjectStore('runs', { keyPath: 'key' });
      if (!db.objectStoreNames.contains('meta')) db.createObjectStore('meta', { keyPath: 'key' });
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}

/** Runs one transaction and closes the database afterwards, so sign-out can delete it. */
async function tx<T>(
  stores: StoreName[],
  mode: IDBTransactionMode,
  work: (t: IDBTransaction) => Promise<T> | T,
): Promise<T> {
  const db = await open();
  try {
    const t = db.transaction(stores, mode);
    const done = new Promise<void>((resolve, reject) => {
      t.oncomplete = () => resolve();
      t.onerror = () => reject(t.error);
      t.onabort = () => reject(t.error);
    });
    const result = await work(t);
    await done;
    return result;
  } finally {
    db.close();
  }
}

function all<T>(t: IDBTransaction, store: StoreName): Promise<T[]> {
  return new Promise((resolve, reject) => {
    const req = t.objectStore(store).getAll();
    req.onsuccess = () => resolve(req.result as T[]);
    req.onerror = () => reject(req.error);
  });
}

function one<T>(t: IDBTransaction, store: StoreName, key: string): Promise<T | undefined> {
  return new Promise((resolve, reject) => {
    const req = t.objectStore(store).get(key);
    req.onsuccess = () => resolve(req.result as T | undefined);
    req.onerror = () => reject(req.error);
  });
}

function changed() {
  if (typeof window !== 'undefined') window.dispatchEvent(new Event(CHANGE_EVENT));
}

type Meta = { key: string; value: unknown };

async function readRecords(t: IDBTransaction): Promise<PhoneRecords> {
  const [queue, drafts, runs, meta] = await Promise.all([
    all<QueueItem>(t, 'queue'),
    all<Draft>(t, 'drafts'),
    all<KeptRun>(t, 'runs'),
    all<Meta>(t, 'meta'),
  ]);
  const seen = new Map<string, number>();
  for (const m of meta) {
    if (m.key.startsWith('seen:') && typeof m.value === 'number') seen.set(m.key.slice(5), m.value);
  }
  return { queue, drafts, runs, seen };
}

function applyPlan(t: IDBTransaction, plan: DeletePlan) {
  for (const id of plan.queue) t.objectStore('queue').delete(id);
  for (const id of plan.drafts) t.objectStore('drafts').delete(id);
  for (const key of plan.runs) t.objectStore('runs').delete(key);
  for (const o of plan.owners) {
    t.objectStore('meta').delete(metaSeenKey(o));
    t.objectStore('meta').delete(metaVerifiedKey(o));
  }
}

/**
 * The server has just confirmed that `owner` is signed in (GET /api/offline-sync answered with
 * this id). Records them as this phone's current owner, seen and verified now, and drops their
 * own expired drafts and kept forms and everything of anyone not seen for 30 days. Never deletes
 * anything else of another person. Only ever called with an owner the server named, never with
 * the owner written in a page (which may be a cached copy).
 */
export async function confirmOwner(owner: string, now = Date.now()): Promise<void> {
  await tx(['queue', 'drafts', 'runs', 'meta'], 'readwrite', async (t) => {
    const records = await readRecords(t);
    applyPlan(t, prunePlan(records, owner, now));
    t.objectStore('meta').put({ key: META_OWNER, value: owner });
    t.objectStore('meta').put({ key: metaSeenKey(owner), value: now });
    t.objectStore('meta').put({ key: metaVerifiedKey(owner), value: now });
  });
  changed();
}

/**
 * Nobody is signed in any more (the sign-in page loaded, or the server said so): no current
 * owner, no verified session, no kept checklist forms. Queued items and drafts stay, each with its
 * owner: they are that person's unsent work and are sent only when that person signs in again.
 */
export async function forgetSession(): Promise<void> {
  await tx(['runs', 'meta'], 'readwrite', async (t) => {
    const meta = await all<Meta>(t, 'meta');
    for (const m of meta) {
      if (m.key === META_OWNER || m.key.startsWith('verified:'))
        t.objectStore('meta').delete(m.key);
    }
    t.objectStore('runs').clear();
  });
  changed();
}

/** The person's own sign-out: deletes their records and marks, never anyone else's. */
export async function deleteOwnerData(owner: string): Promise<void> {
  await tx(['queue', 'drafts', 'runs', 'meta'], 'readwrite', async (t) => {
    const records = await readRecords(t);
    applyPlan(t, signOutPlan(records, owner));
    const current = await one<Meta>(t, 'meta', META_OWNER);
    if (current?.value === owner) t.objectStore('meta').delete(META_OWNER);
  });
  changed();
}

/**
 * Whether a form on a page rendered for `pageOwner` may be kept on this phone now: the worker's
 * current owner must be that person, verified online in the last 12 hours, and the phone must have
 * room for them (src/lib/offline/owners.ts).
 */
export async function queueGateFor(pageOwner: string, now = Date.now()): Promise<QueueGate> {
  return tx(['queue', 'drafts', 'runs', 'meta'], 'readonly', async (t) => {
    const records = await readRecords(t);
    const current = await one<Meta>(t, 'meta', META_OWNER);
    const verified = await one<Meta>(t, 'meta', metaVerifiedKey(pageOwner));
    return queueGate({
      pageOwner,
      currentOwner: typeof current?.value === 'string' ? current.value : null,
      verifiedAt: typeof verified?.value === 'number' ? verified.value : null,
      room: hasRoomFor(records, pageOwner, now),
      now,
    });
  });
}

export async function listQueue(owner: string): Promise<QueueItem[]> {
  const items = await tx(['queue'], 'readonly', (t) => all<QueueItem>(t, 'queue'));
  return items.filter((i) => i.owner === owner).sort((a, b) => a.savedAt - b.savedAt);
}

export async function addToQueue(item: QueueItem): Promise<void> {
  // Keyed by submission id: a second Submit of the same form replaces the first (see enqueue()).
  await tx(['queue'], 'readwrite', (t) => {
    t.objectStore('queue').put(item);
  });
  changed();
}

export async function removeFromQueue(ids: readonly string[]): Promise<void> {
  if (ids.length === 0) return;
  await tx(['queue'], 'readwrite', (t) => {
    for (const id of ids) t.objectStore('queue').delete(id);
  });
  changed();
}

export async function updateQueue(items: readonly QueueItem[]): Promise<void> {
  if (items.length === 0) return;
  await tx(['queue'], 'readwrite', (t) => {
    for (const i of items) t.objectStore('queue').put(i);
  });
  changed();
}

export async function listDrafts(owner: string, now = Date.now()): Promise<Draft[]> {
  const drafts = await tx(['drafts'], 'readonly', (t) => all<Draft>(t, 'drafts'));
  return drafts
    .filter((d) => d.owner === owner && !isExpired(d.savedAt, now))
    .sort((a, b) => b.savedAt - a.savedAt);
}

export async function getDraft(owner: string, id: string): Promise<Draft | null> {
  const draft = await tx(['drafts'], 'readonly', (t) => one<Draft>(t, 'drafts', id));
  return draft && draft.owner === owner && !isExpired(draft.savedAt, Date.now()) ? draft : null;
}

export async function saveDraft(draft: Draft): Promise<void> {
  await tx(['drafts'], 'readwrite', (t) => {
    t.objectStore('drafts').put(draft);
  });
  changed();
}

export async function deleteDraft(id: string): Promise<void> {
  await tx(['drafts'], 'readwrite', (t) => {
    t.objectStore('drafts').delete(id);
  });
  changed();
}

export async function keepRun(run: KeptRun): Promise<void> {
  await tx(['runs'], 'readwrite', (t) => {
    t.objectStore('runs').put(run);
  });
}

/** How many of this person's items wait to send (asked before their sign-out). */
export async function countWaiting(owner: string): Promise<number> {
  const items = await tx(['queue'], 'readonly', (t) => all<QueueItem>(t, 'queue'));
  return items.filter((i) => i.owner === owner && i.status === 'waiting').length;
}
