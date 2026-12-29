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
    network: async (_request?: unknown): Promise<unknown> => {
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
    fetch: (r: unknown) => state.network(r),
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
  sandbox.writeOwner = async (
    owner: string,
    verifiedAt: number | null,
    allow?: (now: string | null) => boolean,
  ) => {
    if (allow && !allow(state.owner)) return false;
    state.owner = owner;
    if (verifiedAt) state.verified.set(owner, verifiedAt);
    return true;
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
    const bodyFor = w.sandbox.bodyFor as (
      owner: string,
      batch: QueueItem[],
      sentAt: number,
    ) => unknown;
    expect(JSON.parse(JSON.stringify(bodyFor(A, all, 5000)))).toEqual(
      JSON.parse(JSON.stringify(syncBody(A, all, 5000))),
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
    const at = Date.parse((sent[0] as { sent_at: string }).sent_at);
    expect(Math.abs(Date.now() - at)).toBeLessThan(5000);
    expect(sent).toEqual([JSON.parse(JSON.stringify(syncBody(A, all, at)))]);
  });
});

describe("the person's own shifts (Phase 14)", () => {
  const MINE = '/app/schedule/mine';
  const ORG_1 = '66666666-6666-4666-8666-666666666666';
  const ORG_2 = '77777777-7777-4777-8777-777777777777';
  const keep = (org = ORG_1, force = false) => w.message({ type: 'keep-schedule', org, force });
  const offline = async () => {
    throw new TypeError('Failed to fetch');
  };
  let pages: Request[] = [];
  const answer = (html: string, extra: Partial<FakeResponseInit> = {}) => {
    w.state.network = async (r) => {
      const request = r as Request;
      if (!request.url.endsWith(MINE)) return fakeResponse({ path: '/file.js', html: '' });
      pages.push(request);
      return fakeResponse({ path: MINE, html, ...extra });
    };
  };
  beforeEach(async () => {
    pages = [];
    await w.message({ type: 'set-owner', owner: A });
  });

  it("'keep-schedule' keeps the page, and not again within 30 minutes", async () => {
    answer(page(A, '<p>Monday</p>'));
    await keep();
    expect(w.kept()).toEqual([`${ORIGIN}${MINE}?rr-owner=${A}`]);
    await keep();
    expect(pages).toHaveLength(1);
    // It says that it runs by itself, so an idle admin session is not kept alive (src/proxy.ts).
    expect(pages[0]?.headers.get('X-Offline-Keep')).toBe('1');
    // A background copy is not a confirmed session.
    expect(w.state.verified.size).toBe(0);
  });

  it('fetches again for another organization, and when the schedule was just shown', async () => {
    answer(page(A));
    await keep();
    await keep(ORG_2);
    await keep(ORG_2);
    await keep(ORG_2, true);
    expect(pages).toHaveLength(3);
  });

  it('answers for /app/schedule offline, only to its owner', async () => {
    answer(page(A, '<p>Monday</p>'));
    await keep();
    w.state.network = offline;
    const schedule = (await w.navigate('/app/schedule')) as unknown as Response;
    expect([schedule.status, schedule.headers.get('location')]).toEqual([302, ORIGIN + MINE]);
    expect(await (await w.navigate(MINE))?.text()).toContain('Monday');
    expect(await (await w.navigate('/app/schedule/team'))?.text()).toContain('You are offline');
    w.state.owner = B;
    expect(await (await w.navigate(MINE))?.text()).toContain('You are offline');
    expect(await (await w.navigate('/app/schedule'))?.text()).toContain('You are offline');
  });

  it('keeps nothing when the session has ended or the page failed', async () => {
    answer('', { status: 0, type: 'opaqueredirect' });
    await keep();
    answer(page(null, '<p role="alert">Something went wrong.</p>'));
    await keep();
    expect(w.kept()).toEqual([]);
  });

  it('fetches nothing when nobody is signed in, and drops the copy once access is gone', async () => {
    answer(page(A));
    await keep();
    answer('not found', { status: 404 });
    await keep(ORG_1, true);
    expect(w.kept()).toEqual([]);
    await w.message({ type: 'signed-out' });
    pages = [];
    await keep();
    expect(pages).toEqual([]);
  });

  it('a slow old answer never replaces a newer copy, and a lost schedule drops it', async () => {
    let arrive = () => {};
    const gate = new Promise<void>((resolve) => (arrive = resolve));
    w.state.network = async () => {
      await gate;
      return fakeResponse({ path: MINE, html: page(A, '<p>old</p>') });
    };
    const slow = keep();
    // Let the slow one leave before the network changes.
    await new Promise((resolve) => setTimeout(resolve, 5));
    answer(page(A, '<p>new</p>'));
    await keep(ORG_1, true);
    arrive();
    await slow;
    w.state.network = offline;
    expect(await (await w.navigate(MINE))?.text()).toContain('new');
    await w.message({ type: 'drop-schedule' });
    expect(w.kept()).toEqual([]);
  });

  it('keeps the files the page needs, and nothing else it names', async () => {
    const files: string[] = [];
    answer(
      page(
        A,
        '<script src="/_next/static/chunks/a.js?dpl=dpl_1"></script>' +
          '<script>push("2:\\"/_next/static/chunks/b.js\\"")</script><a href="/app/x.js"></a>',
      ),
    );
    const network = w.state.network;
    w.state.network = async (r) => {
      files.push((r as Request).url.slice(ORIGIN.length));
      return network(r);
    };
    await keep();
    expect(files.sort()).toEqual([
      '/_next/static/chunks/a.js?dpl=dpl_1',
      '/_next/static/chunks/b.js',
      MINE,
    ]);
  });

  it('online, /app/schedule itself is never kept', async () => {
    online({ html: page(A) }, '/app/schedule');
    await w.navigate('/app/schedule');
    expect(w.kept()).toEqual([]);
  });
});

