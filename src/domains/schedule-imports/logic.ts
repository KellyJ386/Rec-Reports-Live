// Pure helpers for outside schedule imports: secret masking and scrubbing, link clean-up,
// staleness, and plain wording. Nothing here may put a feed link, a key or a secret into text
// that is stored, shown or logged: errors are worded from their CODE, never from their message.
import { FetchError, normalizeHttpsUrl, type UrlCheck } from '@/lib/net/pinned-fetch-core';

import {
  IMPORT_LIMITS,
  ImportReadError,
  type ApplyCounts,
  type ApplyRefusal,
  type ImportErrorCode,
  type Provider,
} from './types';

export const MAX_FEED_URL_CHARS = 2000;

// ---- Feed link ------------------------------------------------------------------------------

/**
 * A feed link the admin typed, ready to save or fetch: `webcal://` and `webcals://` (what
 * calendar apps copy) become `https://`; https only, port 443, no user name or password, no
 * spaces or control characters, at most 2,000 characters. Error text never echoes the link.
 */
export function normalizeFeedUrl(raw: string): UrlCheck {
  const typed = (raw ?? '').trim();
  if (!typed) return { ok: false, error: 'Enter the feed link.' };
  if (typed.length > MAX_FEED_URL_CHARS) return { ok: false, error: 'That link is too long.' };
  if (/[\s\u0000-\u001f\u007f-\u009f]/.test(typed)) {
    return { ok: false, error: 'The feed link cannot have spaces or hidden characters.' };
  }
  const rewritten = typed.replace(/^webcals?:\/\//i, 'https://');
  if (!/^https:\/\//i.test(rewritten)) {
    return { ok: false, error: 'The feed link must start with https:// (or webcal://).' };
  }
  const checked = normalizeHttpsUrl(rewritten);
  if (!checked.ok) {
    return {
      ok: false,
      error: checked.error
        .replace(/address/g, 'feed link')
        .replace('Enter a feed link.', 'Enter the feed link.'),
    };
  }
  if (checked.url.length > MAX_FEED_URL_CHARS)
    return { ok: false, error: 'That link is too long.' };
  return checked;
}

// ---- Masking for display ----------------------------------------------------------------------

const ELLIPSIS = '\u2026';
/** The last characters of a secret are shown only when enough of it stays hidden. */
const MIN_HIDDEN_CHARS = 4;

/**
 * A feed link for display: scheme and host, an ellipsis, and the last 4 characters of what
 * follows the host ("https://calendar.google.com/…a1b2"). When the rest is too short to hide
 * anything, only the ellipsis is shown.
 */
export function maskFeedUrl(url: string): string {
  let origin: string;
  let rest: string;
  try {
    const u = new URL(url);
    origin = `${u.protocol}//${u.host}`;
    rest = `${u.pathname === '/' ? '' : u.pathname}${u.search}`;
  } catch {
    return ELLIPSIS;
  }
  const tail = rest.length >= 4 + MIN_HIDDEN_CHARS ? rest.slice(-4) : '';
  return `${origin}/${ELLIPSIS}${tail}`;
}

/** An API key or secret for display: an ellipsis and its last 4 characters (none if it is short). */
export function maskKey(key: string): string {
  const k = key.trim();
  return `${ELLIPSIS}${k.length >= 4 + MIN_HIDDEN_CHARS ? k.slice(-4) : ''}`;
}

const MIN_SCRUB_CHARS = 6;

/**
 * Remove secrets from text before it is stored, shown or logged: each given secret (and, for a
 * link, its host-less parts), any link-looking text, and long opaque tokens.
 */
export function scrubSecrets(
  text: string,
  secrets: ReadonlyArray<string | null | undefined> = [],
): string {
  let out = text ?? '';
  const needles = new Set<string>();
  for (const s of secrets) {
    // A one-letter "secret" would shred the sentence; real keys and links are far longer.
    if (!s || s.length < MIN_SCRUB_CHARS) continue;
    needles.add(s);
    try {
      const u = new URL(s);
      needles.add(u.href);
      if (u.search.length > 1) needles.add(u.search);
      if (u.pathname.length > 1) needles.add(u.pathname);
      for (const seg of u.pathname.split('/')) if (seg.length >= 8) needles.add(seg);
      for (const [, v] of u.searchParams) if (v.length >= 6) needles.add(v);
    } catch {
      // not a link; the raw string above is still removed
    }
  }
  for (const n of [...needles].sort((a, b) => b.length - a.length)) {
    out = out.split(n).join('[removed]');
  }
  out = out.replace(/\b(?:https?|webcals?):\/\/\S+/gi, '[removed]');
  out = out.replace(/\b[A-Za-z0-9_-]{24,}\b/g, '[removed]');
  return out;
}

// ---- Staleness --------------------------------------------------------------------------------

/** No success in this long means a feed or DaySmart source is stale. */
export const STALE_AFTER_MS = 6 * 60 * 60 * 1000;

/**
 * True when a feed or DaySmart source has not synced successfully in the last 6 hours (a source
 * that never has is stale too). A `file` source is never stale: a person uploads it.
 */
export function isStale(
  source: { provider: Provider; lastSyncedAt: string | null },
  now: Date,
): boolean {
  if (source.provider === 'file') return false;
  if (!source.lastSyncedAt) return true;
  const t = Date.parse(source.lastSyncedAt);
  if (Number.isNaN(t)) return true;
  return now.getTime() - t > STALE_AFTER_MS;
}

// ---- Wording ----------------------------------------------------------------------------------

const WORDING: Record<ImportErrorCode, string> = {
  invalid_url: 'The feed link is not valid. Check it and try again.',
  blocked_address: "The feed's host could not be reached. Check the link.",
  dns_failed: "The feed's host could not be reached. Check the link.",
  too_many_redirects: 'The feed link sent us around in circles. Check the link.',
  redirect_invalid: 'The feed link sent us somewhere that is not allowed. Check the link.',
  http_status: 'The feed server did not give us the feed.',
  unsupported_encoding: 'The feed server sent a compressed response, which is not supported.',
  too_large: 'The feed is larger than the 5 MB limit.',
  timeout: 'The feed took too long to respond.',
  network: 'Could not connect to the feed.',
  not_calendar: 'That link did not return an iCalendar (.ics) feed.',
  malformed: 'The file or feed could not be read.',
  invalid_timezone: "The location's time zone is not valid. Ask an administrator to check it.",
  bad_file: 'The file could not be read. Check its columns.',
  auth_failed: 'DaySmart refused the sign-in. Check the API key, the secret and the company code.',
  no_secret: 'No feed link or key is saved for this source yet.',
  no_file: 'Choose a file to import.',
  unexpected:
    'The sync failed unexpectedly. An administrator can see the details in the server log.',
};

/** Plain wording for one error code. Never contains a link, key or address. */
export function wordingFor(code: ImportErrorCode): string {
  return WORDING[code];
}

/**
 * The text to store and show for any failure, worded from the error's code alone (a network or
 * parser error message can embed the link, an address or a key). `invalid_url` and `http_status`
 * may add what is safe: the link policy's own sentence and the HTTP status number.
 */
export function describeImportError(e: unknown): string {
  let text: string;
  if (e instanceof FetchError) {
    switch (e.code) {
      case 'invalid_url':
        text = scrubSecrets(e.message);
        break;
      case 'http_status':
        text = e.status ? `The feed server answered with status ${e.status}.` : WORDING.http_status;
        break;
      case 'rejected':
      case 'interrupted':
        text = WORDING.network;
        break;
      case 'redirect_unparseable':
        text = WORDING.redirect_invalid;
        break;
      default:
        text = WORDING[e.code];
    }
  } else if (e instanceof ImportReadError) {
    // The readers write fixed, specific messages that never include what they read; the code
    // wording is the fallback for an empty message.
    text = scrubSecrets(e.message) || WORDING[e.code];
  } else {
    text = WORDING.unexpected;
  }
  return text.slice(0, IMPORT_LIMITS.maxErrorChars);
}

/** "This sync would remove N of M upcoming bookings. Check the feed, or confirm to remove them." */
export function massRemovalMessage(wouldRemove: number, upcoming: number): string {
  return `This sync would remove ${wouldRemove} of ${upcoming} upcoming bookings. Check the feed, or confirm to remove them.`;
}

export const EMPTY_FEED_MESSAGE =
  'The feed came back empty, so nothing was changed. Check the feed, or archive the source to remove its bookings.';

/** The words for a refusal from `apply_import_run`. */
export function describeRefusal(r: ApplyRefusal): string {
  if (r.refused === 'empty_feed') return EMPTY_FEED_MESSAGE;
  return massRemovalMessage(r.wouldRemove ?? 0, r.upcoming ?? 0);
}

const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;

/** "Synced 12 events: 2 added, 1 updated, 0 removed." */
export function describeCounts(c: ApplyCounts): string {
  const parts = [`${c.inserted} added`, `${c.updated} updated`, `${c.removed} removed`];
  if (c.skipped > 0) parts.push(`${c.skipped} skipped`);
  if (c.clashes > 0) parts.push(`${plural(c.clashes, 'clash', 'clashes')}`);
  return `Synced ${plural(c.eventsSeen, 'event')}: ${parts.join(', ')}.`;
}

/** What a person sees when `start_import_run` did not start a run. */
export function describeNotStarted(
  status: 'locked' | 'inactive' | 'not_found' | 'no_secret' | 'rate_limited',
  retryAfterSeconds?: number,
): string {
  switch (status) {
    case 'locked':
      return 'A sync is already running for this source. Check back in a few minutes.';
    case 'inactive':
      return 'This source is paused or archived. Turn it on to sync.';
    case 'not_found':
      return 'That source could not be found.';
    case 'no_secret':
      return WORDING.no_secret;
    case 'rate_limited':
      return retryAfterSeconds
        ? `Synced a moment ago. You can sync again in ${plural(retryAfterSeconds, 'second')}.`
        : 'Synced a moment ago. Try again in a couple of minutes.';
  }
}

/** Warnings as the database stores them: at most 20, each at most 200 characters. */
export function capWarnings(warnings: readonly string[]): string[] {
  return warnings
    .slice(0, IMPORT_LIMITS.maxWarnings)
    .map((w) => Array.from(w).slice(0, IMPORT_LIMITS.maxWarningChars).join(''));
}

// ---- The schedule banner and the source list ------------------------------------------------

/** "just now", "3 hours ago", "2 days ago" (plain, rounded down). */
export function timeAgo(iso: string | null, nowMs: number): string {
  if (!iso) return 'never';
  const t = Date.parse(iso);
  if (Number.isNaN(t)) return 'never';
  const minutes = Math.max(0, Math.floor((nowMs - t) / 60_000));
  if (minutes < 2) return 'just now';
  if (minutes < 60) return `${minutes} minutes ago`;
  const hours = Math.floor(minutes / 60);
  if (hours < 48) return hours === 1 ? '1 hour ago' : `${hours} hours ago`;
  return `${Math.floor(hours / 24)} days ago`;
}

type BannerRow = {
  provider: string;
  status: string;
  last_synced_at: string | null;
  last_status: string | null;
  stale: boolean;
};

export type ImportBanner = { tone: 'failed' | 'stale'; message: string };

/**
 * The banner on /app/facility from `import_schedule_status`: "Schedule import failed. An admin
 * can check it." when a running source's last sync failed or was refused, else "Imported schedule
 * last updated <time ago>" when one is stale. Null when all is well. Paused sources are ignored.
 * It names no source, link or error text.
 */
export function importBanner(rows: readonly BannerRow[], nowMs: number): ImportBanner | null {
  const live = rows.filter((r) => r.status === 'active');
  if (live.some((r) => r.last_status === 'failed' || r.last_status === 'refused')) {
    return { tone: 'failed', message: 'Schedule import failed. An admin can check it.' };
  }
  const stale = live.filter((r) => r.stale);
  if (stale.length === 0) return null;
  // The oldest success among the stale sources (a source that never synced counts as never).
  const times = stale.map((r) => (r.last_synced_at ? Date.parse(r.last_synced_at) : Number.NaN));
  const oldest = times.some(Number.isNaN)
    ? null
    : new Date(Math.min(...(times as number[]))).toISOString();
  return {
    tone: 'stale',
    message: `Imported schedule last updated ${timeAgo(oldest, nowMs)}.`,
  };
}

/** A source's state in a list: "Paused", "Failing", "Stale" or "Working"; "Not run yet" before a first run. */
export function sourceState(
  s: {
    status: string;
    last_status: string | null;
    last_synced_at: string | null;
    provider: string;
  },
  nowMs: number,
): 'archived' | 'paused' | 'failing' | 'stale' | 'ok' | 'new' {
  if (s.status === 'archived') return 'archived';
  if (s.status === 'paused') return 'paused';
  if (s.last_status === 'failed' || s.last_status === 'refused') return 'failing';
  if (s.last_status === null && s.last_synced_at === null) return 'new';
  if (
    isStale({ provider: s.provider as Provider, lastSyncedAt: s.last_synced_at }, new Date(nowMs))
  ) {
    return 'stale';
  }
  return 'ok';
}
