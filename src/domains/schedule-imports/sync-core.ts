// The sync's orchestration, with every side effect injected through the ports in types.ts. Pure,
// so the order of steps and every failure path are unit-tested without a socket or a database.
// `sync.ts` (later) supplies the real wiring: the SQL functions of
// docs/plans/schedule-imports.md ("Design"), src/lib/net `pinnedFetch`, and `fetch` for DaySmart.
//
//   start (lock, run row, rate limit) -> secret -> read -> map -> apply (one transaction)
//                                          \-> any failure -> fail (touches no bookings)
//
// A refusal of `apply_import_run` (an empty feed, a mass removal) is not a failure here: the
// database already recorded the run as `refused` and wrote nothing, so no `fail` call follows.
import { FetchError } from '@/lib/net/pinned-fetch-core';

import {
  capWarnings,
  describeCounts,
  describeImportError,
  describeNotStarted,
  describeRefusal,
  normalizeFeedUrl,
  scrubSecrets,
} from './logic';
import { buildMapper, mapEvents, placesFound, type MappingConfig } from './mapping';
import { parseCsv } from './readers/csv';
import { readDaySmart } from './readers/daysmart-core';
import { parseIcs } from './readers/ics';
import {
  IMPORT_LIMITS,
  ImportReadError,
  isRefusal,
  type ApplyCounts,
  type BookingKind,
  type KindRule,
  type PlaceRule,
  type ReadResult,
  type RunConfig,
  type RunSecret,
  type SyncPorts,
  type SyncTrigger,
  type UnmatchedPlace,
} from './types';

const DAY_MS = 86_400_000;

/** A file a person chose for a `file` source, already read as text. */
export type SyncFile = { format: 'ics' | 'csv'; text: string };

export type RunSyncOptions = {
  /** Required for a `file` source. */
  file?: SyncFile;
};

export type SyncOutcome =
  | {
      status: 'ok';
      runId: string;
      counts: ApplyCounts;
      /** False when the read was cut short: nothing was removed. */
      complete: boolean;
      warnings: string[];
      message: string;
    }
  | {
      /** The database refused and wrote nothing; the run is recorded as `refused` there. */
      status: 'refused';
      runId: string;
      reason: 'empty_feed' | 'mass_removal';
      wouldRemove?: number;
      upcoming?: number;
      message: string;
    }
  | { status: 'error'; runId: string; message: string }
  | { status: 'rate_limited'; retryAfterSeconds?: number; message: string }
  | { status: 'locked' | 'inactive' | 'not_found' | 'no_secret'; message: string };

/** [now - past days, now + future days). */
export function windowFor(
  now: Date,
  config: Pick<RunConfig, 'windowPastDays' | 'windowFutureDays'>,
): { windowStart: Date; windowEnd: Date } {
  return {
    windowStart: new Date(now.getTime() - config.windowPastDays * DAY_MS),
    windowEnd: new Date(now.getTime() + config.windowFutureDays * DAY_MS),
  };
}

function secretsOf(s: RunSecret | null): string[] {
  if (!s || 'stopped' in s) return [];
  return 'feedUrl' in s ? [s.feedUrl] : [s.apiKey, s.apiSecret];
}

/** A feed's text must look like an iCalendar document (and loses a BOM). */
export function assertCalendarText(text: string): string {
  const t = text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
  if (!/^\s*BEGIN:VCALENDAR/i.test(t)) {
    throw new ImportReadError('not_calendar', 'That link did not return an iCalendar (.ics) feed.');
  }
  return t;
}

/** Read an iCal feed that was fetched as text. */
export function readIcsText(
  text: string,
  win: { timeZone: string; windowStart: Date; windowEnd: Date },
): ReadResult {
  return parseIcs(assertCalendarText(text), win);
}

async function read(
  config: RunConfig,
  secret: RunSecret | null,
  win: { windowStart: Date; windowEnd: Date },
  ports: Pick<SyncPorts, 'fetchFeed' | 'daysmartHttp'>,
  file: SyncFile | undefined,
): Promise<ReadResult> {
  const readWin = { timeZone: config.timeZone, ...win };
  switch (config.provider) {
    case 'ical_feed': {
      if (!secret || !('feedUrl' in secret)) throw new ImportReadError('no_secret', '');
      const checked = normalizeFeedUrl(secret.feedUrl);
      if (!checked.ok) throw new ImportReadError('invalid_url', checked.error);
      return readIcsText(await ports.fetchFeed(checked.url), readWin);
    }
    case 'daysmart': {
      if (!secret || !('apiKey' in secret) || !config.daysmartCompany) {
        throw new ImportReadError('no_secret', '');
      }
      return readDaySmart(
        { apiKey: secret.apiKey, apiSecret: secret.apiSecret, company: config.daysmartCompany },
        readWin,
        { http: ports.daysmartHttp },
      );
    }
    case 'file': {
      if (!file) throw new ImportReadError('no_file', '');
      if (new TextEncoder().encode(file.text).length > IMPORT_LIMITS.maxBytes) {
        throw new ImportReadError('too_large', 'The file is larger than the 5 MB limit.');
      }
      return file.format === 'ics' ? readIcsText(file.text, readWin) : parseCsv(file.text, readWin);
    }
  }
}

