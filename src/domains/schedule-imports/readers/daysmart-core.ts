import { zonedLocalToUtc } from '@/lib/time';

import {
  DEFAULT_TITLE,
  IMPORT_LIMITS,
  ImportReadError,
  STABLE_OCCURRENCE_ANCHOR,
  type DaySmartHttp,
  type DaySmartHttpResponse,
  type NormalizedEvent,
  type ReadResult,
  type ReadWindow,
  type SkipReason,
  type SkippedEvent,
} from '../types';
import { cleanText } from './text';

// The DaySmart (Dash) API reader, with the network injected so every rule is
// unit-testable. daysmart.ts supplies the real fetch.
//
// What it does: sign in with the API key + secret (OAuth client credentials,
// POST /v1/auth/token, a 24 h JWT), then page GET /v1/events for the sync
// window (100 per page, DaySmart's cap), with each event's resource (the rink
// or room it is on) and event type included, and turn every event into the
// SAME NormalizedEvent the iCal parser makes. From there the sync is shared.
//
// Source: DaySmart's public API reference (docs.api.dashplatform.com, read
// 2026-12-12). Field names are as documented; nothing has been checked against
// a live DaySmart account yet, so the first real read should be a "Test
// connection" (nothing saved) before a rink switches to External schedule.
//
// The host is fixed (api.dashplatform.com) and never taken from a person, so
// this is not a "fetch a typed URL" case; the company code that goes in the
// query string is validated to [A-Za-z0-9_-].
//
// Identity: an event's uid is "daysmart-event-<id>" and its occurrenceStart is
// a FIXED anchor, because a DaySmart event keeps its id when it is moved: a
// moved event then UPDATES its imported booking instead of cancelling one and
// adding another (removal is by booking start, so the anchor is never used as
// a time).

export const DAYSMART_API_BASE = 'https://api.dashplatform.com/v1';
export const DAYSMART_OCCURRENCE_ANCHOR = STABLE_OCCURRENCE_ANCHOR;
export const DAYSMART_PAGE_SIZE = 100;
/** 5,000 events at 100 a page. Past it the read is incomplete (nothing removed). */
export const DAYSMART_MAX_PAGES = Math.ceil(IMPORT_LIMITS.maxEvents / DAYSMART_PAGE_SIZE);
const MAX_BODY_BYTES = IMPORT_LIMITS.maxBytes;
const REQUEST_TIMEOUT_MS = 15_000;
/** The whole read (sign-in + every page). */
const TOTAL_BUDGET_MS = 45_000;
const MAX_RETRY_AFTER_SECONDS = 5;
const MAX_UNREADABLE = IMPORT_LIMITS.maxUnreadableUids;
const MAX_SKIPPED_LISTED = IMPORT_LIMITS.skippedSample;

export const DAYSMART_COMPANY_RE = /^[A-Za-z0-9_-]{1,100}$/;

export type DaySmartCredentials = {
  apiKey: string;
  apiSecret: string;
  /** 1-100 of letters, digits, "-" and "_". */
  company: string;
};

export type DaySmartDeps = {
  http: DaySmartHttp;
  now?: () => number;
  sleep?: (ms: number) => Promise<void>;
};

type HttpRequest = Parameters<DaySmartHttp>[0];
type HttpResponse = DaySmartHttpResponse;

/** Same window and zone as every reader. */
export type DaySmartReadOptions = ReadWindow;

type JsonObject = Record<string, unknown>;

function isObject(v: unknown): v is JsonObject {
  return typeof v === 'object' && v !== null && !Array.isArray(v);
}

function str(v: unknown): string | null {
  if (typeof v === 'string') return v;
  if (typeof v === 'number' && Number.isFinite(v)) return String(v);
  return null;
}

const clean = (s: string, max: number): string => cleanText(s, max);

