'use client';

// The sign-out button. It is a normal form posting to the signOut Server Action, so it works
// with JavaScript off. With JavaScript on, it first looks up this browser's push subscription,
// puts its endpoint in a hidden field (the server deletes that row for the person) and
// unsubscribes it, then submits. Every step is best effort and time-boxed: a failure never stops
// the sign-out.
//
// Slice 5d: it also deletes what this person keeps on this phone for offline use (their queue,
// drafts and kept checklist forms, never another person's: src/lib/offline/owners.ts) and asks the
// service worker to delete its caches. Their data is deleted only when the server confirms that
// the session being signed out is theirs (the page may be a copy the worker kept, pressed by
// someone else). If items are still waiting to send, the person is asked first.
import { useRef, type FormEvent } from 'react';
import { countWaiting, deleteOwnerData, offlineStorageAvailable } from '@/lib/offline/store';
import { clearWorkerCaches, verifySession } from '@/lib/offline/sync';
import { signOut } from './actions';

const STEP_TIMEOUT_MS = 2500;

function withTimeout<T>(work: Promise<T>): Promise<T | null> {
  return Promise.race([
    work,
    new Promise<null>((resolve) => setTimeout(() => resolve(null), STEP_TIMEOUT_MS)),
  ]);
}

export function SignOutForm({ owner }: { owner: string }) {
  const endpoint = useRef<HTMLInputElement>(null);
  const ready = useRef(false);

  async function onSubmit(event: FormEvent<HTMLFormElement>) {
    if (ready.current) return;
    event.preventDefault();
    const form = event.currentTarget;
    if (offlineStorageAvailable()) {
      const answer = await withTimeout(verifySession());
      if (answer?.kind === 'signed_in' && answer.owner === owner) {
        const waiting = await withTimeout(countWaiting(owner).catch(() => 0));
        if (
          waiting &&
          !window.confirm(
            `${waiting === 1 ? '1 item has' : `${waiting} items have`} not been sent yet. Signing out deletes ${waiting === 1 ? 'it' : 'them'} from this phone. Sign out anyway?`,
          )
        )
          return;
        await withTimeout(deleteOwnerData(owner).catch(() => undefined));
      }
    }
    if ('serviceWorker' in navigator) await withTimeout(clearWorkerCaches());
    if ('serviceWorker' in navigator && 'PushManager' in window) await unsubscribePush();
    ready.current = true;
    form.requestSubmit();
  }

  async function unsubscribePush() {
    try {
      const subscription = await withTimeout(
        (async () => {
          const registration = await navigator.serviceWorker.getRegistration('/sw.js');
          return registration ? await registration.pushManager.getSubscription() : null;
        })(),
      );
      if (subscription) {
        if (endpoint.current) endpoint.current.value = subscription.endpoint;
        await withTimeout(subscription.unsubscribe().catch(() => false));
      }
    } catch {
      // Sign out anyway.
    }
  }

  return (
    <form action={signOut} onSubmit={onSubmit}>
      <input ref={endpoint} type="hidden" name="push_endpoint" defaultValue="" />
      <button type="submit" className="btn btn-secondary w-full">
        Sign out
      </button>
    </form>
  );
}
