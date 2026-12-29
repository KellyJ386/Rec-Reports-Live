// Rec Reports service worker: push notifications (Phase 2) and offline (Phase 5 slice 5d; Phase 14
// added log entries, headcounts, problem reports, readings and found items to the queue, and the
// person's own shifts as a page to read).
//
// Push: it shows a notification when a push arrives and opens the link when the notification is
// tapped. The payload is built by the notification worker
// (src/domains/communications/worker/payloads.ts): { title, body, url, urgent }.
//
// Offline (docs/ARCHITECTURE.md "Offline", docs/SECURITY.md "Offline"):
// - Files under /_next/static/ are kept (cache first). They hold no one's data.
// - Pages: only /app, /app/checklists, /app/checklists/<run id> and /app/schedule/mine (the
//   person's own shifts, no one else's) are kept, and only when the server marked the response with X-Offline-Cache: page (next.config.ts) AND
//   the page rendered without an error, which the page says with exactly one success marker
//   naming its owner (<div hidden data-rr-offline-page="<auth user id>">, OfflineSetup `keep`).
//   Nothing else is ever stored: no API or Server Action response, no RSC data, no accident or
//   incident page, no admin page.
// - Owners (src/lib/offline/owners.ts): a kept page is stored under its owner (in the cache key
//   and an X-Offline-Owner header) and served only to the phone's current owner. The current
//   owner is set from a page the server just rendered (its marker) or by OfflineSetup after the
//   server confirmed the session ('set-owner'). A navigation to /sign-in, or 'signed-out' from a
//   page, forgets the owner and deletes every kept page. When the owner changes, the other
//   person's kept pages are deleted (pages only: their queue and drafts stay theirs).
// - 'keep-schedule' (from Home and the schedule) fetches /app/schedule/mine in the background, so
//   the shifts are there without having been opened: at most every 30 minutes per organization,
//   or at once with `force` (the schedule was just shown, so it may have changed). That fetch says
//   X-Offline-Keep, so the server does not take it for the person's activity (src/proxy.ts), and
//   it never sets the phone's owner. With no network, /app/schedule goes to that page.
// - 'keep-page' (from a checklist page that rendered without an error) fetches that page in the
//   background too. A checklist is opened with a tap inside the app, which is not a page load, so
//   without this only a reloaded checklist would be there offline. Checklist pages only.
// - Nothing that was fetched before a sign-out is kept after it (`epoch`), and nothing fetched for
//   one person is kept once the phone belongs to another.
// - A kept page is served only when the network fails (offline). Online, the server always
//   answers, however slow. Offline, any other /app page gets /offline.
// - Sign-out sends 'clear-caches': every cache is deleted.
// - Background Sync ('rr-offline-sync') sends the IndexedDB queue to /api/offline-sync, the same
//   way src/lib/offline/sync.ts does from the page. The database and store layout must match
//   src/lib/offline/store.ts.

const STATIC_CACHE = 'rr-static-v1';
const PAGE_CACHE = 'rr-pages-v1';
const OFFLINE_URL = '/offline';
const OUR_CACHES = [STATIC_CACHE, PAGE_CACHE];
const MAX_STATIC_ENTRIES = 300;
const OWNER_HEADER = 'X-Offline-Owner';
const KEPT_AT_HEADER = 'X-Offline-Kept-At';
const ORG_HEADER = 'X-Offline-Org';
const STATIC_URL = /\/_next\/static\/[\w./~%-]+\.(?:js|css|woff2)(?:\?dpl=[\w-]+)?/g;
const MARKER =
  /\sdata-rr-offline-page="([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})"/gi;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const DB_NAME = 'rec-reports-offline';
const DB_VERSION = 1;
const SYNC_TAG = 'rr-offline-sync';
const SYNC_LOCK = 'rr-offline-sync';
const SYNC_BATCH = 20;

const RUN_PAGE =
  /^\/app\/checklists\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** The person's own shifts: the only schedule page that is kept (it names no coworker). */
const MY_SHIFTS = '/app/schedule/mine';
const MY_SHIFTS_FRESH_MS = 30 * 60 * 1000;

/** The only pages kept for offline use. Accidents, incidents and admin pages never match. */
function isCacheablePage(pathname) {
  return (
    pathname === '/app' ||
    pathname === '/app/checklists' ||
    pathname === MY_SHIFTS ||
    RUN_PAGE.test(pathname)
  );
}

/** The pages 'keep-page' may ask for: the checklist list and a checklist run. */
function isChecklistPage(pathname) {
  return pathname === '/app/checklists' || RUN_PAGE.test(pathname);
}

/** A copy this young was kept by the page load that is asking, so it is not fetched twice. */
const PAGE_FRESH_MS = 10 * 1000;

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