function sumSkipped(r: ReadResult): number {
  return Object.values(r.skippedCounts).reduce((a, b) => a + (b ?? 0), 0);
}

/** Warnings for the run: the reader's own, then what the sync did about them. */
function runWarnings(read: ReadResult, unmatchedEvents: number): string[] {
  const w = [...read.warnings];
  if (!read.complete) {
    w.push('The source was read only in part, so nothing was removed from the schedule this time.');
  }
  if (read.unreadableUids.length > 0) {
    w.push(
      `${read.unreadableUids.length} event${read.unreadableUids.length === 1 ? '' : 's'} could not be read and ${read.unreadableUids.length === 1 ? 'was' : 'were'} left as ${read.unreadableUids.length === 1 ? 'it was' : 'they were'}.`,
    );
  }
  if (unmatchedEvents > 0) {
    w.push(
      `${unmatchedEvents} event${unmatchedEvents === 1 ? ' has' : 's have'} a place with no rule and were skipped. Add a place rule or a default space.`,
    );
  }
  return capWarnings(w);
}

/** An Error safe to hand to a logger: the secrets and any link-looking text removed. */
function safeError(e: unknown, secrets: string[]): Error {
  const raw = e instanceof Error ? e.message : typeof e === 'string' ? e : 'non-error value thrown';
  const out = new Error(scrubSecrets(raw, secrets));
  out.name = e instanceof Error ? e.name : 'Error';
  return out;
}

/**
 * One sync of one source. Never throws: every failure is recorded with `fail` and returned as
 * `status: 'error'` with a plain message (never a link, a key or an address).
 */
export async function runSync(
  sourceId: string,
  trigger: SyncTrigger,
  ports: SyncPorts,
  opts: RunSyncOptions = {},
): Promise<SyncOutcome> {
  const started = await ports.start(sourceId, trigger);
  if (started.status !== 'started') {
    return {
      status: started.status,
      ...(started.retryAfterSeconds !== undefined
        ? { retryAfterSeconds: started.retryAfterSeconds }
        : {}),
      message: describeNotStarted(started.status, started.retryAfterSeconds),
    } as SyncOutcome;
  }
  const { runId, config } = started;
  let secret: RunSecret | null = null;

  try {
    // A file source has no secret row; the others read theirs only now, only for this run.
    if (config.provider !== 'file') secret = await ports.secret(runId);
    if (secret && 'stopped' in secret) {
      // The database already failed the run (paused, archived, or the module switched off).
      return { status: 'inactive', message: describeNotStarted('inactive') };
    }

    const win = windowFor(ports.now(), config);
    const read_ = await read(config, secret, win, ports, opts.file);

    const mappingConfig: MappingConfig = {
      placeRules: config.placeRules,
      kindRules: config.kindRules,
      defaultSpaceId: config.defaultSpaceId,
      defaultKind: config.defaultKind,
    };
    const mapped = mapEvents(read_.events, mappingConfig);

    if (read_.events.length > 0 && mapped.mapped.length === 0) {
      // Every event's place was unmatched: say so, rather than let an empty apply look like an
      // empty feed.
      throw new ImportReadError(
        'malformed',
        `None of the ${read_.events.length} event${read_.events.length === 1 ? '' : 's'} matched a place rule or the default space. Add a place rule or choose a default space.`,
      );
    }

    const result = await ports.apply(runId, {
      events: mapped.mapped,
      windowStart: win.windowStart,
      windowEnd: win.windowEnd,
      complete: read_.complete,
      unreadableUids: read_.unreadableUids,
      skipped: sumSkipped(read_) + mapped.skipped,
      unmatchedPlaces: mapped.unmatchedPlaces,
      warnings: runWarnings(read_, mapped.skipped),
    });

    if (isRefusal(result)) {
      return {
        status: 'refused',
        runId,
        reason: result.refused,
        ...(result.wouldRemove !== undefined ? { wouldRemove: result.wouldRemove } : {}),
        ...(result.upcoming !== undefined ? { upcoming: result.upcoming } : {}),
        message: describeRefusal(result),
      };
    }
    return {
      status: 'ok',
      runId,
      counts: result,
      complete: read_.complete,
      warnings: runWarnings(read_, mapped.skipped),
      message: describeCounts(result),
    };
  } catch (e) {
    const secrets = secretsOf(secret);
    // A reader's own plain sentence is shown; anything else is logged (scrubbed) and shown as a
    // fixed sentence.
    const known = e instanceof ImportReadError || isFetchError(e);
    if (!known) ports.logError?.(safeError(e, secrets));
    const message = scrubSecrets(describeImportError(e), secrets).slice(
      0,
      IMPORT_LIMITS.maxErrorChars,
    );
    try {
      await ports.fail(runId, message);
    } catch (failError) {
      // The lock expires on its own; the next start closes the stale run.
      ports.logError?.(safeError(failError, secrets));
    }
    return { status: 'error', runId, message };
  }
}

