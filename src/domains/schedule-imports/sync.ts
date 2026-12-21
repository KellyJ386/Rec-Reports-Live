import 'server-only';
// The real wiring of the sync (sync-core.ts): the SQL functions of
// supabase/migrations/20261224000100_schedule_imports.sql, the guarded fetch (src/lib/net) and
// the fixed DaySmart host. Server-only.
//
// Two callers, one set of ports:
//   * the cron route (`runDueImports`): the service-role client does everything, including
//     `start_import_run(..., 'cron')`;
//   * a person ("Sync now", a file upload): their OWN session client calls `start_import_run`
//     (it checks facility_schedule admin and the 2-minute limit), then the service role continues
//     with that run id (`sync-admin.ts`). Both clients are injected here, so this file creates
//     none and stays off the service-role allowlist.
//
// Only the service-role worker functions are called with the admin client: import_sources_due,
// import_run_secret, apply_import_run, fail_import_run (and start_import_run for cron). A link, a
// key or a secret goes from `import_run_secret` to the reader and nowhere else: it is never
// logged, stored or returned. Every error is worded by logic.ts from its code alone.
import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';

import { PortError } from '@/lib/cron/error-class';
import { FetchError } from '@/lib/net/pinned-fetch-core';
import { pinnedFetch, pinnedFetchBlockedByProxy } from '@/lib/net/pinned-fetch';
import type { Database } from '@/lib/supabase/database.types';

import { scrubSecrets } from './logic';
import {
  runSync,
  sweepSources,
  type RunSyncOptions,
  type SweepResult,
  type SyncOutcome,
} from './sync-core';
import {
  BOOKING_KINDS,
  IMPORT_LIMITS,
  ImportReadError,
  MATCH_TYPES,
  PROVIDERS,
  type ApplyArgs,
  type ApplyResult,
  type DaySmartHttp,
  type KindRule,
  type PlaceRule,
  type RunSecret,
  type StartResult,
  type SyncPorts,
  type SyncTrigger,
} from './types';

type Client = SupabaseClient<Database>;

/** The only host DaySmart is ever read from (never taken from a person). */
export const DAYSMART_HOST = 'api.dashplatform.com';

// ---- converting what the database sends --------------------------------------------------------

const uuid = z.guid();
const placeRuleRow = z.object({
  match_type: z.enum(MATCH_TYPES),
  pattern: z.string(),
  space_id: uuid,
  priority: z.number().int(),
});
const kindRuleRow = z.object({
  match_type: z.enum(MATCH_TYPES),
  pattern: z.string(),
  kind: z.enum(BOOKING_KINDS),
  priority: z.number().int(),
});
const configRow = z.object({
  provider: z.enum(PROVIDERS),
  timezone: z.string().min(1),
  window_past_days: z.number().int(),
  window_future_days: z.number().int(),
  default_space_id: uuid.nullable().optional(),
  default_kind: z.enum(BOOKING_KINDS),
  daysmart_company: z.string().nullable().optional(),
  place_rules: z.array(placeRuleRow),
  kind_rules: z.array(kindRuleRow),
});
const startRow = z.discriminatedUnion('status', [
  z.object({ status: z.literal('started'), run_id: uuid, config: configRow }),
  z.object({
    status: z.enum(['locked', 'inactive', 'not_found', 'no_secret', 'rate_limited']),
    retry_after_seconds: z.number().int().nonnegative().optional(),
  }),
]);

/**
 * `start_import_run`'s jsonb as a StartResult. The rules arrive without ids (the database sends
 * them already ordered), so they get their position as id: the mapper's tie-break stays stable.
 */
export function parseStartResult(raw: unknown): StartResult {
  const row = startRow.parse(raw);
  if (row.status === 'started') {
    const c = row.config;
    const pad = (i: number) => String(i).padStart(6, '0');
    const placeRules: PlaceRule[] = c.place_rules.map((r, i) => ({
      id: `p${pad(i)}`,
      matchType: r.match_type,
      pattern: r.pattern,
      spaceId: r.space_id,
      priority: r.priority,
    }));
    const kindRules: KindRule[] = c.kind_rules.map((r, i) => ({
      id: `k${pad(i)}`,
      matchType: r.match_type,
      pattern: r.pattern,
      kind: r.kind,
      priority: r.priority,
    }));
    return {
      status: 'started',
      runId: row.run_id,
      config: {
        provider: c.provider,
        timeZone: c.timezone,
        windowPastDays: c.window_past_days,
        windowFutureDays: c.window_future_days,
        defaultSpaceId: c.default_space_id ?? null,
        defaultKind: c.default_kind,
        daysmartCompany: c.daysmart_company ?? null,
        placeRules,
        kindRules,
      },
    };
  }
  return {
    status: row.status,
    ...(row.retry_after_seconds !== undefined
      ? { retryAfterSeconds: row.retry_after_seconds }
      : {}),
  } as StartResult;
}

