// The service worker's keep and serve rules (public/sw.js), run in a sandbox with a stand-in
// Cache Storage, network and owner store. What it proves: a page is kept only with the header and
// exactly one success marker; it is kept under its owner and served only to the phone's current
// owner, only when the network fails; /sign-in and 'signed-out' forget the owner and the pages;
// a new owner removes the other person's pages.
import { beforeEach, describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { createContext, runInContext } from 'node:vm';
import { QUEUE_KINDS, syncBody, type QueueItem } from './queue-logic';

const A = '11111111-1111-4111-8111-111111111111';
const B = '22222222-2222-4222-8222-222222222222';
const ORIGIN = 'https://rec.example';
const RUN_PATH = '/app/checklists/33333333-3333-4333-8333-333333333333';

const source = readFileSync(join(__dirname, '../../../public/sw.js'), 'utf8');

type Listener = (event: unknown) => void;

function page(owner: string | null, extra = '') {
  const marker = owner ? `<div hidden="" data-rr-offline-page="${owner}"></div>` : '';
  return `<!doctype html><html><body>${marker}${extra}<p>Opening check</p></body></html>`;
}

type FakeResponseInit = {
  html: string;
  path: string;
  status?: number;
  type?: string;
  redirected?: boolean;
  headers?: Record<string, string>;
};

function fakeResponse(init: FakeResponseInit) {
  const make = (): Record<string, unknown> => ({
    status: init.status ?? 200,
    ok: (init.status ?? 200) < 300,
    statusText: 'OK',
    type: init.type ?? 'basic',
    redirected: init.redirected ?? false,
    url: `${ORIGIN}${init.path}`,
    headers: new Headers(init.headers ?? { 'X-Offline-Cache': 'page' }),
    text: async () => init.html,
    clone: () => make(),
  });
  return make();
}

function setup() {
  const stores = new Map<string, Map<string, Response>>();
  const open = async (name: string) => {
    if (!stores.has(name)) stores.set(name, new Map());
    const m = stores.get(name) as Map<string, Response>;
    const keyOf = (r: Request | string) =>
      typeof r === 'string' ? new URL(r, ORIGIN).href : r.url;
    return {
      match: async (r: Request | string) => m.get(keyOf(r))?.clone(),
      put: async (r: Request | string, res: Response) => void m.set(keyOf(r), res),
      add: async (r: Request | string) =>
        void m.set(keyOf(r), new Response('<p>offline page</p>', { status: 200 })),
      delete: async (r: Request | string) => m.delete(keyOf(r)),
      keys: async () => [...m.keys()].map((u) => new Request(u)),
    };
  };
  const caches = {
    open,
    match: async (r: Request | string, opts?: { cacheName?: string }) =>
      (await open(opts?.cacheName ?? 'rr-pages-v1')).match(r),
    keys: async () => [...stores.keys()],
    delete: async (name: string) => stores.delete(name),
  };
  const state = {
    owner: null as string | null,
    verified: new Map<string, number | null>(),
    forgotten: 0,
    network: async (): Promise<unknown> => {
      throw new TypeError('Failed to fetch');
    },
  };
  const listeners = new Map<string, Listener>();
  const sandbox: Record<string, unknown> = {
    self: {
      addEventListener: (type: string, fn: Listener) => listeners.set(type, fn),
      location: { origin: ORIGIN },
      clients: { matchAll: async () => [], claim: async () => undefined },
    },
    caches,
    fetch: () => state.network(),
    Request,
    Response,
    Headers,
    URL,
    console,
    setTimeout,
    clearTimeout,
  };
  createContext(sandbox);
  runInContext(source, sandbox);
  // The owner store lives in IndexedDB; the sandbox replaces its three functions.
  sandbox.readOwner = async () => state.owner;
  sandbox.writeOwner = async (owner: string, verifiedAt: number | null) => {
    state.owner = owner;
    if (verifiedAt) state.verified.set(owner, verifiedAt);
  };
  sandbox.forgetOwnerData = async () => {
    state.owner = null;
    state.verified.clear();
    state.forgotten++;
  };

  async function navigate(path: string) {
    let responded: Promise<unknown> | null = null;
    const waits: Promise<unknown>[] = [];
    const request = {
      method: 'GET',
      mode: 'navigate',
      url: `${ORIGIN}${path}`,
      headers: new Headers(),
    };
    (listeners.get('fetch') as Listener)({
      request,
      respondWith: (p: Promise<unknown>) => (responded = p),
      waitUntil: (p: Promise<unknown>) => waits.push(p),
    });
    const response = responded ? await responded : null;
    await Promise.all(waits);
    return response as { text(): Promise<string>; status: number } | null;
  }

  async function message(data: unknown) {
    const waits: Promise<unknown>[] = [];
    (listeners.get('message') as Listener)({
      data,
      origin: ORIGIN,
      ports: [],
      waitUntil: (p: Promise<unknown>) => waits.push(p),
    });
    await Promise.all(waits);
  }

  const kept = () =>
    [...(stores.get('rr-pages-v1')?.keys() ?? [])].filter((u) => !u.endsWith('/offline'));

  return { state, navigate, message, kept, sandbox };
}

let w: ReturnType<typeof setup>;
beforeEach(() => {
  w = setup();
});

function online(init: Omit<FakeResponseInit, 'path'> & { path?: string }, path = RUN_PATH) {
  w.state.network = async () => fakeResponse({ path, ...init });
}

describe('which pages the worker keeps', () => {
  it('keeps a marked page under its owner and records that owner as verified', async () => {
    online({ html: page(A) });
    await w.navigate(RUN_PATH);
    expect(w.kept()).toEqual([`${ORIGIN}${RUN_PATH}?rr-owner=${A}`]);
    expect(w.state.owner).toBe(A);
    expect(w.state.verified.get(A)).toBeTypeOf('number');
  });

  it('keeps nothing without the success marker (an error render), or with two', async () => {
    online({ html: page(null, '<p role="alert">Something went wrong.</p>') });
    await w.navigate(RUN_PATH);
    online({ html: page(A, `<div hidden="" data-rr-offline-page="${B}"></div>`) });
    await w.navigate(RUN_PATH);
    expect(w.kept()).toEqual([]);
    expect(w.state.owner).toBeNull();
  });

  it('keeps nothing without the header, on an error status, a redirect or another path', async () => {
    online({ html: page(A), headers: {} });
    await w.navigate(RUN_PATH);
    online({ html: page(A), status: 500 });
    await w.navigate(RUN_PATH);
    online({ html: page(A), type: 'opaqueredirect' });
    await w.navigate(RUN_PATH);
    online({ html: page(A), redirected: true });
    await w.navigate(RUN_PATH);
    online({ html: page(A) }, '/app/incidents/new');
    await w.navigate('/app/incidents/new');
    online({ html: page(A) }, '/sign-in');
    await w.navigate(RUN_PATH);
    expect(w.kept()).toEqual([]);
  });

  it('cannot be fooled by a marker typed into the page or carried in RSC data', () => {
    const markerOwner = w.sandbox.markerOwner as (html: string) => string | null;
    expect(markerOwner(page(A))).toBe(A);
    expect(markerOwner(`<p>data-rr-offline-page=&quot;${A}&quot;</p>`)).toBeNull();
    expect(
      markerOwner(`<script>push("\\"data-rr-offline-page\\":\\"${A}\\"")</script>`),
    ).toBeNull();
    expect(
      markerOwner(`${page(A)}<script>push("{\\"data-rr-offline-page\\":\\"${A}\\"}")</script>`),
    ).toBe(A);
  });
});

describe('which pages the worker serves', () => {
  beforeEach(async () => {
    online({ html: page(A) });
    await w.navigate(RUN_PATH);
  });

  it('serves the kept page offline to its owner', async () => {
    w.state.network = async () => {
      throw new TypeError('Failed to fetch');
    };
    const res = await w.navigate(RUN_PATH);
    expect(await res?.text()).toContain(`data-rr-offline-page="${A}"`);
  });

  it('never serves it to another current owner, or to nobody', async () => {
    w.state.network = async () => {
      throw new TypeError('Failed to fetch');
    };
    w.state.owner = B;
    expect(await (await w.navigate(RUN_PATH))?.text()).not.toContain('data-rr-offline-page');
    w.state.owner = null;
    expect(await (await w.navigate(RUN_PATH))?.text()).not.toContain('data-rr-offline-page');
  });

  it('online, always answers with the network, however slow', async () => {
    w.state.network = () =>
      new Promise((resolve) =>
        setTimeout(
          () => resolve(fakeResponse({ path: RUN_PATH, html: page(A, '<p>fresh</p>') })),
          30,
        ),
      );
    expect(await (await w.navigate(RUN_PATH))?.text()).toContain('fresh');
  });

  it('a navigation to /sign-in forgets the owner and deletes every kept page', async () => {
    await w.navigate('/sign-in?reason=idle');
    expect(w.kept()).toEqual([]);
    expect(w.state.owner).toBeNull();
    expect(w.state.forgotten).toBe(1);
  });

  it("'signed-out' does the same; 'set-owner' for someone else deletes only the pages", async () => {
    await w.message({ type: 'set-owner', owner: B });
    expect(w.kept()).toEqual([]);
    expect(w.state.owner).toBe(B);
    expect(w.state.forgotten).toBe(0);
    online({ html: page(B) });
    await w.navigate(RUN_PATH);
    await w.message({ type: 'signed-out' });
    expect(w.kept()).toEqual([]);
    expect(w.state.owner).toBeNull();
  });

  it("'set-owner' for the same person keeps their pages and ignores a bad id", async () => {
    await w.message({ type: 'set-owner', owner: A });
    await w.message({ type: 'set-owner', owner: 'not-an-id' });
    expect(w.kept()).toHaveLength(1);
    expect(w.state.owner).toBe(A);
  });
});

describe('Background Sync sends what the page sends (Phase 14 kinds)', () => {
  const ORG = '44444444-4444-4444-8444-444444444444';
  const RUN = '55555555-5555-4555-8555-555555555555';
  const queued = (id: string, kind: QueueItem['kind'], extra: Partial<QueueItem> = {}) =>
    ({
      clientSubmissionId: id,
      owner: A,
      orgId: ORG,
      kind,
      runId: kind === 'checklist' ? RUN : null,
      label: 'x',
      answers: [['location_id', ORG]],
      savedAt: Date.parse('2026-12-20T10:00:00.000Z') + id.length,
      status: 'waiting',
      message: null,
      ...extra,
    }) as QueueItem;
  const all = QUEUE_KINDS.map((kind, n) => queued(`id-${'x'.repeat(n)}`, kind));

  it('bodyFor matches syncBody for every kind', () => {
    const bodyFor = w.sandbox.bodyFor as (owner: string, batch: QueueItem[]) => unknown;
    expect(JSON.parse(JSON.stringify(bodyFor(A, all)))).toEqual(
      JSON.parse(JSON.stringify(syncBody(A, all))),
    );
  });

  it("sends only the current owner's waiting items of a known kind", async () => {
    const sent: unknown[] = [];
    w.sandbox.readQueue = async () => ({
      owner: A,
      items: [
        ...all,
        queued('other', 'log_entry', { owner: B }),
        queued('refused', 'headcount', { status: 'refused' }),
        queued('unknown', 'accident' as QueueItem['kind']),
      ],
    });
    w.sandbox.writeResults = async () => undefined;
    w.sandbox.fetch = async (_url: string, init: { body: string }) => {
      sent.push(JSON.parse(init.body));
      return { ok: true, json: async () => ({ results: [] }) };
    };
    await (w.sandbox.sendQueue as () => Promise<void>)();
    expect(sent).toEqual([JSON.parse(JSON.stringify(syncBody(A, all)))]);
  });
});

describe("the person's own shifts (Phase 14)", () => {
  const MINE = '/app/schedule/mine';
  const offline = async () => {
    throw new TypeError('Failed to fetch');
  };
  let fetches = 0;
  const answer = (html: string, extra: Partial<FakeResponseInit> = {}) => {
    w.state.network = async () => {
      fetches++;
      return fakeResponse({ path: MINE, html, ...extra });
    };
  };
  beforeEach(() => {
    fetches = 0;
  });

  it("'keep-schedule' keeps the page in the background, and not again within 30 minutes", async () => {
    answer(page(A, '<p>Monday</p>'));
    await w.message({ type: 'set-owner', owner: A });
    await w.message({ type: 'keep-schedule' });
    expect(w.kept()).toEqual([`${ORIGIN}${MINE}?rr-owner=${A}`]);
    await w.message({ type: 'keep-schedule' });
    expect(fetches).toBe(1);
  });

  it('answers for /app/schedule offline, only to its owner', async () => {
    answer(page(A, '<p>Monday</p>'));
    await w.message({ type: 'set-owner', owner: A });
    await w.message({ type: 'keep-schedule' });
    w.state.network = offline;
    expect(await (await w.navigate('/app/schedule'))?.text()).toContain('Monday');
    expect(await (await w.navigate(MINE))?.text()).toContain('Monday');
    expect(await (await w.navigate('/app/schedule/team'))?.text()).not.toContain('Monday');
    w.state.owner = B;
    expect(await (await w.navigate('/app/schedule'))?.text()).not.toContain('Monday');
  });

  it('keeps nothing when the session has ended or the page failed', async () => {
    answer('', { status: 0, type: 'opaqueredirect' });
    await w.message({ type: 'keep-schedule' });
    answer(page(null, '<p role="alert">Something went wrong.</p>'));
    await w.message({ type: 'keep-schedule' });
    expect(w.kept()).toEqual([]);
  });

  it('online, /app/schedule itself is never kept', async () => {
    online({ html: page(A) }, '/app/schedule');
    await w.navigate('/app/schedule');
    expect(w.kept()).toEqual([]);
  });
});
