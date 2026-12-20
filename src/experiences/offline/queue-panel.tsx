'use client';

// What is waiting on this phone: the offline banner, how many items wait to send, and every item
// the server refused, with its message and a Discard button. Sent items disappear by themselves.
import { useCallback, useEffect, useState } from 'react';
import type { QueueItem } from '@/lib/offline/queue-logic';
import {
  CHANGE_EVENT,
  listQueue,
  offlineStorageAvailable,
  removeFromQueue,
} from '@/lib/offline/store';
import { useOnline } from './use-online';

export function QueuePanel({ owner }: { owner: string }) {
  const online = useOnline();
  const [items, setItems] = useState<QueueItem[]>([]);

  const load = useCallback(() => {
    if (!offlineStorageAvailable()) return;
    listQueue(owner)
      .then(setItems)
      .catch(() => setItems([]));
  }, [owner]);

  useEffect(() => {
    load();
    window.addEventListener(CHANGE_EVENT, load);
    return () => window.removeEventListener(CHANGE_EVENT, load);
  }, [load]);

  const waiting = items.filter((i) => i.status === 'waiting');
  const refused = items.filter((i) => i.status === 'refused');

  return (
    <>
      {!online ? (
        <p
          role="status"
          className="mb-3 rounded-xl bg-warn-soft px-4 py-3 text-sm font-semibold text-warn"
        >
          Offline. Your checklist will send when you&apos;re back online.
        </p>
      ) : null}
      {waiting.length > 0 ? (
        <p role="status" className="mb-3 rounded-xl bg-surface-2 px-4 py-3 text-sm font-semibold">
          {waiting.length === 1 ? '1 item is' : `${waiting.length} items are`} waiting to send.
        </p>
      ) : null}
      {refused.length > 0 ? (
        <section className="card mb-4 p-4">
          <h2 className="mb-2 font-bold text-danger">Could not be sent</h2>
          <ul className="space-y-3">
            {refused.map((item) => (
              <li key={item.clientSubmissionId}>
                <p className="mb-2 text-sm">
                  <strong>{item.label}:</strong> {item.message}
                </p>
                <button
                  type="button"
                  className="btn btn-secondary"
                  onClick={() => void removeFromQueue([item.clientSubmissionId]).catch(() => null)}
                >
                  Discard
                </button>
              </li>
            ))}
          </ul>
        </section>
      ) : null}
    </>
  );
}