/** Fixed, secret-free wording per HTTP status. */
function statusError(status: number, during: 'sign-in' | 'read'): ImportReadError {
  if (during === 'sign-in' && (status === 400 || status === 401 || status === 403)) {
    return new ImportReadError(
      'auth_failed',
      'DaySmart refused the API key or secret. Check them and the company code.',
    );
  }
  if (status === 401 || status === 403) {
    return new ImportReadError(
      'auth_failed',
      'DaySmart refused access to events. Check the company code and that the API key may read events.',
    );
  }
  if (status === 429)
    return new ImportReadError(
      'http_status',
      'DaySmart is limiting requests right now. The next sync will try again.',
    );
  return new ImportReadError('http_status', `DaySmart answered with status ${status}.`);
}

async function readBody(res: HttpResponse): Promise<string> {
  const declared = Number(res.headers.get('content-length'));
  if (Number.isFinite(declared) && declared > MAX_BODY_BYTES) {
    throw new ImportReadError('too_large', 'A DaySmart response was larger than the 5 MB limit.');
  }
  const text = await res.text();
  if (text.length > MAX_BODY_BYTES)
    throw new ImportReadError('too_large', 'A DaySmart response was larger than the 5 MB limit.');
  return text;
}

function parseJson(text: string): unknown {
  try {
    return JSON.parse(text);
  } catch {
    throw new ImportReadError('malformed', 'DaySmart sent a response that could not be read.');
  }
}

export function eventsUrl(
  creds: DaySmartCredentials,
  opts: DaySmartReadOptions,
  page: number,
): string {
  const q = new URLSearchParams();
  q.set('company', creds.company);
  // Overlaps the window: ends after its start, starts before its end.
  q.set('filter[end__gte]', opts.windowStart.toISOString().replace(/\.\d{3}Z$/, 'Z'));
  q.set('filter[start__lte]', opts.windowEnd.toISOString().replace(/\.\d{3}Z$/, 'Z'));
  q.set('include', 'resource,eventType');
  // A stable order, so paging does not skip or repeat events.
  q.set('sort', 'id');
  q.set('page[size]', String(DAYSMART_PAGE_SIZE));
  q.set('page[number]', String(page));
  return `${DAYSMART_API_BASE}/events?${q.toString()}`;
}

/** "2026-01-05T18:00:00" (no offset) as UTC; a value with an offset or Z as written. */
function gmtToUtc(v: string): Date | null {
  const s = v.trim().replace(' ', 'T');
  const withZone = /([zZ]|[+-]\d{2}:?\d{2})$/.test(s) ? s : `${s}Z`;
  const d = new Date(withZone);
  return Number.isNaN(d.getTime()) ? null : d;
}

const toDate = (iso: string | null): Date | null => (iso ? new Date(iso) : null);

/** Start/end of one event: the GMT fields first, else the local ones in the location's time zone. */
export function eventTimes(a: JsonObject, timeZone: string): { start: Date; end: Date } | null {
  const sg = str(a.start_gmt);
  const eg = str(a.end_gmt);
  let start = sg ? gmtToUtc(sg) : null;
  let end = eg ? gmtToUtc(eg) : null;
  if (!start || !end) {
    const s = str(a.start);
    const e = str(a.end);
    start = s ? toDate(zonedLocalToUtc(s.trim().replace(' ', 'T').slice(0, 19), timeZone)) : null;
    end = e ? toDate(zonedLocalToUtc(e.trim().replace(' ', 'T').slice(0, 19), timeZone)) : null;
  }
  if (!start || !end || Number.isNaN(start.getTime()) || Number.isNaN(end.getTime())) return null;
  return { start, end };
}

type Included = Map<string, JsonObject>;

function relatedId(rel: unknown): { type: string; id: string } | null {
  if (!isObject(rel) || !isObject(rel.data)) return null;
  const type = str(rel.data.type);
  const id = str(rel.data.id);
  return type && id ? { type, id } : null;
}

function includedName(included: Included, rel: unknown): string | null {
  const ref = relatedId(rel);
  if (!ref) return null;
  const row = included.get(`${ref.type}:${ref.id}`);
  if (!row || !isObject(row.attributes)) return null;
  const name = str(row.attributes.name) ?? str(row.attributes.desc);
  return name ? clean(name, IMPORT_LIMITS.maxPlaceChars) : null;
}

