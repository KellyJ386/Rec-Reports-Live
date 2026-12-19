'use client';

// For the accident form: says plainly that a connection is needed. Accidents keep nothing on the
// phone (no draft, no queue, no cache), so this only reads navigator.onLine.
import { useSyncExternalStore } from 'react';

function subscribe(onChange: () => void) {
  window.addEventListener('online', onChange);
  window.addEventListener('offline', onChange);
  return () => {
    window.removeEventListener('online', onChange);
    window.removeEventListener('offline', onChange);
  };
}

export function ConnectionNotice({ message }: { message: string }) {
  const online = useSyncExternalStore(
    subscribe,
    () => navigator.onLine,
    () => true,
  );
  return online ? null : <p role="alert">{message}</p>;
}