function isFetchError(e: unknown): boolean {
  return e instanceof FetchError;
}

// ---- The cron's sweep ------------------------------------------------------------------------

export type SweepResult = {
  due: number;
  synced: number;
  /** Failed or refused. */
  failed: number;
  /** Locked, paused, rate limited or gone: someone else has it or it needs nothing. */
  skippedBusy: number;
  /** Not started because the time budget ran out; they stay due. */
  deferred: number;
};

/**
 * Sync each due source in turn, each in its own try/catch (one bad source never blocks the
 * others), starting no new source once the time budget is spent.
 */
export async function sweepSources(
  ids: string[],
  syncOne: (sourceId: string) => Promise<SyncOutcome>,
  opts: { budgetMs: number; now?: () => number; logError?: (e: unknown) => void },
): Promise<SweepResult> {
  const clock = opts.now ?? Date.now;
  const began = clock();
  const result: SweepResult = {
    due: ids.length,
    synced: 0,
    failed: 0,
    skippedBusy: 0,
    deferred: 0,
  };
  for (let i = 0; i < ids.length; i++) {
    if (clock() - began >= opts.budgetMs) {
      result.deferred = ids.length - i;
      break;
    }
    try {
      const o = await syncOne(ids[i]!);
      if (o.status === 'ok') result.synced++;
      else if (o.status === 'error' || o.status === 'refused') result.failed++;
      else result.skippedBusy++;
    } catch (e) {
      opts.logError?.(e);
      result.failed++;
    }
  }
  return result;
}

// ---- "Test connection" -----------------------------------------------------------------------

export type PreviewConfig = {
  timeZone: string;
  windowPastDays: number;
  windowFutureDays: number;
  defaultSpaceId: string | null;
  defaultKind: BookingKind;
  placeRules: PlaceRule[];
  kindRules: KindRule[];
};

export type PreviewEvent = {
  uid: string;
  title: string;
  place: string;
  start: string;
  end: string;
  allDay: boolean;
  /** The space the rules (or the default) choose; null when the place matches nothing. */
  spaceId: string | null;
  kind: BookingKind;
};

export type PreviewResult =
  | {
      ok: true;
      /** The first 20 events in the window, soonest first. */
      events: PreviewEvent[];
      /** Events in the window. */
      total: number;
      /** Of those, events whose place matches no rule and no default space. */
      unmatched: number;
      /** Every place name found, most frequent first (at most 50). */
      places: UnmatchedPlace[];
      /** Place names no rule matched, most frequent first (at most 50). */
      unmatchedPlaces: UnmatchedPlace[];
      skipped: number;
      complete: boolean;
      warnings: string[];
    }
  | { ok: false; message: string };

/**
 * "Test connection": fetch the typed link, read it, map it, and show what a sync would see. It
 * saves nothing and calls no port but `fetchFeed` and `now`. Never throws, never returns the
 * link: a failure is a plain sentence.
 */
export async function previewFeed(
  rawUrl: string,
  config: PreviewConfig,
  ports: Pick<SyncPorts, 'fetchFeed' | 'now' | 'logError'>,
): Promise<PreviewResult> {
  const checked = normalizeFeedUrl(rawUrl);
  if (!checked.ok) return { ok: false, message: checked.error };
  try {
    const win = windowFor(ports.now(), config);
    const read_ = readIcsText(await ports.fetchFeed(checked.url), {
      timeZone: config.timeZone,
      ...win,
    });
    const mapper = buildMapper(config);
    const all = read_.events.map((e) => ({
      uid: e.uid,
      title: e.title,
      place: e.place,
      start: e.start,
      end: e.end,
      allDay: e.allDay,
      spaceId: mapper.spaceFor(e.place),
      kind: mapper.kindFor(e.title),
    }));
    const mapped = mapEvents(read_.events, config);
    return {
      ok: true,
      events: all.slice(0, IMPORT_LIMITS.previewEvents),
      total: all.length,
      unmatched: mapped.skipped,
      places: placesFound(read_.events),
      unmatchedPlaces: mapped.unmatchedPlaces,
      skipped: sumSkipped(read_),
      complete: read_.complete,
      warnings: capWarnings(read_.warnings),
    };
  } catch (e) {
    if (!(e instanceof ImportReadError) && !isFetchError(e)) {
      ports.logError?.(safeError(e, [checked.url]));
    }
    return { ok: false, message: scrubSecrets(describeImportError(e), [checked.url]) };
  }
}
