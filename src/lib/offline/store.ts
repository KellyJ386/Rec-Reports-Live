// IndexedDB for slice 5d (browser only; import from 'use client' files). One database per
// browser, every record tagged with its owner (the signed-in auth user id). public/sw.js opens the
// same database with the same version and stores for Background Sync: change both together.
//
// Never import this from accident code: src/lib/accident-offline-guard.test.ts refuses it.
import { isExpired, notOwnedBy, type Draft, type KeptRun, type QueueItem } from './queue-logic';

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

/**
 * Called when an /app page loads: records who is signed in, deletes anything another person left
 * on this phone, and drops drafts and kept checklist forms older than 7 days. Returns true when
 * someone else's data was removed (the worker's page cache is then cleared as well).
 */
export async function prepareForOwner(owner: string, now = Date.now()): Promise<boolean> {
  const otherOwner = await tx(['queue', 'drafts', 'runs', 'meta'], 'readwrite', async (t) => {
    const meta = await one<{ key: string; value: string }>(t, 'meta', 'owner');
    const queue = await all<QueueItem>(t, 'queue');
    const drafts = await all<Draft>(t, 'drafts');
    const runs = await all<KeptRun>(t, 'runs');
    for (const q of notOwnedBy(queue, owner)) t.objectStore('queue').delete(q.clientSubmissionId);
    for (const d of drafts) {
      if (d.owner !== owner || isExpired(d.savedAt, now)) t.objectStore('drafts').delete(d.id);
    }
    for (const r of runs) {
      if (r.owner !== owner || isExpired(r.savedAt, now)) t.objectStore('runs').delete(r.key);
    }
    t.objectStore('meta').put({ key: 'owner', value: owner });
    return meta !== undefined && meta.value !== owner;
  });
  changed();
  return otherOwner;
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

/** How many items wait to send on this phone, whoever saved them (asked before sign-out). */
export async function countWaiting(): Promise<number> {
  const items = await tx(['queue'], 'readonly', (t) => all<QueueItem>(t, 'queue'));
  return items.filter((i) => i.status === 'waiting').length;
}

/** Deletes the whole database (sign-out). Resolves even if it is blocked or fails. */
export function deleteOfflineDatabase(): Promise<void> {
  return new Promise((resolve) => {
    if (!offlineStorageAvailable()) return resolve();
    try {
      const req = indexedDB.deleteDatabase(DB_NAME);
      req.onsuccess = () => resolve();
      req.onerror = () => resolve();
      req.onblocked = () => resolve();
    } catch {
      resolve();
    }
  });
}