/** The header and path checks: a kept page is the page asked for, marked by the server. */
function shouldKeepPage(request, response) {
  if (!response || response.status !== 200 || response.redirected || response.type !== 'basic')
    return false;
  if (response.headers.get('X-Offline-Cache') !== 'page') return false;
  const asked = new URL(request.url);
  const got = new URL(response.url);
  return got.origin === self.location.origin && got.pathname === asked.pathname;
}

/**
 * The owner named by the page's success marker, or null. Exactly one marker must be in the HTML:
 * an error render has none. Text a person typed cannot forge it (React escapes quotes in text
 * and attributes, and the RSC data in the page escapes them as \").
 */
function markerOwner(html) {
  const found = [...String(html).matchAll(MARKER)].map((m) => m[1].toLowerCase());
  return found.length === 1 ? found[0] : null;
}

/** A page is kept under its path and its owner: ?saved=1 and the like share one copy. */
function pageKey(url, owner) {
  return new Request(`${url.origin}${url.pathname}?rr-owner=${encodeURIComponent(owner)}`);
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

/** Deletes every kept page except those of `owner` (null: all of them). The offline page stays. */
async function deletePagesExcept(owner) {
  const cache = await caches.open(PAGE_CACHE);
  for (const key of await cache.keys()) {
    const url = new URL(key.url);
    if (url.pathname === OFFLINE_URL) continue;
    if (owner && url.searchParams.get('rr-owner') === owner) continue;
    await cache.delete(key);
  }
}

/**
 * Raised at every sign-out, before anything else happens. A fetch that started under an earlier
 * number is never kept. In memory on purpose: a worker that is stopped loses its fetches too.
 */
let epoch = 0;

/** What a page load remembers at its start, for keepPage to compare. */
function keepStart() {
  return { epoch, owner: readOwner().catch(() => null) };
}

/** Nobody is signed in on this phone any more: no current owner, no kept pages. */
async function forgetOwner() {
  epoch++;
  await Promise.all([deletePagesExcept(null), forgetOwnerData().catch(() => undefined)]);
}

/** `owner` is signed in (the server said so): their pages stay, any other person's go. */
async function adoptOwner(owner) {
  const start = epoch;
  // A sign-out that began meanwhile wins.
  await writeOwner(owner, null, () => start === epoch).catch(() => undefined);
  await deletePagesExcept(owner);
}

/** The kept copy of this page for the phone's current owner, or null. */
async function keptPage(url) {
  const owner = await readOwner().catch(() => null);
  if (!owner) return null;
  const cached = await caches.match(pageKey(url, owner), { cacheName: PAGE_CACHE });
  return cached && cached.headers.get(OWNER_HEADER) === owner ? cached : null;
}

/** The files a kept page needs to run: they may never have been loaded in this browser. */
async function keepStaticOf(html) {
  const cache = await caches.open(STATIC_CACHE);
  const paths = new Set((html.match(STATIC_URL) || []).filter((p) => !p.includes('..')));
  await Promise.all(
    [...paths].map(async (path) => {
      const file = new Request(new URL(path, self.location.origin).href);
      if (await cache.match(file)) return;
      const response = await fetch(file);
      if (response.ok && response.type === 'basic') await cache.put(file, response);
    }),
  );
}

/**
 * Keeps a page the server just rendered, under the owner its marker names. `start` is keepStart()
 * from before the fetch. A page the person opened (background false) also says who is signed in;
 * a background fetch is kept only when the phone's owner was, and still is, the one it names.
 */
async function keepPage(request, response, start, { background = false, org = '', call = 0 } = {}) {
  const url = new URL(request.url);
  const before = await start.owner;
  if (response && response.status === 404 && !response.redirected && before) {
    // Not theirs any more (a lost permission, a run that is gone): the old copy goes as well.
    if (start.epoch === epoch) await (await caches.open(PAGE_CACHE)).delete(pageKey(url, before));
    return false;
  }
  if (!shouldKeepPage(request, response)) return false;
  const html = await response.text();
  const owner = markerOwner(html);
  if (!owner) return false;
  const current = () => readOwner().catch(() => null);
  if (background) {
    if (before !== owner || (await current()) !== owner || start.epoch !== epoch) return false;
    // An answer older than the copy already kept, or than a drop, is not kept.
    if (call < (callKept.get(url.pathname) || 0)) return false;
    callKept.set(url.pathname, call);
  } else {
    // The server rendered this page for this person's session just now, unless someone signed out
    // or another person was confirmed since the request left (checked inside the transaction).
    const adopted = await writeOwner(
      owner,
      Date.now(),
      (now) => start.epoch === epoch && (now === before || now === owner),
    ).catch(() => false);
    if (!adopted) return false;
    await deletePagesExcept(owner);
  }
  const headers = new Headers(response.headers);
  headers.set(OWNER_HEADER, owner);
  headers.set(KEPT_AT_HEADER, String(Date.now()));
  if (org) headers.set(ORG_HEADER, org);
  const cache = await caches.open(PAGE_CACHE);
  const key = pageKey(url, owner);
  await cache.put(
    key,
    new Response(html, { status: 200, statusText: response.statusText, headers }),
  );
  // A sign-out or a new owner while it was being written: it may have deleted the pages first.
  if (start.epoch !== epoch || (await current()) !== owner) {
    await cache.delete(key);
    return false;
  }
  await keepStaticOf(html).catch(() => undefined);
  return true;
}

async function navigate(event, url) {
  let response;
  const start = keepStart();
  try {
    response = await fetch(event.request);
  } catch {
    // No network: a kept page of the current owner, or the offline page.
    if (url.pathname === '/app/schedule') {
      const mine = new URL(MY_SHIFTS, self.location.origin);
      return (await keptPage(mine)) ? Response.redirect(mine.href, 302) : offlineFallback();
    }
    const cached = isCacheablePage(url.pathname) ? await keptPage(url) : null;
    return cached || offlineFallback();
  }
  if (isCacheablePage(url.pathname)) {
    const copy = response.clone();
    event.waitUntil(keepPage(event.request, copy, start).catch(() => false));
  }
  return response;
}

/** Numbers the background fetches, so that a slow old one never replaces a newer copy. */
let callsAsked = 0;
/** Path to the number of the fetch its kept copy came from. */
const callKept = new Map();

/** Asks for a page by itself. A sign-in redirect is not followed, so it is never kept. */
function backgroundRequest(url) {
  return new Request(url.href, {
    credentials: 'same-origin',
    redirect: 'manual',
    headers: { 'X-Offline-Keep': '1' },
  });
}

/** Fetches the checklist page the current owner has just opened, and keeps it. */
async function keepOpenedPage(path) {
  const url = new URL(path, self.location.origin);
  if (url.origin !== self.location.origin || !isChecklistPage(url.pathname)) return false;
  const call = ++callsAsked;
  const start = keepStart();
  if (!(await start.owner)) return false;
  const kept = await keptPage(url);
  const age = kept ? Date.now() - Number(kept.headers.get(KEPT_AT_HEADER) || 0) : Infinity;
  if (age >= 0 && age < PAGE_FRESH_MS) return false;
  const page = backgroundRequest(new URL(url.pathname, self.location.origin));
  return keepPage(page, await fetch(page), start, { background: true, call });
}

/** Fetches the current owner's own shifts and keeps them, unless the copy is still fresh. */
async function keepMyShifts(org, force) {
  const call = ++callsAsked;
  const start = keepStart();
  if (!(await start.owner)) return false;
  const url = new URL(MY_SHIFTS, self.location.origin);
  const kept = await keptPage(url);
  const age = kept ? Date.now() - Number(kept.headers.get(KEPT_AT_HEADER) || 0) : Infinity;
  const same = kept && kept.headers.get(ORG_HEADER) === org;
  if (!force && same && age >= 0 && age < MY_SHIFTS_FRESH_MS) return false;
  const page = backgroundRequest(url);
  return keepPage(page, await fetch(page), start, { background: true, org, call });
}

/** The person cannot see a schedule here any more: their kept shifts go. */
async function dropMyShifts() {
  callKept.set(MY_SHIFTS, ++callsAsked);
  const cache = await caches.open(PAGE_CACHE);
  for (const key of await cache.keys())
    if (new URL(key.url).pathname === MY_SHIFTS) await cache.delete(key);
}

/** /sign-in and its steps: whoever was signed in is not any more. */
function isSignInPage(pathname) {
  return pathname === '/sign-in' || pathname.startsWith('/sign-in/');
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
  if (request.mode === 'navigate' && isSignInPage(url.pathname)) {
    // The browser loads the sign-in page itself; the worker only forgets the owner.
    event.waitUntil(forgetOwner().catch(() => undefined));
    return;
  }
  // RSC fetches (client-side navigation data) are never kept: only real page loads are, and the
  // whole pages the worker fetches itself ('keep-schedule', 'keep-page').
  if (request.mode === 'navigate' && isAppPage(url.pathname) && !request.headers.get('RSC')) {
    event.respondWith(navigate(event, url));
  }
});

