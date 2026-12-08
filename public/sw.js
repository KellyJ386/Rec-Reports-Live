// Rec Reports service worker: push notifications (Phase 2) and offline (Phase 5 slice 5d).
//
// Push: it shows a notification when a push arrives and opens the link when the notification is
// tapped. The payload is built by the notification worker
// (src/domains/communications/worker/payloads.ts): { title, body, url, urgent }.
//
// Offline (docs/ARCHITECTURE.md "Offline", docs/SECURITY.md "Offline"):
// - Files under /_next/static/ are kept (cache first). They hold no one's data.
// - Pages: only GET navigations to /app, /app/checklists and /app/checklists/<run id> are kept,
//   network first, and only when the server marked the response with X-Offline-Cache: page
//   (next.config.ts). Nothing else is ever stored: no API or Server Action response, no RSC data,
//   no accident or incident page, no admin page. Offline, any other /app page gets /offline.
// - Sign-out (and a different person signing in) sends 'clear-caches': every cache is deleted.
// - Background Sync ('rr-offline-sync') sends the IndexedDB queue to /api/offline-sync, the same
//   way src/lib/offline/sync.ts does from the page. The database and store layout must match
//   src/lib/offline/store.ts.

const STATIC_CACHE = 'rr-static-v1';
const PAGE_CACHE = 'rr-pages-v1';
const OFFLINE_URL = '/offline';
const OUR_CACHES = [STATIC_CACHE, PAGE_CACHE];
const MAX_STATIC_ENTRIES = 300;
const NAVIGATION_TIMEOUT_MS = 10000;

const DB_NAME = 'rec-reports-offline';
const DB_VERSION = 1;
const SYNC_TAG = 'rr-offline-sync';
const SYNC_LOCK = 'rr-offline-sync';
const SYNC_BATCH = 20;

const RUN_PAGE =
  /^\/app\/checklists\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** The only pages kept for offline use. Accidents, incidents and admin pages never match. */
function isCacheablePage(pathname) {
  return pathname === '/app' || pathname === '/app/checklists' || RUN_PAGE.test(pathname);
}

/** Pages under /app get the offline page when there is no network; nothing is kept for them. */
function isAppPage(pathname) {
  return pathname === '/app' || pathname.startsWith('/app/');
}

const FALLBACK = {
  title: 'Rec Reports',
  body: 'Open Rec Reports to read it',
  url: '/app',
  urgent: false,
};

function readPayload(event) {
  try {
    const data = event.data ? event.data.json() : null;
    if (data && typeof data === 'object') {
      return {
        title:
          typeof data.title === 'string' && data.title ? data.title.slice(0, 120) : FALLBACK.title,
        body: typeof data.body === 'string' && data.body ? data.body.slice(0, 200) : FALLBACK.body,
        url: typeof data.url === 'string' ? data.url : FALLBACK.url,
        urgent: data.urgent === true,
      };
    }
  } catch {
    // Not JSON: show the fallback.
  }
  return FALLBACK;
}

// Only links to this site are opened, whatever the payload says.
function safeUrl(url) {
  try {
    const target = new URL(url, self.location.origin);
    return target.origin === self.location.origin
      ? target.href
      : new URL('/app', self.location.origin).href;
  } catch {
    return new URL('/app', self.location.origin).href;
  }
}

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches
      .open(PAGE_CACHE)
      .then((cache) => cache.add(new Request(OFFLINE_URL, { cache: 'reload' })))
      .catch(() => undefined)
      .then(() => self.skipWaiting()),
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((names) =>
        Promise.all(
          names
            .filter((n) => n.startsWith('rr-') && !OUR_CACHES.includes(n))
            .map((n) => caches.delete(n)),
        ),
      )
      .then(() => self.clients.claim()),
  );
});

// ---------------------------------------------------------------------------------------------
// Caching

function withTimeout(promise, ms) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('timeout')), ms);
    promise.then(
      (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      (error) => {
        clearTimeout(timer);
        reject(error);
      },
    );
  });
}

/** Keep a page only if it is the page asked for (not a redirect to sign-in) and marked. */
function shouldKeepPage(request, response) {
  if (!response || !response.ok || response.redirected || response.type !== 'basic') return false;
  if (response.headers.get('X-Offline-Cache') !== 'page') return false;
  const asked = new URL(request.url);
  const got = new URL(response.url);
  return got.origin === self.location.origin && got.pathname === asked.pathname;
}

async function offlineFallback() {
  const cached = await caches.match(OFFLINE_URL, { cacheName: PAGE_CACHE });
  return (
    cached ||
    new Response('<!doctype html><title>Offline</title><p>You are offline.</p>', {
      status: 503,
      headers: { 'Content-Type': 'text/html; charset=utf-8' },
    })
  );
}

async function navigate(event, url) {
  const keep = isCacheablePage(url.pathname);
  // A page is kept under its path alone: ?saved=1 and the like share one copy.
  const key = new Request(url.origin + url.pathname);
  const kept = () => (keep ? caches.match(key, { cacheName: PAGE_CACHE }) : Promise.resolve(null));
  const network = fetch(event.request);
  network.catch(() => undefined); // handled below; this only silences a late failure
  let response;
  try {
    // A page with a kept copy gives up on a very slow network and shows the copy; a page
    // without one waits for the server.
    response = keep ? await withTimeout(network, NAVIGATION_TIMEOUT_MS) : await network;
  } catch {
    const cached = await kept();
    if (cached) return cached;
    try {
      response = await network;
    } catch {
      return offlineFallback();
    }
  }
  if (keep && shouldKeepPage(event.request, response)) {
    const copy = response.clone();
    event.waitUntil(caches.open(PAGE_CACHE).then((cache) => cache.put(key, copy)));
  }
  return response;
}

