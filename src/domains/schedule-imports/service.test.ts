import { beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('server-only', () => ({}));

type RpcCall = { name: string; args: Record<string, unknown> };
const calls: RpcCall[] = [];
const filters: [string, unknown][] = [];
let rpcResults: Record<string, { data: unknown; error: unknown }> = {};
let rows: unknown[] = [];

vi.mock('@/lib/supabase/server', () => ({
  createClient: async () => ({
    rpc: async (name: string, args: Record<string, unknown>) => {
      calls.push({ name, args });
      return rpcResults[name] ?? { data: null, error: null };
    },
    from: (table: string) => ({
      select: (columns: string) => {
        filters.push(['from', [table, columns]]);
        const chain: Record<string, unknown> = {};
        for (const m of ['eq', 'neq', 'is', 'in', 'order', 'limit']) {
          chain[m] = (...a: unknown[]) => {
            filters.push([m, a]);
            return chain;
          };
        }
        chain.range = async () => ({ data: rows, error: null });
        chain.maybeSingle = async () => ({ data: rows[0] ?? null, error: null });
        // `listRuns` awaits the chain itself after `.limit()`.
        chain.then = (resolve: (v: unknown) => void) => resolve({ data: rows, error: null });
        return chain;
      },
    }),
  }),
}));

const syncCalls: { source: string; trigger: string; opts: unknown }[] = [];
const OK_OUTCOME = {
  status: 'ok',
  runId: 'r',
  counts: {},
  complete: true,
  warnings: [],
  message: 'Synced.',
};
let syncResult: unknown = { ok: true, data: OK_OUTCOME };
vi.mock('./sync-admin', () => ({
  syncAsPerson: async (source: string, trigger: string, opts: unknown) => {
    syncCalls.push({ source, trigger, opts });
    return syncResult;
  },
}));
const fetched: string[] = [];
let feedText = '';
vi.mock('./sync', () => ({
  fetchFeedText: async (url: string) => {
    fetched.push(url);
    return feedText;
  },
}));

import {
  confirmRemoval,
  deleteKindRule,
  deletePlaceRule,
  getSource,
  importScheduleStatus,
  listKindRules,
  listPlaceRules,
  listRuns,
  listSources,
  placeSuggestions,
  saveKindRule,
  savePlaceRule,
  saveSource,
  setDaysmartKeys,
  setFeedLink,
  setSourceStatus,
  syncNow,
  testFeed,
  uploadFile,
  type RunRow,
} from './service';

const ID = '11111111-1111-4111-8111-111111111111';
const ID2 = '22222222-2222-4222-8222-222222222222';
const ORG = '33333333-3333-4333-8333-333333333333';
const LINK = 'https://calendar.example.com/private/abcdef0123/basic.ics?token=zzzz';

beforeEach(() => {
  calls.length = 0;
  filters.length = 0;
  syncCalls.length = 0;
  fetched.length = 0;
  rows = [];
  rpcResults = {};
  syncResult = { ok: true, data: OK_OUTCOME };
  feedText = '';
});

const source = {
  location_id: ID,
  name: ' Town calendar ',
  provider: 'ical_feed' as const,
  default_space_id: ID2,
  default_kind: 'rental' as const,
  window_past_days: 7,
  window_future_days: 180,
};

describe('schedule imports service: writes call the RPC with every argument', () => {
  it('save_import_source trims the name and sends nulls for the rest', async () => {
    rpcResults = { save_import_source: { data: ID2, error: null } };
    expect(await saveSource(source)).toEqual({ ok: true, data: ID2 });
    expect(calls[0]).toEqual({
      name: 'save_import_source',
      args: {
        p_source_id: null,
        p_location_id: ID,
        p_name: 'Town calendar',
        p_provider: 'ical_feed',
        p_default_space_id: ID2,
        p_default_kind: 'rental',
        p_window_past_days: 7,
        p_window_future_days: 180,
        p_daysmart_company: null,
      },
    });
  });

  it('save_import_source for DaySmart sends the company', async () => {
    await saveSource({ ...source, provider: 'daysmart', daysmart_company: ' acme-rink ' });
    expect(calls[0]?.args.p_daysmart_company).toBe('acme-rink');
  });

  it('a bad source never reaches the database', async () => {
    const res = await saveSource({ ...source, name: '   ' });
    expect(res).toEqual({ ok: false, message: 'A name needs 1 to 100 characters' });
    expect(await saveSource({ ...source, provider: 'daysmart' })).toMatchObject({ ok: false });
    expect(await saveSource({ ...source, extra: 1 })).toMatchObject({ ok: false });
    expect(calls).toEqual([]);
  });

  it('the feed link: webcal:// becomes https:// before it is sent', async () => {
    const res = await setFeedLink({
      source_id: ID,
      feed_url: 'webcal://calendar.example.com/private/abcdef0123/basic.ics',
    });
    expect(res).toEqual({ ok: true, data: null });
    expect(calls[0]).toEqual({
      name: 'set_import_source_secret',
      args: {
        p_source_id: ID,
        p_feed_url: 'https://calendar.example.com/private/abcdef0123/basic.ics',
      },
    });
  });

  it('a bad link is refused without echoing it', async () => {
    const res = await setFeedLink({ source_id: ID, feed_url: 'http://calendar.example.com/x.ics' });
    expect(res.ok).toBe(false);
    expect(JSON.stringify(res)).not.toContain('example.com');
    expect(calls).toEqual([]);
  });

  it('DaySmart keys are trimmed and sent as a pair, never a link', async () => {
    await setDaysmartKeys({ source_id: ID, api_key: ' key-123 ', api_secret: ' secret-456 ' });
    expect(calls[0]).toEqual({
      name: 'set_import_source_secret',
      args: { p_source_id: ID, p_api_key: 'key-123', p_api_secret: 'secret-456' },
    });
    expect(await setDaysmartKeys({ source_id: ID, api_key: '', api_secret: 'x' })).toMatchObject({
      ok: false,
    });
  });

  it('the secret result never carries what was sent', async () => {
    const res = await setDaysmartKeys({
      source_id: ID,
      api_key: 'abcdefgh',
      api_secret: 'ijklmnop',
    });
    expect(JSON.stringify(res)).not.toContain('abcdefgh');
  });

  it('status, confirm removal and rules', async () => {
    await setSourceStatus({ source_id: ID, status: 'archived' });
    await confirmRemoval({ source_id: ID, max_removals: 30 });
    rpcResults = {
      save_import_place_rule: { data: ID2, error: null },
      save_import_kind_rule: { data: ID2, error: null },
    };
    await savePlaceRule({
      source_id: ID,
      match_type: 'prefix',
      pattern: ' Rink A ',
      space_id: ID2,
      priority: 5,
    });
    await saveKindRule({
      rule_id: ID2,
      source_id: ID,
      match_type: 'contains',
      pattern: 'game',
      kind: 'game',
      priority: 0,
    });
    await deletePlaceRule({ rule_id: ID });
    await deleteKindRule({ rule_id: ID });
    expect(calls).toEqual([
      { name: 'set_import_source_status', args: { p_source_id: ID, p_status: 'archived' } },
      { name: 'confirm_import_removal', args: { p_source_id: ID, p_max_removals: 30 } },
      {
        name: 'save_import_place_rule',
        args: {
          p_rule_id: null,
          p_source_id: ID,
          p_match_type: 'prefix',
          p_pattern: 'Rink A',
          p_space_id: ID2,
          p_priority: 5,
        },
      },
      {
        name: 'save_import_kind_rule',
        args: {
          p_rule_id: ID2,
          p_source_id: ID,
          p_match_type: 'contains',
          p_pattern: 'game',
          p_kind: 'game',
          p_priority: 0,
        },
      },
      { name: 'delete_import_place_rule', args: { p_rule_id: ID } },
      { name: 'delete_import_kind_rule', args: { p_rule_id: ID } },
    ]);
  });

  it('refuses bad input before the database', async () => {
    expect(await confirmRemoval({ source_id: ID, max_removals: 0 })).toMatchObject({ ok: false });
    expect(await confirmRemoval({ source_id: ID, max_removals: 5001 })).toMatchObject({
      ok: false,
    });
    expect(await setSourceStatus({ source_id: ID, status: 'deleted' })).toMatchObject({
      ok: false,
    });
    expect(
      await savePlaceRule({
        source_id: ID,
        match_type: 'regex',
        pattern: 'x',
        space_id: ID2,
        priority: 0,
      }),
    ).toMatchObject({ ok: false });
    expect(calls).toEqual([]);
  });

  it('a database refusal becomes plain words', async () => {
    rpcResults = {
      set_import_source_status: {
        data: null,
        error: { code: '23514', message: 'x', details: 'too_many_import_sources' },
      },
      confirm_import_removal: { data: null, error: { code: '42501', message: 'not allowed' } },
      save_import_source: { data: null, error: { code: 'PT429', message: 'too many' } },
    };
    expect(await setSourceStatus({ source_id: ID, status: 'active' })).toEqual({
      ok: false,
      message: 'This location already has 10 schedule sources. Archive one first.',
    });
    expect(await confirmRemoval({ source_id: ID, max_removals: 3 })).toEqual({
      ok: false,
      message: 'You are not allowed to do that.',
    });
    expect(await saveSource(source)).toMatchObject({
      ok: false,
      message: expect.stringMatching(/too fast/),
    });
  });
});

describe('schedule imports service: reads', () => {
  it('lists sources with explicit columns, never the lock or the waiver', async () => {
    rows = [{ id: ID }];
    const res = await listSources(ORG, ID);
    expect(res.ok).toBe(true);
    const select = filters.find((f) => f[0] === 'from')?.[1] as [string, string];
    expect(select[0]).toBe('schedule_import_sources');
    expect(select[1]).not.toContain('*');
    expect(select[1]).not.toMatch(/lock|waiver|alerted/);
    expect(select[1]).toContain('secret_masked');
    expect(filters).toContainEqual(['neq', ['status', 'archived']]);
  });

  it('archived sources only when asked', async () => {
    await listSources(ORG, ID, true);
    expect(filters.some((f) => f[0] === 'neq')).toBe(false);
  });

  it('rules, one source and the last runs come through RLS with explicit columns', async () => {
    rows = [{ id: ID }];
    expect((await getSource(ORG, ID)).ok).toBe(true);
    await listPlaceRules(ORG, ID);
    await listKindRules(ORG, ID);
    expect((await listRuns(ORG, ID)).ok).toBe(true);
    const tables = filters.filter((f) => f[0] === 'from').map((f) => (f[1] as string[])[0]);
    expect(tables).toEqual([
      'schedule_import_sources',
      'schedule_import_place_rules',
      'schedule_import_kind_rules',
      'schedule_import_runs',
    ]);
    for (const f of filters.filter((x) => x[0] === 'from')) {
      expect((f[1] as string[])[1]).not.toContain('*');
    }
    expect(filters).toContainEqual(['limit', [10]]);
  });

  it('no read names a secret column or table', async () => {
    await listSources(ORG, ID);
    await getSource(ORG, ID);
    const text = JSON.stringify(filters);
    expect(text).not.toMatch(/feed_url|api_key|api_secret|schedule_import_secrets/);
  });

  it('import_schedule_status passes the location', async () => {
    rpcResults = {
      import_schedule_status: {
        data: [
          {
            source_id: ID,
            name: 'Town',
            provider: 'ical_feed',
            status: 'active',
            last_synced_at: null,
            last_status: null,
            stale: true,
          },
        ],
        error: null,
      },
    };
    const res = await importScheduleStatus(ID);
    expect(calls[0]).toEqual({ name: 'import_schedule_status', args: { p_location_id: ID } });
    expect(res.ok && res.data[0]?.stale).toBe(true);
  });
});

describe('placeSuggestions', () => {
  const run = (places: unknown): RunRow => ({ unmatched_places: places }) as RunRow;
  it('lists each place once, newest run first, and ignores junk', () => {
    expect(
      placeSuggestions([
        run([{ name: 'Rink B', count: 4 }, { name: '  ', count: 1 }, 7, null]),
        run([
          { name: 'Rink B', count: 9 },
          { name: 'Pool', count: 2 },
        ]),
        run('nope'),
      ]),
    ).toEqual([
      { name: 'Rink B', count: 4 },
      { name: 'Pool', count: 2 },
    ]);
  });
});

describe('syncNow and uploadFile', () => {
  it('syncNow starts a manual sync as the person and returns plain words', async () => {
    syncResult = {
      ok: true,
      data: {
        status: 'ok',
        runId: ID,
        counts: {},
        complete: true,
        warnings: [],
        message: 'Synced 3 events: 1 added.',
      },
    };
    expect(await syncNow({ source_id: ID })).toEqual({
      ok: true,
      data: { kind: 'ok', message: 'Synced 3 events: 1 added.' },
    });
    expect(syncCalls).toEqual([{ source: ID, trigger: 'manual', opts: undefined }]);
  });

  it('syncNow says when there are warnings, and passes a refusal with its count', async () => {
    syncResult = {
      ok: true,
      data: {
        status: 'ok',
        runId: ID,
        counts: {},
        complete: false,
        warnings: ['x'],
        message: 'Synced.',
      },
    };
    expect(await syncNow({ source_id: ID })).toMatchObject({
      ok: true,
      data: { message: 'Synced. See the warnings below.' },
    });
    syncResult = {
      ok: true,
      data: {
        status: 'refused',
        runId: ID,
        reason: 'mass_removal',
        wouldRemove: 30,
        upcoming: 40,
        message: 'This sync would remove 30 of 40 upcoming bookings.',
      },
    };
    expect(await syncNow({ source_id: ID })).toEqual({
      ok: true,
      data: {
        kind: 'refused',
        message: 'This sync would remove 30 of 40 upcoming bookings.',
        wouldRemove: 30,
      },
    });
  });

  it('syncNow reports a sync that did not start, an error, and a refusal of the start', async () => {
    syncResult = { ok: true, data: { status: 'locked', message: 'A sync is already running.' } };
    expect(await syncNow({ source_id: ID })).toEqual({
      ok: true,
      data: { kind: 'not_started', message: 'A sync is already running.' },
    });
    syncResult = {
      ok: true,
      data: { status: 'error', runId: ID, message: 'Could not connect to the feed.' },
    };
    expect(await syncNow({ source_id: ID })).toMatchObject({ ok: true, data: { kind: 'error' } });
    syncResult = { ok: false, message: 'You are not allowed to do that.' };
    expect(await syncNow({ source_id: ID })).toEqual({
      ok: false,
      message: 'You are not allowed to do that.',
    });
    expect(await syncNow({ source_id: 'nope' })).toMatchObject({ ok: false });
  });

  it('uploadFile reads .ics and .csv, and hands the text to the file sync', async () => {
    await uploadFile({ source_id: ID, name: 'Rink.ICS', size: 10, text: 'BEGIN:VCALENDAR' });
    await uploadFile({ source_id: ID, name: 'rink.csv', size: 10, text: 'title,start' });
    expect(syncCalls).toEqual([
      { source: ID, trigger: 'file', opts: { file: { format: 'ics', text: 'BEGIN:VCALENDAR' } } },
      { source: ID, trigger: 'file', opts: { file: { format: 'csv', text: 'title,start' } } },
    ]);
  });

  it('uploadFile refuses other types, empty and oversized files before any sync', async () => {
    expect(await uploadFile({ source_id: ID, name: 'x.pdf', size: 10, text: 'x' })).toMatchObject({
      ok: false,
    });
    expect(await uploadFile({ source_id: ID, name: 'x.ics', size: 0, text: '' })).toMatchObject({
      ok: false,
    });
    expect(await uploadFile({ source_id: ID, name: 'x.ics', size: 10, text: '' })).toEqual({
      ok: false,
      message: 'That file is empty.',
    });
    // The size the browser sent is not trusted: the text is measured.
    const big = 'x'.repeat(5 * 1024 * 1024 + 1);
    expect(await uploadFile({ source_id: ID, name: 'x.csv', size: 10, text: big })).toEqual({
      ok: false,
      message: 'That file is larger than 5 MB.',
    });
    expect(syncCalls).toEqual([]);
  });
});

describe('testFeed', () => {
  const location = { id: ID, timezone: 'America/New_York' };
  const input = { location_id: ID, feed_url: LINK };
  const ICS = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'BEGIN:VEVENT',
    'UID:a@test',
    `DTSTART:${new Date(Date.now() + 2 * 86_400_000)
      .toISOString()
      .replace(/[-:]/g, '')
      .replace(/\.\d{3}/, '')}`,
    `DTEND:${new Date(Date.now() + 2 * 86_400_000 + 3_600_000)
      .toISOString()
      .replace(/[-:]/g, '')
      .replace(/\.\d{3}/, '')}`,
    'SUMMARY:Adult Game',
    'LOCATION:Main Rink',
    'END:VEVENT',
    'END:VCALENDAR',
  ].join('\r\n');

  it('checks the admin level first and fetches nothing for anyone else', async () => {
    rpcResults = { has_permission: { data: false, error: null } };
    expect(await testFeed(ORG, location, input)).toEqual({
      ok: false,
      message: 'You are not allowed to do that.',
    });
    expect(calls[0]).toEqual({
      name: 'has_permission',
      args: {
        p_organization_id: ORG,
        p_location_id: ID,
        p_module_key: 'facility_schedule',
        p_min_level: 'admin',
      },
    });
    expect(fetched).toEqual([]);
  });

  it('reads the link, shows events and place names, and saves nothing', async () => {
    rpcResults = { has_permission: { data: true, error: null } };
    feedText = ICS;
    const res = await testFeed(ORG, location, input);
    expect(res.ok).toBe(true);
    if (!res.ok || !res.data.ok) throw new Error('expected a preview');
    expect(res.data.total).toBe(1);
    expect(res.data.events[0]?.title).toBe('Adult Game');
    expect(res.data.places).toEqual([{ name: 'Main Rink', count: 1 }]);
    expect(fetched).toEqual([LINK]);
    expect(calls.map((c) => c.name)).toEqual(['has_permission']);
    expect(JSON.stringify(res)).not.toContain('example.com');
  });

  it('an unreadable link is a plain failure with no link in it', async () => {
    rpcResults = { has_permission: { data: true, error: null } };
    feedText = '<html>not a calendar</html>';
    const res = await testFeed(ORG, location, input);
    expect(res.ok && res.data.ok).toBe(false);
    expect(JSON.stringify(res)).not.toContain('example.com');
  });

  it('a link for another location, a bad link or a failed permission lookup never fetches', async () => {
    rpcResults = { has_permission: { data: true, error: null } };
    expect(await testFeed(ORG, location, { ...input, location_id: ID2 })).toMatchObject({
      ok: false,
    });
    expect(
      await testFeed(ORG, location, { ...input, feed_url: 'http://x.example.com/a' }),
    ).toMatchObject({ ok: false });
    rpcResults = { has_permission: { data: null, error: { code: '57014', message: 'x' } } };
    expect(await testFeed(ORG, location, input)).toMatchObject({ ok: false });
    expect(fetched).toEqual([]);
  });

  it("with a saved source it maps by that source's rules and defaults", async () => {
    rpcResults = { has_permission: { data: true, error: null } };
    feedText = ICS;
    rows = [
      {
        id: ID2,
        location_id: ID,
        default_space_id: null,
        default_kind: 'other',
        window_past_days: 7,
        window_future_days: 180,
      },
    ];
    const res = await testFeed(ORG, location, { ...input, source_id: ID2 });
    expect(res.ok).toBe(true);
    // Other location's source: refused.
    rows = [{ id: ID2, location_id: ORG }];
    expect(await testFeed(ORG, location, { ...input, source_id: ID2 })).toEqual({
      ok: false,
      message: 'That source could not be found.',
    });
  });
});