self.addEventListener('message', (event) => {
  const data = event.data;
  if (!data) return;
  if (event.origin && event.origin !== self.location.origin) return;
  if (data.type === 'set-owner') {
    // Sent by OfflineSetup only after GET /api/offline-sync named this owner.
    if (typeof data.owner === 'string' && UUID.test(data.owner))
      event.waitUntil(adoptOwner(data.owner.toLowerCase()).catch(() => undefined));
    return;
  }
  if (data.type === 'signed-out') {
    event.waitUntil(forgetOwner().catch(() => undefined));
    return;
  }
  if (data.type === 'keep-schedule') {
    const org = typeof data.org === 'string' && UUID.test(data.org) ? data.org : '';
    event.waitUntil(keepMyShifts(org, data.force === true).catch(() => false));
    return;
  }
  if (data.type === 'keep-page') {
    if (typeof data.path === 'string')
      event.waitUntil(keepOpenedPage(data.path).catch(() => false));
    return;
  }
  if (data.type === 'drop-schedule') {
    event.waitUntil(dropMyShifts().catch(() => undefined));
    return;
  }
  if (data.type !== 'clear-caches') return;
  epoch++;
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

// The phone's current owner and verified sessions, in the `meta` store (src/lib/offline/store.ts
// and owners.ts use the same keys).

async function readOwner() {
  const db = await openDb();
  try {
    const t = db.transaction(['meta'], 'readonly');
    const meta = await request(t.objectStore('meta').get('owner'));
    return meta && typeof meta.value === 'string' ? meta.value : null;
  } finally {
    db.close();
  }
}

function done(t) {
  return new Promise((resolve, reject) => {
    t.oncomplete = resolve;
    t.onerror = () => reject(t.error);
    t.onabort = () => reject(t.error);
  });
}

/**
 * Records the current owner; with `verifiedAt`, also that their session was confirmed then. With
 * `allow`, only if it says yes to the owner of that moment (one transaction). True when written.
 */
async function writeOwner(owner, verifiedAt, allow) {
  const db = await openDb();
  try {
    const t = db.transaction(['meta'], 'readwrite');
    const meta = t.objectStore('meta');
    if (allow) {
      const now = await request(meta.get('owner'));
      if (!allow(now && typeof now.value === 'string' ? now.value : null)) return false;
    }
    meta.put({ key: 'owner', value: owner });
    if (verifiedAt) {
      meta.put({ key: `seen:${owner}`, value: verifiedAt });
      meta.put({ key: `verified:${owner}`, value: verifiedAt });
    }
    await done(t);
    return true;
  } finally {
    db.close();
  }
}

/** No current owner, no verified session, no kept forms. Queue and drafts stay with their owner. */
async function forgetOwnerData() {
  const db = await openDb();
  try {
    const t = db.transaction(['meta', 'runs'], 'readwrite');
    const meta = t.objectStore('meta');
    const keys = await request(meta.getAllKeys());
    for (const key of keys) {
      if (key === 'owner' || String(key).startsWith('verified:')) meta.delete(key);
    }
    t.objectStore('runs').clear();
    await done(t);
  } finally {
    db.close();
  }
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

// The kinds the queue holds (src/lib/offline/queue-logic.ts QUEUE_KINDS). Anything else is left
// alone: a newer page may know a kind this worker does not.
const QUEUE_KINDS = [
  'checklist',
  'incident',
  'log_entry',
  'headcount',
  'problem_report',
  'reading',
  'lost_item',
];

/** One queued item as /api/offline-sync reads it: the same as syncItem() in queue-logic.ts. */
function syncItem(i) {
  const base = {
    client_submission_id: i.clientSubmissionId,
    org_id: i.orgId,
    answers: i.answers,
  };
  if (i.kind === 'checklist') return { kind: 'checklist', ...base, run_id: i.runId || '' };
  if (i.kind === 'headcount')
    return { kind: 'headcount', ...base, counted_at: new Date(i.savedAt).toISOString() };
  if (i.kind === 'reading' || i.kind === 'lost_item')
    return { kind: i.kind, ...base, saved_at: new Date(i.savedAt).toISOString() };
  return { kind: i.kind, ...base };
}

function bodyFor(owner, batch, sentAt) {
  return { owner, sent_at: new Date(sentAt).toISOString(), items: batch.map(syncItem) };
}

async function sendQueue() {
  const { owner, items } = await readQueue();
  if (!owner) return;
  const waiting = items
    .filter((i) => i.owner === owner && i.status === 'waiting' && QUEUE_KINDS.includes(i.kind))
    .sort((a, b) => a.savedAt - b.savedAt);
  for (let i = 0; i < waiting.length; i += SYNC_BATCH) {
    const batch = waiting.slice(i, i + SYNC_BATCH);
    // A network failure rejects, so the browser retries the sync later.
    const res = await fetch('/api/offline-sync', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(bodyFor(owner, batch, Date.now())),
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
