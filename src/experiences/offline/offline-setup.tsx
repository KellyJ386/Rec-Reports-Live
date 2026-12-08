'use client';

// Mounted on the pages that work offline (/app, /app/checklists, a checklist run, a new incident
// report). It registers the one service worker (/sw.js, the same file and scope as push), tells
// this phone's storage who is signed in (someone else's leftovers are deleted, with the worker's
// page cache), drops drafts older than 7 days, and sends the queue on load and when the
// connection comes back. Never mounted on an accident page.
import { useEffect } from 'react';
import { CHANGE_EVENT, offlineStorageAvailable, prepareForOwner } from '@/lib/offline/store';
import { clearWorkerCaches, syncNow } from '@/lib/offline/sync';

export function OfflineSetup({ owner }: { owner: string }) {
  useEffect(() => {
    if (!offlineStorageAvailable()) return;
    let cancelled = false;
    const send = () => {
      if (navigator.onLine) void syncNow(owner).catch(() => null);
    };
    const onWorkerMessage = (event: MessageEvent) => {
      if (event.data && event.data.type === 'queue-changed')
        window.dispatchEvent(new Event(CHANGE_EVENT));
    };
    (async () => {
      if ('serviceWorker' in navigator) {
        await navigator.serviceWorker.register('/sw.js').catch(() => null);
        navigator.serviceWorker.addEventListener('message', onWorkerMessage);
      }
      const someoneElse = await prepareForOwner(owner).catch(() => false);
      if (someoneElse) await clearWorkerCaches();
      if (!cancelled) send();
    })();
    window.addEventListener('online', send);
    return () => {
      cancelled = true;
      window.removeEventListener('online', send);
      if ('serviceWorker' in navigator)
        navigator.serviceWorker.removeEventListener('message', onWorkerMessage);
    };
  }, [owner]);
  return null;
}