/** `import_run_secret`'s jsonb as a RunSecret. */
export function parseRunSecret(raw: unknown): RunSecret {
  const parsed = z
    .union([
      z.object({ feed_url: z.string().min(1) }),
      z.object({ api_key: z.string().min(1), api_secret: z.string().min(1) }),
      z.object({ status: z.literal('stopped') }),
    ])
    .parse(raw);
  if ('status' in parsed) return { stopped: true };
  return 'feed_url' in parsed
    ? { feedUrl: parsed.feed_url }
    : { apiKey: parsed.api_key, apiSecret: parsed.api_secret };
}

const applyRow = z.object({
  status: z.enum(['ok', 'refused', 'failed']),
  events_seen: z.number().int().default(0),
  inserted: z.number().int().default(0),
  updated: z.number().int().default(0),
  removed: z.number().int().default(0),
  skipped: z.number().int().default(0),
  clashes: z.number().int().default(0),
  refused_removals: z.number().int().nullable().optional(),
  error: z.string().nullable().optional(),
});

/**
 * `apply_import_run`'s jsonb as an ApplyResult. A refusal is "empty" when the read gave nothing
 * to keep (the database's own sentence starts "The schedule came back empty"); the count of
 * upcoming bookings is read back out of its sentence ("... of 40 upcoming bookings ...").
 * A `failed` answer (the source was paused during the sync) is thrown as a plain error: the
 * database already closed the run.
 */
export function parseApplyResult(raw: unknown, sentEvents: number): ApplyResult {
  const r = applyRow.parse(raw);
  if (r.status === 'failed') {
    throw new ImportReadError(
      'unexpected',
      (r.error ?? '').slice(0, IMPORT_LIMITS.maxErrorChars) ||
        'The source was paused or archived during the sync.',
    );
  }
  if (r.status === 'refused') {
    const wouldRemove = r.refused_removals ?? undefined;
    const empty = sentEvents === 0 || /^The schedule came back empty/.test(r.error ?? '');
    if (empty) {
      return { refused: 'empty_feed', ...(wouldRemove !== undefined ? { wouldRemove } : {}) };
    }
    const upcoming = /\bof (\d+) upcoming\b/.exec(r.error ?? '');
    return {
      refused: 'mass_removal',
      ...(wouldRemove !== undefined ? { wouldRemove } : {}),
      ...(upcoming
        ? { upcoming: Number(upcoming[1]) }
        : wouldRemove !== undefined
          ? { upcoming: wouldRemove }
          : {}),
    };
  }
  return {
    eventsSeen: r.events_seen,
    inserted: r.inserted,
    updated: r.updated,
    removed: r.removed,
    skipped: r.skipped,
    clashes: r.clashes,
  };
}

// ---- the network -------------------------------------------------------------------------------

/**
 * The feed's text, fetched through the guarded fetch (https only, no private address, checked on
 * every redirect, 10 s, 5 MB) and decoded as UTF-8. Refuses to run behind a proxy: the address
 * check could not be trusted there.
 */
export async function fetchFeedText(url: string): Promise<string> {
  if (pinnedFetchBlockedByProxy()) {
    throw new FetchError('network', 'Fetching is turned off: the server is set up to use a proxy.');
  }
  const res = await pinnedFetch(url, {
    timeoutMs: IMPORT_LIMITS.timeoutMs,
    maxBytes: IMPORT_LIMITS.maxBytes,
    maxRedirects: IMPORT_LIMITS.maxRedirects,
    headers: { Accept: 'text/calendar, text/plain;q=0.9, */*;q=0.5' },
  });
  return new TextDecoder('utf-8').decode(res.body);
}

/**
 * The http of the DaySmart reader. The host is fixed (`api.dashplatform.com`, https) and checked
 * on every call; redirects are an error. The guarded fetch only does GET and DaySmart needs a
 * POST to sign in, so this uses `fetch` against that one fixed host (nothing a person typed ever
 * reaches it).
 */