type Accumulator = {
  events: NormalizedEvent[];
  seen: Set<string>;
  skipped: SkippedEvent[];
  skippedCounts: Partial<Record<SkipReason, number>>;
  unreadableUids: string[];
  complete: boolean;
  total: number;
};

function skip(acc: Accumulator, uid: string | null, reason: SkipReason, title?: string) {
  acc.skippedCounts[reason] = (acc.skippedCounts[reason] ?? 0) + 1;
  if (acc.skipped.length < MAX_SKIPPED_LISTED)
    acc.skipped.push({ uid, reason, ...(title ? { title } : {}) });
}

/** One page's events into the accumulator. Exported for tests. */
export function addPage(acc: Accumulator, doc: unknown, opts: DaySmartReadOptions): void {
  if (!isObject(doc) || !Array.isArray(doc.data)) {
    throw new ImportReadError('malformed', 'DaySmart sent a response that could not be read.');
  }
  const included: Included = new Map();
  if (Array.isArray(doc.included)) {
    for (const row of doc.included) {
      if (!isObject(row)) continue;
      const type = str(row.type);
      const id = str(row.id);
      if (type && id) included.set(`${type}:${id}`, row);
    }
  }

  for (const row of doc.data) {
    acc.total++;
    if (!isObject(row)) {
      skip(acc, null, 'missing_uid');
      continue;
    }
    const id = str(row.id);
    if (!id || !/^[A-Za-z0-9_-]{1,64}$/.test(id)) {
      skip(acc, null, 'missing_uid');
      continue;
    }
    const uid = `daysmart-event-${id}`;
    if (acc.seen.has(uid)) {
      skip(acc, uid, 'duplicate');
      continue;
    }
    acc.seen.add(uid);

    const a = isObject(row.attributes) ? row.attributes : {};
    const rel = isObject(row.relationships) ? row.relationships : {};
    const typeName = includedName(included, rel.eventType);
    const rawTitle = str(a.desc) ?? str(a.best_description) ?? typeName ?? '';
    const title = clean(rawTitle, IMPORT_LIMITS.maxTitleChars) || typeName || DEFAULT_TITLE;

    const times = eventTimes(a, opts.timeZone);
    if (!times) {
      // In DaySmart but unreadable: never treated as removed.
      if (acc.unreadableUids.length < MAX_UNREADABLE) acc.unreadableUids.push(uid);
      else acc.complete = false;
      skip(acc, uid, 'invalid_time', title);
      continue;
    }
    if (times.end.getTime() <= times.start.getTime()) {
      skip(acc, uid, 'non_positive_duration', title);
      continue;
    }
    if (times.end.getTime() - times.start.getTime() > IMPORT_LIMITS.maxEventMs) {
      skip(acc, uid, 'too_long', title);
      continue;
    }
    // The API filter already overlaps the window; the apply keeps only starts inside it.
    if (
      times.end.getTime() <= opts.windowStart.getTime() ||
      times.start.getTime() >= opts.windowEnd.getTime()
    )
      continue;

    if (acc.events.length >= IMPORT_LIMITS.maxEvents) {
      acc.complete = false;
      continue;
    }

    const place = includedName(included, rel.resource) ?? '';
    acc.events.push({
      uid,
      occurrenceStart: DAYSMART_OCCURRENCE_ANCHOR,
      start: times.start.toISOString(),
      end: times.end.toISOString(),
      title,
      place,
      allDay: false,
    });
  }
}

/** Is there a page after `page`? JSON:API links.next, else meta.page last-page, else a full page. */
export function hasNextPage(doc: unknown, page: number, rowsOnPage: number): boolean {
  if (!isObject(doc)) return false;
  const meta = isObject(doc.meta) && isObject(doc.meta.page) ? doc.meta.page : null;
  const last = meta ? Number(meta['last-page'] ?? meta.last_page ?? meta.lastPage) : NaN;
  if (Number.isFinite(last) && last > 0) return page < last;
  if (isObject(doc.links) && 'next' in doc.links) return Boolean(doc.links.next);
  return rowsOnPage >= DAYSMART_PAGE_SIZE;
}

