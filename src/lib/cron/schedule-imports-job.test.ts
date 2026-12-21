// The schedule imports cron job, through the real route handler: one call to import_sources_due,
// each due source synced with the service role (start, secret, apply, or fail), counts only in
// the answer, and the failure alert handler in the drain registry.
import { beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('server-only', () => ({}));
vi.mock('@/lib/supabase/server', () => ({ createClient: vi.fn() }));

const FEED_URL =
  'https://calendar.example.com/private/abcdef0123456789/basic.ics?token=s3cr3t-token';
const SOURCE = '11111111-1111-4111-8111-111111111111';
const SPACE = '22222222-2222-4222-8222-222222222222';
const RUN = '33333333-3333-4333-8333-333333333333';

type Call = { name: string; args: Record<string, unknown> };
const calls: Call[] = [];
let results: Record<string, { data: unknown; error: { code: string } | null }> = {};
let feedText = '';
let feedError: unknown = null;
const logged: unknown[][] = [];

vi.mock('@/lib/supabase/admin', () => ({
  createAdminClient: () => ({
    rpc: async (name: string, args: Record<string, unknown> = {}) => {
      calls.push({ name, args });
      return results[name] ?? { data: null, error: null };
    },
    from: () => {
      throw new Error('the schedule import job must not read or write tables');
    },
  }),
}));
vi.mock('@/lib/net/pinned-fetch', () => ({
  pinnedFetchBlockedByProxy: () => false,
  pinnedFetch: async () => {
    if (feedError) throw feedError;
    return {
      body: new TextEncoder().encode(feedText),
      bytes: feedText.length,
      redirects: 0,
      headers: {},
    };
  },
}));

import { GET, maxDuration } from '@/app/api/cron/schedule-imports/route';
import { FetchError } from '@/lib/net/pinned-fetch-core';
import { buildHandlerRegistry } from '@/domains/workflows';
import { createMaintenanceHandlers } from '@/domains/maintenance';
import { createImportHandlers } from '@/domains/schedule-imports';
import { IMPORT_SYNC_LIMIT, MAX_DURATION_SECONDS } from './budget';
import { InMemoryDb } from './testing/in-memory-db';

const SECRET = 'a-long-random-test-secret-value-0123456789';
const request = (authorization?: string) =>
  new Request('http://localhost/api/cron/schedule-imports', {
    headers: authorization === undefined ? {} : { authorization },
  });

const started = {
  status: 'started',
  run_id: RUN,
  config: {
    source_id: SOURCE,
    location_id: '44444444-4444-4444-8444-444444444444',
    provider: 'ical_feed',
    timezone: 'America/New_York',
    window_past_days: 7,
    window_future_days: 180,
    default_space_id: SPACE,
    default_kind: 'other',
    daysmart_company: null,
    place_rules: [],
    kind_rules: [],
  },
};

function ics(): string {
  const start = new Date(Date.now() + 3 * 86_400_000);
  const stamp = (d: Date) =>
    d
      .toISOString()
      .replace(/[-:]/g, '')
      .replace(/\.\d{3}/, '');
  return [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'BEGIN:VEVENT',
    'UID:a@test',
    `DTSTART:${stamp(start)}`,
    `DTEND:${stamp(new Date(start.getTime() + 3_600_000))}`,
    'SUMMARY:Adult Game',
    'END:VEVENT',
    'END:VCALENDAR',
  ].join('\r\n');
}

beforeEach(() => {
  calls.length = 0;
  logged.length = 0;
  results = {};
  feedText = ics();
  feedError = null;
  process.env.CRON_SECRET = SECRET;
  vi.spyOn(console, 'log').mockImplementation((...a) => void logged.push(a));
  vi.spyOn(console, 'error').mockImplementation((...a) => void logged.push(a));
});

describe('/api/cron/schedule-imports', () => {
  it('answers 401 and touches nothing without the secret', async () => {
    for (const header of [undefined, 'Bearer wrong', 'Bearer ']) {
      expect((await GET(request(header))).status).toBe(401);
    }
    expect(calls).toHaveLength(0);
  });

  it('keeps the route budget and a limit the database accepts', () => {
    expect(maxDuration).toBe(MAX_DURATION_SECONDS);
    expect(IMPORT_SYNC_LIMIT).toBe(20);
  });

  it('asks for the due sources (at most 20) and, with none due, does nothing else', async () => {
    results = { import_sources_due: { data: [], error: null } };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(200);
    expect(res.headers.get('cache-control')).toContain('no-store');
    expect(await res.json()).toMatchObject({
      ok: true,
      job: 'schedule-imports',
      due: 0,
      synced: 0,
      failed: 0,
    });
    expect(calls).toEqual([{ name: 'import_sources_due', args: { p_limit: 20 } }]);
  });

  it('syncs a due source: start, secret, apply; the link goes to the fetch only', async () => {
    results = {
      import_sources_due: { data: [SOURCE], error: null },
      start_import_run: { data: started, error: null },
      import_run_secret: { data: { feed_url: FEED_URL }, error: null },
      apply_import_run: {
        data: {
          status: 'ok',
          run_id: RUN,
          events_seen: 1,
          inserted: 1,
          updated: 0,
          removed: 0,
          skipped: 0,
          clashes: 0,
        },
        error: null,
      },
    };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(200);
    const body = await res.json();
    expect(body).toMatchObject({ ok: true, due: 1, synced: 1, failed: 0 });
    expect(calls.map((c) => c.name)).toEqual([
      'import_sources_due',
      'start_import_run',
      'import_run_secret',
      'apply_import_run',
    ]);
    expect(calls[1]?.args).toEqual({ p_source_id: SOURCE, p_trigger: 'cron' });
    const apply = calls[3]?.args as Record<string, unknown>;
    expect(apply.p_run_id).toBe(RUN);
    expect(apply.p_complete).toBe(true);
    expect(apply.p_events).toEqual([
      expect.objectContaining({
        uid: 'a@test',
        title: 'Adult Game',
        space_id: SPACE,
        kind: 'other',
      }),
    ]);
    // Nothing the job answers or logs holds the link.
    expect(JSON.stringify(body)).not.toContain('calendar.example.com');
    expect(JSON.stringify(logged)).not.toContain('calendar.example.com');
    expect(JSON.stringify(logged)).not.toContain('s3cr3t-token');
  });

  it('a feed that cannot be read fails that run with plain words, never the link', async () => {
    feedError = new FetchError('dns_failed', `could not resolve ${FEED_URL}`);
    results = {
      import_sources_due: { data: [SOURCE], error: null },
      start_import_run: { data: started, error: null },
      import_run_secret: { data: { feed_url: FEED_URL }, error: null },
    };
    const res = await GET(request(`Bearer ${SECRET}`));
    const body = await res.json();
    expect(res.status).toBe(200);
    expect(body).toMatchObject({ due: 1, synced: 0, failed: 1 });
    const fail = calls.find((c) => c.name === 'fail_import_run');
    expect(fail?.args.p_run_id).toBe(RUN);
    expect(String(fail?.args.p_error)).toMatch(/could not be reached/);
    expect(String(fail?.args.p_error)).not.toContain('calendar.example.com');
    expect(calls.some((c) => c.name === 'apply_import_run')).toBe(false);
    expect(JSON.stringify(logged)).not.toContain('calendar.example.com');
  });

  it('a source another sync holds is skipped, not failed', async () => {
    results = {
      import_sources_due: { data: [SOURCE], error: null },
      start_import_run: { data: { status: 'locked', retry_after_seconds: 30 }, error: null },
    };
    const body = await (await GET(request(`Bearer ${SECRET}`))).json();
    expect(body).toMatchObject({ due: 1, synced: 0, failed: 0, skippedBusy: 1 });
    expect(calls.map((c) => c.name)).toEqual(['import_sources_due', 'start_import_run']);
  });

  it('answers 500 with an error class only when the due list fails', async () => {
    results = {
      import_sources_due: { data: null, error: { code: '57014' } },
    };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(500);
    expect(JSON.stringify(await res.json())).toContain('code_57014');
  });
});

describe('schedule import events in the handler registry', () => {
  it('runs the alert handler for schedule_import.failed, beside the maintenance handlers', () => {
    const db = new InMemoryDb();
    const registry = buildHandlerRegistry({
      workflows: db,
      tasks: db,
      notifier: db,
      external: [
        ...createMaintenanceHandlers({
          maintenance: {
            createFromChecklist: async () => null,
            requestRecipients: async () => [],
            request: async () => null,
            workOrderRecipients: async () => [],
            workOrder: async () => null,
            openPreventive: async () => 0,
            openMissedChecklist: async () => 0,
          },
          notifier: db,
        }),
        ...createImportHandlers({
          imports: { recipients: async () => [], place: async () => null },
          notifier: db,
        }),
      ],
    });
    const names = (type: string) => (registry.get(type) ?? []).map((h) => h.name);
    expect(names('schedule_import.failed')).toEqual(['notify_schedule_import_failed']);
    expect(names('work_order.assigned')).toEqual(['notify_work_order_assigned']);
  });
});