export const daysmartHttp: DaySmartHttp = async (req) => {
  let u: URL;
  try {
    u = new URL(req.url);
  } catch {
    throw new Error('bad url');
  }
  if (u.protocol !== 'https:' || u.hostname !== DAYSMART_HOST || u.port !== '') {
    throw new Error('host not allowed');
  }
  const res = await fetch(u, {
    method: req.method,
    headers: req.headers,
    ...(req.body !== undefined ? { body: req.body } : {}),
    redirect: 'error',
    cache: 'no-store',
    signal: req.signal,
  });
  return {
    status: res.status,
    headers: { get: (name: string) => res.headers.get(name) },
    text: () => res.text(),
  };
};

// ---- the ports ---------------------------------------------------------------------------------

export type SyncDeps = {
  /** The service-role client: the sync's own worker functions. */
  admin: Client;
  /**
   * Starts the run. For the cron: the service-role client. For a person: their own session
   * client (the database checks admin and the rate limit as them).
   */
  starter: Client;
  now?: () => Date;
  logError?: (e: unknown) => void;
};

/** A line for our own server log: a code and a name, never a row, a link or a key. */
function logLine(e: unknown): void {
  const name = e instanceof Error ? e.name : 'Error';
  const code =
    e instanceof PortError
      ? `${e.message} ${e.code ?? ''}`.trim()
      : scrubSecrets(e instanceof Error ? e.message : '');
  console.error('schedule import failed', name, code.slice(0, 200));
}

export function createSyncPorts(deps: SyncDeps): SyncPorts {
  const { admin, starter } = deps;
  // `apply` needs to know whether the read had events, to word an empty refusal.
  let sent = 0;
  return {
    async start(sourceId, trigger: SyncTrigger) {
      const { data, error } = await starter.rpc('start_import_run', {
        p_source_id: sourceId,
        p_trigger: trigger,
      });
      if (error) throw new PortError('start_import_run', error.code);
      return parseStartResult(data);
    },
    async secret(runId) {
      const { data, error } = await admin.rpc('import_run_secret', { p_run_id: runId });
      if (error) throw new PortError('import_run_secret', error.code);
      return parseRunSecret(data);
    },
    async apply(runId, args: ApplyArgs) {
      sent = args.events.length;
      const { data, error } = await admin.rpc('apply_import_run', {
        p_run_id: runId,
        p_events: args.events,
        p_window_start: args.windowStart.toISOString(),
        p_window_end: args.windowEnd.toISOString(),
        p_complete: args.complete,
        p_unreadable_uids: args.unreadableUids,
        p_skipped: args.skipped,
        p_unmatched_places: args.unmatchedPlaces,
        p_warnings: args.warnings,
      });
      if (error) throw new PortError('apply_import_run', error.code);
      return parseApplyResult(data, sent);
    },
    async fail(runId, message) {
      const { error } = await admin.rpc('fail_import_run', { p_run_id: runId, p_error: message });
      if (error) throw new PortError('fail_import_run', error.code);
    },
    fetchFeed: fetchFeedText,
    daysmartHttp,
    now: deps.now ?? (() => new Date()),
    logError: deps.logError ?? logLine,
  };
}

/** One sync of one source with the given clients. Never throws. */
export function syncSource(
  deps: SyncDeps,
  sourceId: string,
  trigger: SyncTrigger,
  opts: RunSyncOptions = {},
): Promise<SyncOutcome> {
  return runSync(sourceId, trigger, createSyncPorts(deps), opts);
}

// ---- the cron's sweep --------------------------------------------------------------------------

/** Sources synced per run of the hourly job (the database allows 1 to 100). */
export const DUE_SOURCES_LIMIT = 20;

/**
 * The hourly job: the sources that are due (`import_sources_due`, at most 20), synced one after
 * another within the time budget; each failure is that source's own. All with the service role.
 */
export async function runDueImports(
  admin: Client,
  opts: { budgetMs: number; limit?: number; now?: () => number },
): Promise<SweepResult> {
  const { data, error } = await admin.rpc('import_sources_due', {
    p_limit: opts.limit ?? DUE_SOURCES_LIMIT,
  });
  if (error) throw new PortError('import_sources_due', error.code);
  const ids = (data ?? []).filter((id): id is string => typeof id === 'string');
  const deps: SyncDeps = { admin, starter: admin };
  return sweepSources(ids, (id) => syncSource(deps, id, 'cron'), {
    budgetMs: opts.budgetMs,
    ...(opts.now ? { now: opts.now } : {}),
    logError: logLine,
  });
}