describe('a checklist opened with a tap inside the app', () => {
  const LIST = '/app/checklists';
  const open = (path: unknown) => w.message({ type: 'keep-page', path });
  let asked: Request[] = [];
  const answer = (html: string, extra: Partial<FakeResponseInit> = {}) => {
    w.state.network = async (r) => {
      const request = r as Request;
      asked.push(request);
      return fakeResponse({ path: new URL(request.url).pathname, html, ...extra });
    };
  };
  const goOffline = () => {
    w.state.network = async () => {
      throw new TypeError('Failed to fetch');
    };
  };
  beforeEach(async () => {
    asked = [];
    await w.message({ type: 'set-owner', owner: A });
  });

  it("'keep-page' keeps the run and the list, so both open with no signal", async () => {
    answer(page(A, '<p>Gym opening</p>'));
    await open(LIST);
    await open(RUN_PATH);
    expect(asked.map((r) => r.headers.get('X-Offline-Keep'))).toEqual(['1', '1']);
    expect(w.state.verified.size).toBe(0);
    goOffline();
    expect(await (await w.navigate(LIST))?.text()).toContain('Gym opening');
    expect(await (await w.navigate(RUN_PATH))?.text()).toContain('Gym opening');
    w.state.owner = B;
    expect(await (await w.navigate(RUN_PATH))?.text()).toContain('You are offline');
  });

  it('works after the shifts were kept, whatever order the fetches had', async () => {
    answer(page(A));
    await w.message({ type: 'keep-schedule', org: '', force: true });
    await w.message({ type: 'drop-schedule' });
    await open(RUN_PATH);
    expect(w.kept()).toEqual([`${ORIGIN}${RUN_PATH}?rr-owner=${A}`]);
  });

  it('does not fetch again what a page load has just kept', async () => {
    online({ html: page(A) });
    await w.navigate(RUN_PATH);
    answer(page(A));
    await open(RUN_PATH);
    expect(asked).toEqual([]);
  });

  it('fetches no other page, whatever the message says', async () => {
    answer(page(A));
    for (const path of [
      '/app',
      '/app/admin/people',
      '/app/accidents/new',
      '/app/incidents/new',
      `${RUN_PATH}/x`,
      'https://other.example/app/checklists',
      '//other.example/app/checklists',
      null,
      7,
    ])
      await open(path);
    expect(asked).toEqual([]);
    expect(w.kept()).toEqual([]);
  });

  it('keeps nothing for nobody, another person, or an ended session', async () => {
    answer(page(B));
    await open(RUN_PATH);
    answer('', { status: 0, type: 'opaqueredirect' });
    await open(RUN_PATH);
    expect(w.kept()).toEqual([]);
    expect(w.state.owner).toBe(A);
    await w.message({ type: 'signed-out' });
    asked = [];
    answer(page(A));
    await open(RUN_PATH);
    expect(asked).toEqual([]);
  });
});