export async function readDaySmart(
  creds: DaySmartCredentials,
  opts: DaySmartReadOptions,
  deps: DaySmartDeps,
): Promise<ReadResult> {
  if (!DAYSMART_COMPANY_RE.test(creds.company)) {
    throw new ImportReadError(
      'invalid_url',
      'The DaySmart company code can only use letters, numbers, - and _.',
    );
  }
  const now = deps.now ?? (() => Date.now());
  const sleep = deps.sleep ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  const deadline = now() + TOTAL_BUDGET_MS;

  async function call(
    req: Omit<HttpRequest, 'signal'>,
    during: 'sign-in' | 'read',
  ): Promise<string> {
    for (let attempt = 0; ; attempt++) {
      const left = deadline - now();
      if (left <= 0) throw new ImportReadError('timeout', 'DaySmart took too long to respond.');
      const ctl = new AbortController();
      const timer = setTimeout(() => ctl.abort(), Math.min(REQUEST_TIMEOUT_MS, left));
      let res: HttpResponse;
      try {
        res = await deps.http({ ...req, signal: ctl.signal });
      } catch {
        throw ctl.signal.aborted
          ? new ImportReadError('timeout', 'DaySmart took too long to respond.')
          : new ImportReadError('network', 'Could not connect to DaySmart.');
      } finally {
        clearTimeout(timer);
      }
      if (res.status === 429 && attempt === 0) {
        const wait = Number(res.headers.get('retry-after'));
        if (Number.isFinite(wait) && wait >= 0 && wait <= MAX_RETRY_AFTER_SECONDS) {
          await sleep(wait * 1000);
          continue;
        }
      }
      if (res.status < 200 || res.status >= 300) throw statusError(res.status, during);
      return readBody(res);
    }
  }

  // 1. Sign in.
  const tokenDoc = parseJson(
    await call(
      {
        method: 'POST',
        url: `${DAYSMART_API_BASE}/auth/token`,
        headers: {
          'Content-Type': 'application/json',
          Accept: 'application/json',
          'User-Agent': 'RecReports-DaySmart/1.0',
        },
        body: JSON.stringify({
          client_id: creds.apiKey,
          client_secret: creds.apiSecret,
          grant_type: 'client_credentials',
        }),
      },
      'sign-in',
    ),
  );
  const token = isObject(tokenDoc) ? str(tokenDoc.access_token) : null;
  if (!token || /\s/.test(token)) {
    throw new ImportReadError(
      'auth_failed',
      'DaySmart refused the API key or secret. Check them and the company code.',
    );
  }

  // 2. Page the events.
  const acc: Accumulator = {
    events: [],
    seen: new Set(),
    skipped: [],
    skippedCounts: {},
    unreadableUids: [],
    complete: true,
    total: 0,
  };
  for (let page = 1; ; page++) {
    if (page > DAYSMART_MAX_PAGES) {
      acc.complete = false;
      break;
    }
    const doc = parseJson(
      await call(
        {
          method: 'GET',
          url: eventsUrl(creds, opts, page),
          headers: {
            Authorization: `Bearer ${token}`,
            Accept: 'application/vnd.api+json',
            'User-Agent': 'RecReports-DaySmart/1.0',
          },
        },
        'read',
      ),
    );
    const rows = isObject(doc) && Array.isArray(doc.data) ? doc.data.length : 0;
    addPage(acc, doc, opts);
    if (!hasNextPage(doc, page, rows)) break;
  }

  const warnings: string[] = [];
  if (!acc.complete)
    warnings.push(
      'DaySmart returned more events than one sync reads, so only the first 5,000 were used.',
    );
  return {
    events: acc.events,
    skipped: acc.skipped,
    skippedCounts: acc.skippedCounts,
    warnings,
    complete: acc.complete,
    itemCount: acc.total,
    unreadableUids: acc.unreadableUids,
  };
}

/** Exported for tests. */
export function emptyAccumulator(): Accumulator {
  return {
    events: [],
    seen: new Set(),
    skipped: [],
    skippedCounts: {},
    unreadableUids: [],
    complete: true,
    total: 0,
  };
}