async function trimStatic(cache) {
  const keys = await cache.keys();
  for (let i = 0; i < keys.length - MAX_STATIC_ENTRIES; i++) await cache.delete(keys[i]);
}

async function staticFile(event) {
  const cache = await caches.open(STATIC_CACHE);
  const cached = await cache.match(event.request);
  if (cached) return cached;
  const response = await fetch(event.request);
  if (response.ok && response.type === 'basic') {
    const copy = response.clone();
    event.waitUntil(cache.put(event.request, copy).then(() => trimStatic(cache)));
  }
  return response;
}

self.addEventListener('fetch', (event) => {
  const request = event.request;
  if (request.method !== 'GET') return; // Server Actions and API writes pass straight through.
  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return;
  if (url.pathname.startsWith('/_next/static/')) {
    event.respondWith(staticFile(event));
    return;
  }
  // RSC fetches (client-side navigation data) are never kept: only real page loads are.
  if (request.mode === 'navigate' && isAppPage(url.pathname) && !request.headers.get('RSC')) {
    event.respondWith(navigate(event, url));
  }
});

self.addEventListener('message', (event) => {
  const data = event.data;
  if (!data || data.type !== 'clear-caches') return;
  const port = event.ports && event.ports[0];
  event.waitUntil(
    caches
      .keys()
      .then((names) =>
        Promise.all(names.filter((n) => n.startsWith('rr-')).map((n) => caches.delete(n))),
      )
      // Keep the offline page itself: it holds nobody's data.
      .then(() => caches.open(PAGE_CACHE))
      .then((cache) => cache.add(new Request(OFFLINE_URL, { cache: 'reload' })))
      .catch(() => undefined)
      .then(() => {
        if (port) port.postMessage({ type: 'cleared' });
      }),
  );
});

// ---------------------------------------------------------------------------------------------
// Background Sync: the same replay as src/lib/offline/sync.ts.

function openDb() {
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

function request(req) {
  return new Promise((resolve, reject) => {
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}

async function readQueue() {
  const db = await openDb();
  try {
    const t = db.transaction(['queue', 'meta'], 'readonly');
    const meta = await request(t.objectStore('meta').get('owner'));
    const items = await request(t.objectStore('queue').getAll());
    return { owner: meta ? meta.value : null, items };
  } finally {
    db.close();
  }
}

async function writeResults(batch, results) {
  const byId = new Map(results.map((r) => [r.client_submission_id, r]));
  const db = await openDb();
  try {
    const t = db.transaction(['queue'], 'readwrite');
    const store = t.objectStore('queue');
    for (const item of batch) {
      const r = byId.get(item.clientSubmissionId);
      if (!r) continue;
      if (r.status === 'ok' || r.status === 'replayed') store.delete(item.clientSubmissionId);
      else if (r.status === 'refused')
        store.put({
          ...item,
          status: 'refused',
          message: (r.message || 'This could not be sent.').slice(0, 300),
        });
    }
    await new Promise((resolve, reject) => {
      t.oncomplete = resolve;
      t.onerror = () => reject(t.error);
    });
  } finally {
    db.close();
  }
}

function bodyFor(owner, batch) {
  return {
    owner,
    items: batch.map((i) =>
      i.kind === 'checklist'
        ? {
            kind: 'checklist',
            client_submission_id: i.clientSubmissionId,
            org_id: i.orgId,
            run_id: i.runId || '',
            answers: i.answers,
          }
        : {
            kind: 'incident',
            client_submission_id: i.clientSubmissionId,
            org_id: i.orgId,
            answers: i.answers,
          },
    ),
  };
}

async function sendQueue() {
  const { owner, items } = await readQueue();
  if (!owner) return;
  const waiting = items
    .filter((i) => i.owner === owner && i.status === 'waiting')
    .sort((a, b) => a.savedAt - b.savedAt);
  for (let i = 0; i < waiting.length; i += SYNC_BATCH) {
    const batch = waiting.slice(i, i + SYNC_BATCH);
    // A network failure rejects, so the browser retries the sync later.
    const res = await fetch('/api/offline-sync', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(bodyFor(owner, batch)),
      credentials: 'same-origin',
      redirect: 'manual',
      cache: 'no-store',
    });
    if (!res.ok) return; // Not signed in or someone else: the page sends it later.
    const json = await res.json().catch(() => null);
    if (!json || !Array.isArray(json.results)) return;
    await writeResults(batch, json.results);
  }
  const windows = await self.clients.matchAll({ type: 'window' });
  for (const w of windows) w.postMessage({ type: 'queue-changed' });
}

self.addEventListener('sync', (event) => {
  if (event.tag !== SYNC_TAG) return;
  event.waitUntil(
    self.navigator && self.navigator.locks
      ? self.navigator.locks.request(SYNC_LOCK, () => sendQueue())
      : sendQueue(),
  );
});

// ---------------------------------------------------------------------------------------------
// Push

self.addEventListener('push', (event) => {
  const n = readPayload(event);
  event.waitUntil(
    self.registration.showNotification(n.title, {
      body: n.body,
      data: { url: safeUrl(n.url) },
      requireInteraction: n.urgent,
    }),
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const url = safeUrl(event.notification.data && event.notification.data.url);
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((windows) => {
      for (const client of windows) {
        if ('focus' in client) {
          return client
            .focus()
            .then((focused) => ('navigate' in focused ? focused.navigate(url) : focused));
        }
      }
      return self.clients.openWindow(url);
    }),
  );
});
