// Sending the queue (browser only). The page replays on load, on 'online' and after queuing; the
// service worker replays on Background Sync where the browser has it. Both take the same Web Lock,
// and the server is idempotent on client_submission_id, so a double send writes nothing twice.
import { applyResults, batchesToSend, syncBody, type SyncResult } from './queue-logic';
import { sessionAnswer, type SessionAnswer } from './owners';
import { listQueue, removeFromQueue, updateQueue } from './store';

export const SYNC_PATH = '/api/offline-sync';
export const SYNC_TAG = 'rr-offline-sync';
export const SYNC_LOCK = 'rr-offline-sync';

type SyncOutcome = { sent: number; refused: number; waiting: number };

function isResults(value: unknown): value is { results: SyncResult[] } {
  return (
    typeof value === 'object' &&
    value !== null &&
    Array.isArray((value as { results?: unknown }).results)
  );
}

async function sendAll(owner: string): Promise<SyncOutcome> {
  const outcome: SyncOutcome = { sent: 0, refused: 0, waiting: 0 };
  const batches = batchesToSend(await listQueue(owner), owner);
  for (const batch of batches) {
    let res: Response;
    try {
      res = await fetch(SYNC_PATH, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(syncBody(owner, batch, Date.now())),
        credentials: 'same-origin',
        redirect: 'manual',
        cache: 'no-store',
      });
    } catch {
      outcome.waiting += batch.length;
      break; // Still offline: try again later.
    }
    // Not signed in, someone else signed in, or a server error: keep everything waiting.
    if (!res.ok) {
      outcome.waiting += batch.length;
      break;
    }
    const json: unknown = await res.json().catch(() => null);
    if (!isResults(json)) {
      outcome.waiting += batch.length;
      break;
    }
    const change = applyResults(batch, json.results);
    await removeFromQueue(change.remove);
    await updateQueue(change.update);
    outcome.sent += change.remove.length;
    outcome.refused += change.update.length;
    outcome.waiting += batch.length - change.remove.length - change.update.length;
  }
  return outcome;
}

/** Sends this person's waiting items, unless a send is already running in this browser. */
export async function syncNow(owner: string): Promise<SyncOutcome | null> {
  if (typeof navigator === 'undefined') return null;
  if (navigator.locks?.request) {
    return navigator.locks.request(SYNC_LOCK, { ifAvailable: true }, async (lock) =>
      lock ? sendAll(owner) : null,
    );
  }
  return sendAll(owner);
}

type SyncRegistration = ServiceWorkerRegistration & {
  sync?: { register(tag: string): Promise<void> };
};

/** Asks the worker to send the queue when the connection is back (Chrome and Edge only). */
export async function requestBackgroundSync(): Promise<void> {
  try {
    if (!('serviceWorker' in navigator)) return;
    const registration = (await navigator.serviceWorker.getRegistration('/sw.js')) as
      SyncRegistration | undefined;
    await registration?.sync?.register(SYNC_TAG);
  } catch {
    // Not supported or not allowed: the page sends on 'online' and on load instead.
  }
}

/**
 * Asks the server who is signed in on this browser (GET /api/offline-sync). Offline or on a
 * network error the answer is 'unknown' and nothing on the phone changes.
 */
export async function verifySession(): Promise<SessionAnswer> {
  try {
    const res = await fetch(SYNC_PATH, {
      method: 'GET',
      credentials: 'same-origin',
      redirect: 'manual',
      cache: 'no-store',
    });
    const body: unknown = res.status === 200 ? await res.json().catch(() => null) : null;
    return sessionAnswer({ type: res.type, status: res.status, body });
  } catch {
    return { kind: 'unknown' };
  }
}

type WorkerMessage =
  | { type: 'set-owner'; owner: string }
  | { type: 'signed-out' }
  | { type: 'keep-schedule'; org: string; force: boolean }
  | { type: 'drop-schedule' }
  | { type: 'keep-page'; path: string };

/**
 * Tells the worker who the server says is signed in, or that nobody is, or asks it to keep the
 * person's own shifts or the checklist page being shown for offline use. Best effort.
 */
export async function tellWorker(message: WorkerMessage): Promise<void> {
  try {
    if (!('serviceWorker' in navigator)) return;
    const registration = await navigator.serviceWorker.getRegistration('/sw.js');
    const worker = registration?.active ?? registration?.waiting ?? registration?.installing;
    worker?.postMessage(message);
  } catch {
    // The worker reads the owner from IndexedDB as well.
  }
}

/**
 * Tells the worker to delete its page and file caches, and waits for its answer (at most 2.5
 * seconds). Used on sign-out.
 */
export async function clearWorkerCaches(): Promise<void> {
  try {
    if (!('serviceWorker' in navigator)) return;
    const registration = await navigator.serviceWorker.getRegistration('/sw.js');
    const worker = registration?.active;
    if (!worker) return;
    await new Promise<void>((resolve) => {
      const channel = new MessageChannel();
      const timer = setTimeout(resolve, 2500);
      channel.port1.onmessage = () => {
        clearTimeout(timer);
        resolve();
      };
      worker.postMessage({ type: 'clear-caches' }, [channel.port2]);
    });
  } catch {
    // Best effort.
  }
}
