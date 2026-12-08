'use client';

// Mounted on /sign-in. Whoever used this phone before is no longer signed in here, so the phone
// forgets its current owner and every verified session, the kept checklist forms go, and the
// worker deletes its kept pages (it does the same when it sees a navigation to /sign-in).
// Queued items and drafts stay, each with its owner: they are that person's unsent work and are
// sent only when that same person signs in again (src/lib/offline/owners.ts). It never registers
// the worker: a phone without one has nothing to clear.
import { useEffect } from 'react';
import { forgetSession, offlineStorageAvailable } from '@/lib/offline/store';
import { tellWorker } from '@/lib/offline/sync';

export function SignInReset() {
  useEffect(() => {
    if (!offlineStorageAvailable()) return;
    void forgetSession().catch(() => null);
    void tellWorker({ type: 'signed-out' });
  }, []);
  return null;
}
