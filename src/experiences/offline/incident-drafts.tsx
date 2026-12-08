'use client';

// Incident drafts kept on this phone for the signed-in person (never on the server), newest
// first, with Resume and Delete. Drafts older than 7 days are dropped when the app loads.
import { useCallback, useEffect, useState } from 'react';
import type { Draft } from '@/lib/offline/queue-logic';
import {
  CHANGE_EVENT,
  deleteDraft,
  listDrafts,
  offlineStorageAvailable,
} from '@/lib/offline/store';
import { buildHref } from '@/lib/paging';

function savedWhen(savedAt: number): string {
  return new Date(savedAt).toLocaleString(undefined, {
    weekday: 'short',
    hour: 'numeric',
    minute: '2-digit',
  });
}

export function IncidentDrafts({ owner, orgId }: { owner: string; orgId: string }) {
  const [drafts, setDrafts] = useState<Draft[]>([]);

  const load = useCallback(() => {
    if (!offlineStorageAvailable()) return;
    listDrafts(owner)
      .then((all) => setDrafts(all.filter((d) => d.orgId === orgId)))
      .catch(() => setDrafts([]));
  }, [owner, orgId]);

  useEffect(() => {
    load();
    window.addEventListener(CHANGE_EVENT, load);
    return () => window.removeEventListener(CHANGE_EVENT, load);
  }, [load]);

  if (drafts.length === 0) return null;
  return (
    <section>
      <h2>Drafts on this phone</h2>
      <p>Not sent yet. Drafts are deleted after 7 days.</p>
      <ul>
        {drafts.map((d) => (
          <li key={d.id}>
            <p>
              {d.label} (saved {savedWhen(d.savedAt)})
            </p>
            <a href={buildHref('/app/incidents/new', { location: d.locationId, draft: d.id })}>
              Resume
            </a>{' '}
            <button type="button" onClick={() => void deleteDraft(d.id).catch(() => null)}>
              Delete
            </button>
          </li>
        ))}
      </ul>
    </section>
  );
}