describe('a slow answer that arrives after a sign-out or a new sign-in', () => {
  const MINE = '/app/schedule/mine';
  const org = '66666666-6666-4666-8666-666666666666';
  /** A page for A that arrives only when `arrive` is called. */
  const slow = (path: string) => {
    let arrive = () => {};
    const gate = new Promise<void>((resolve) => (arrive = resolve));
    w.state.network = async (r) => {
      if (!(r as Request).url.endsWith(path)) return fakeResponse({ path: '/f.js', html: '' });
      await gate;
      return fakeResponse({ path, html: page(A, '<p>Monday</p>') });
    };
    return () => arrive();
  };
  const starts: [string, string, () => Promise<unknown>][] = [
    ['the background fetch', MINE, () => w.message({ type: 'keep-schedule', org, force: true })],
    ['a page load', RUN_PATH, () => w.navigate(RUN_PATH)],
  ];

  for (const [name, path, start] of starts) {
    it(`${name}: nothing is kept and nobody becomes the owner after a sign-out`, async () => {
      for (const type of ['signed-out', 'clear-caches']) {
        w = setup();
        await w.message({ type: 'set-owner', owner: A });
        const arrive = slow(path);
        const running = start();
        await w.message({ type });
        if (type === 'clear-caches') w.state.owner = null;
        arrive();
        await running;
        expect(w.kept()).toEqual([]);
        expect(w.state.owner).toBeNull();
        expect(w.state.verified.size).toBe(0);
      }
    });

    it(`${name}: another person who signed in meanwhile stays the owner`, async () => {
      for (const signOut of [true, false]) {
        w = setup();
        await w.message({ type: 'set-owner', owner: A });
        const arrive = slow(path);
        const running = start();
        if (signOut) await w.message({ type: 'signed-out' });
        await w.message({ type: 'set-owner', owner: B });
        arrive();
        await running;
        expect(w.kept()).toEqual([]);
        expect(w.state.owner).toBe(B);
        expect(w.state.verified.has(A)).toBe(false);
      }
    });
  }

  it('a session check that overlaps a sign-out does not bring the owner back', async () => {
    await w.message({ type: 'set-owner', owner: A });
    const store = w.sandbox.writeOwner as (...args: unknown[]) => Promise<boolean>;
    // The owner store answers slowly; the sign-out starts and ends meanwhile.
    w.sandbox.writeOwner = async (...args: unknown[]) => {
      await new Promise((resolve) => setTimeout(resolve, 10));
      return store(...args);
    };
    await Promise.all([
      w.message({ type: 'set-owner', owner: A }),
      w.message({ type: 'signed-out' }),
    ]);
    expect(w.state.owner).toBeNull();
  });

  it("a page load still names a new owner when the last person's session just ended", async () => {
    await w.message({ type: 'set-owner', owner: B });
    online({ html: page(A) });
    await w.navigate(RUN_PATH);
    expect(w.state.owner).toBe(A);
    expect(w.kept()).toHaveLength(1);
  });
});
