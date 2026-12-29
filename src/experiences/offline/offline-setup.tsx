'use client';

// Mounted on /app for every signed-in person, and on the pages that work offline
// (/app/checklists, a checklist run, a new incident report). It registers the one service worker
// (/sw.js, the same file and scope as push), then asks the server who is signed in
// (GET /api/offline-sync) and only then tells this phone's storage and the worker (src/lib/offline
// /owners.ts). The `owner` written in this page proves nothing: the page may be a copy the worker
// kept. When the server confirms the owner, their stale data is pruned and the queue is sent;
// when the server says nobody is signed in, the worker forgets its owner and its kept pages.
// Offline nothing changes. Never mounted on an accident page.
//
// `keep` renders the success marker the worker needs before it keeps a page for offline use
// (public/sw.js, `data-rr-offline-page`): pass it only on a page that rendered without an error.
// It also asks the worker to keep the page being shown ('keep-page'): a checklist opened with a
// tap inside the app is not a page load, so the worker would not see it. The worker keeps only
// checklist pages this way.
import { useEffect } from 'react';
import {
  CHANGE_EVENT,
  confirmOwner,
  forgetSession,
  offlineStorageAvailable,
} from '@/lib/offline/store';
import { syncNow, tellWorker, verifySession } from '@/lib/offline/sync';

//
// `scheduleOrg` (the active organization) asks the worker to keep the person's own shifts there
// (/app/schedule/mine) as well, once the server has confirmed who is signed in. `scheduleShownAt`
// (the time this render was made) asks for a fresh copy each time: pass it where a shift may just
// have changed. A null `scheduleOrg` says that they cannot see a schedule there (any more), so a
// kept copy goes.
export function OfflineSetup({
  owner,
  keep = false,
  scheduleOrg,
  scheduleShownAt,
}: {
  owner: string;
  keep?: boolean;
  scheduleOrg?: string | null;
  scheduleShownAt?: number;
}) {
  useEffect(() => {
    if (!offlineStorageAvailable()) return;
    let cancelled = false;
    const check = async () => {
      const answer = await verifySession();
      if (cancelled) return;
      if (answer.kind === 'signed_in') {
        await confirmOwner(answer.owner).catch(() => null);
        await tellWorker({ type: 'set-owner', owner: answer.owner });
        if (!cancelled && answer.owner === owner && navigator.onLine) {
          void syncNow(owner).catch(() => null);
          if (keep) await tellWorker({ type: 'keep-page', path: window.location.pathname });
          if (scheduleOrg === null) await tellWorker({ type: 'drop-schedule' });
          if (scheduleOrg)
            await tellWorker({
              type: 'keep-schedule',
              org: scheduleOrg,
              force: scheduleShownAt !== undefined,
            });
        }
      } else if (answer.kind === 'signed_out') {
        await forgetSession().catch(() => null);
        await tellWorker({ type: 'signed-out' });
      }
    };
    const onOnline = () => void check();
    const onWorkerMessage = (event: MessageEvent) => {
      if (event.data && event.data.type === 'queue-changed')
        window.dispatchEvent(new Event(CHANGE_EVENT));
    };
    (async () => {
      if ('serviceWorker' in navigator) {
        await navigator.serviceWorker.register('/sw.js').catch(() => null);
        navigator.serviceWorker.addEventListener('message', onWorkerMessage);
      }
      if (!cancelled) await check();
    })();
    window.addEventListener('online', onOnline);
    return () => {
      cancelled = true;
      window.removeEventListener('online', onOnline);
      if ('serviceWorker' in navigator)
        navigator.serviceWorker.removeEventListener('message', onWorkerMessage);
    };
  }, [owner, keep, scheduleOrg, scheduleShownAt]);
  return keep ? <div hidden data-rr-offline-page={owner} /> : null;
}
