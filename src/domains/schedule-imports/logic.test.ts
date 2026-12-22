import { describe, expect, it } from 'vitest';

import { FetchError } from '@/lib/net/pinned-fetch-core';

import {
  STALE_AFTER_MS,
  capWarnings,
  describeCounts,
  describeImportError,
  describeNotStarted,
  describeRefusal,
  importBanner,
  isStale,
  sourceState,
  timeAgo,
  maskFeedUrl,
  maskKey,
  massRemovalMessage,
  normalizeFeedUrl,
  scrubSecrets,
  wordingFor,
} from './logic';
import { ImportReadError, type ImportErrorCode } from './types';

const URL_SECRET =
  'https://calendar.example.com/ical/9f8e7d6c5b4a3210/private/basic.ics?token=abcdef123456';

describe('normalizeFeedUrl', () => {
  it('turns webcal:// and webcals:// into https://', () => {
    expect(normalizeFeedUrl('webcal://cal.example.com/a.ics')).toEqual({
      ok: true,
      url: 'https://cal.example.com/a.ics',
    });
    expect(normalizeFeedUrl(' WEBCALS://cal.example.com/a.ics ')).toEqual({
      ok: true,
      url: 'https://cal.example.com/a.ics',
    });
  });
  it('accepts https on 443 and drops the fragment', () => {
    expect(normalizeFeedUrl('https://cal.example.com:443/a.ics#x')).toEqual({
      ok: true,
      url: 'https://cal.example.com/a.ics',
    });
  });
  it('refuses http, other ports, credentials, internal names, spaces, control characters, and long links', () => {
    for (const bad of [
      '',
      'http://cal.example.com/a.ics',
      'ftp://cal.example.com/a.ics',
      'https://cal.example.com:8080/a.ics',
      'https://me:pw@cal.example.com/a.ics',
      'https://localhost/a.ics',
      'https://router.local/a.ics',
      'https://cal.example.com/a b.ics',
      'https://cal.example.com/a\u0007.ics',
      `https://cal.example.com/${'a'.repeat(2000)}`,
    ]) {
      const r = normalizeFeedUrl(bad);
      expect(r.ok, bad.slice(0, 40)).toBe(false);
      if (!r.ok) expect(r.error).not.toMatch(/cal\.example|me:pw|8080|router/);
    }
  });
});

describe('masking', () => {
  it('shows scheme and host, an ellipsis and the last 4 characters of the rest', () => {
    const masked = maskFeedUrl(URL_SECRET);
    expect(masked).toBe('https://calendar.example.com/\u20263456');
    expect(masked).not.toContain('abcdef');
    expect(masked).not.toContain('9f8e7d6c');
    expect(
      maskFeedUrl('https://calendar.google.com/calendar/ical/x%40y/private-a1b2/basic.ics'),
    ).toBe('https://calendar.google.com/\u2026.ics');
  });
  it('shows no tail when the rest is too short to hide anything, and survives junk', () => {
    expect(maskFeedUrl('https://cal.example.com/a.ics')).toBe('https://cal.example.com/\u2026');
    expect(maskFeedUrl('https://cal.example.com')).toBe('https://cal.example.com/\u2026');
    expect(maskFeedUrl('not a url')).toBe('\u2026');
  });
  it('masks a key to an ellipsis and its last 4 characters', () => {
    expect(maskKey('key-abcdef123456')).toBe('\u20263456');
    expect(maskKey('short')).toBe('\u2026');
    expect(maskKey('  key-abcdef123456  ')).toBe('\u20263456');
  });
});

describe('scrubSecrets', () => {
  it('removes the link, its parts, any link-looking text and long tokens', () => {
    const text = `failed for ${URL_SECRET} and /ical/9f8e7d6c5b4a3210/private/basic.ics token abcdef123456 also https://other.example/x?y=1 and ABCDEFGHIJKLMNOPQRSTUVWXYZ0123`;
    const out = scrubSecrets(text, [URL_SECRET]);
    for (const leak of [
      'calendar.example.com',
      '9f8e7d6c',
      'abcdef123456',
      'other.example',
      'ABCDEFGHIJKLMNOP',
    ]) {
      expect(out).not.toContain(leak);
    }
  });
  it('removes a plain secret', () => {
    expect(scrubSecrets('bad SECRET-key here', ['SECRET-key'])).toBe('bad [removed] here');
  });
});

describe('isStale', () => {
  const now = new Date('2027-03-05T12:00:00Z');
  const ago = (ms: number) => new Date(now.getTime() - ms).toISOString();
  it('is stale after 6 hours without a success, not before', () => {
    expect(isStale({ provider: 'ical_feed', lastSyncedAt: ago(STALE_AFTER_MS - 1000) }, now)).toBe(
      false,
    );
    expect(isStale({ provider: 'ical_feed', lastSyncedAt: ago(STALE_AFTER_MS) }, now)).toBe(false);
    expect(isStale({ provider: 'daysmart', lastSyncedAt: ago(STALE_AFTER_MS + 1000) }, now)).toBe(
      true,
    );
  });
  it('a feed that never synced is stale; a file source never is', () => {
    expect(isStale({ provider: 'ical_feed', lastSyncedAt: null }, now)).toBe(true);
    expect(isStale({ provider: 'file', lastSyncedAt: null }, now)).toBe(false);
    expect(isStale({ provider: 'file', lastSyncedAt: ago(STALE_AFTER_MS * 100) }, now)).toBe(false);
    expect(isStale({ provider: 'ical_feed', lastSyncedAt: 'garbage' }, now)).toBe(true);
  });
});

describe('error wording', () => {
  const fetchCodes = [
    'invalid_url',
    'blocked_address',
    'dns_failed',
    'too_many_redirects',
    'redirect_invalid',
    'redirect_unparseable',
    'http_status',
    'unsupported_encoding',
    'too_large',
    'timeout',
    'network',
    'interrupted',
    'rejected',
  ] as const;

  it('words every fetch error from its code and never repeats its message (which could hold a link)', () => {
    for (const code of fetchCodes) {
      // invalid_url alone shows its message: the link policy's own sentence, never the link.
      const message =
        code === 'invalid_url'
          ? 'The link must start with https://.'
          : `boom ${URL_SECRET} 10.0.0.5`;
      const e = new FetchError(code, message, code === 'http_status' ? 503 : undefined);
      const text = describeImportError(e);
      expect(text, code).toBeTruthy();
      expect(text, code).not.toMatch(/calendar\.example|10\.0\.0\.5|token|boom/);
      expect(text.length).toBeLessThanOrEqual(300);
    }
  });
  it('does not tell a person whether a blocked host exists', () => {
    expect(describeImportError(new FetchError('blocked_address', 'x'))).toBe(
      describeImportError(new FetchError('dns_failed', 'x')),
    );
  });
  it('names the status of an http failure', () => {
    expect(describeImportError(new FetchError('http_status', 'x', 404))).toBe(
      'The feed server answered with status 404.',
    );
  });
  it('words every import error code and scrubs anything link-like out of a reader message', () => {
    const codes: ImportErrorCode[] = [
      'invalid_url',
      'blocked_address',
      'dns_failed',
      'too_many_redirects',
      'redirect_invalid',
      'http_status',
      'unsupported_encoding',
      'too_large',
      'timeout',
      'network',
      'not_calendar',
      'malformed',
      'invalid_timezone',
      'bad_file',
      'auth_failed',
      'no_secret',
      'no_file',
      'unexpected',
    ];
    for (const c of codes) {
      expect(wordingFor(c), c).toMatch(/\S/);
      expect(wordingFor(c), c).not.toMatch(/https?:|webcal/i);
      expect(describeImportError(new ImportReadError(c, ''))).toBe(wordingFor(c));
    }
    expect(describeImportError(new ImportReadError('malformed', `oops ${URL_SECRET}`))).not.toMatch(
      /example/,
    );
  });
  it('an unknown error gets a fixed sentence, never its message', () => {
    const t = describeImportError(new Error(`getaddrinfo ENOTFOUND ${URL_SECRET}`));
    expect(t).toBe(wordingFor('unexpected'));
    expect(describeImportError('weird')).toBe(wordingFor('unexpected'));
  });
});

describe('messages', () => {
  it('words a mass removal exactly', () => {
    expect(massRemovalMessage(30, 40)).toBe(
      'This sync would remove 30 of 40 upcoming bookings. Check the feed, or confirm to remove them.',
    );
    expect(describeRefusal({ refused: 'mass_removal', wouldRemove: 30, upcoming: 40 })).toBe(
      massRemovalMessage(30, 40),
    );
    expect(describeRefusal({ refused: 'empty_feed' })).toMatch(/came back empty/);
  });
  it('summarises counts', () => {
    expect(
      describeCounts({
        eventsSeen: 12,
        inserted: 2,
        updated: 1,
        removed: 0,
        skipped: 0,
        clashes: 0,
      }),
    ).toBe('Synced 12 events: 2 added, 1 updated, 0 removed.');
    expect(
      describeCounts({
        eventsSeen: 1,
        inserted: 1,
        updated: 0,
        removed: 0,
        skipped: 3,
        clashes: 1,
      }),
    ).toBe('Synced 1 event: 1 added, 0 updated, 0 removed, 3 skipped, 1 clash.');
  });
  it('words a run that did not start', () => {
    expect(describeNotStarted('rate_limited', 90)).toMatch(/90 seconds/);
    expect(describeNotStarted('rate_limited')).toMatch(/couple of minutes/);
    for (const s of ['locked', 'inactive', 'not_found', 'no_secret'] as const)
      expect(describeNotStarted(s)).toMatch(/\S/);
  });
  it('caps warnings at 20 of 200 characters', () => {
    const w = capWarnings(Array.from({ length: 30 }, () => 'x'.repeat(250)));
    expect(w).toHaveLength(20);
    expect(w.every((x) => x.length === 200)).toBe(true);
  });
});

describe('importBanner, timeAgo and sourceState', () => {
  const now = Date.parse('2026-12-20T12:00:00Z');
  const ago = (h: number) => new Date(now - h * 3_600_000).toISOString();
  const row = (o: Partial<Parameters<typeof importBanner>[0][number]> = {}) => ({
    provider: 'ical_feed',
    status: 'active',
    last_synced_at: ago(1),
    last_status: 'ok',
    stale: false,
    ...o,
  });

  it('says nothing when all is well', () => {
    expect(importBanner([row()], now)).toBeNull();
    expect(importBanner([], now)).toBeNull();
  });
  it('a failed or refused last run wins over staleness', () => {
    const b = importBanner([row({ stale: true }), row({ last_status: 'refused' })], now);
    expect(b).toEqual({
      tone: 'failed',
      message: 'Schedule import failed. An admin can check it.',
    });
  });
  it('a stale source says how long ago, using the oldest success', () => {
    const b = importBanner(
      [row({ stale: true, last_synced_at: ago(7) }), row({ stale: true, last_synced_at: ago(30) })],
      now,
    );
    expect(b).toEqual({ tone: 'stale', message: 'Imported schedule last updated 30 hours ago.' });
  });
  it('a stale source that never synced says never', () => {
    expect(
      importBanner([row({ stale: true, last_synced_at: null, last_status: null })], now)?.message,
    ).toBe('Imported schedule last updated never.');
  });
  it('ignores paused sources', () => {
    expect(
      importBanner([row({ status: 'paused', stale: true, last_status: 'failed' })], now),
    ).toBeNull();
  });
  it('words time ago plainly', () => {
    expect(timeAgo(ago(0), now)).toBe('just now');
    expect(timeAgo(new Date(now - 5 * 60_000).toISOString(), now)).toBe('5 minutes ago');
    expect(timeAgo(ago(1), now)).toBe('1 hour ago');
    expect(timeAgo(ago(72), now)).toBe('3 days ago');
    expect(timeAgo(null, now)).toBe('never');
  });
  it('names a source state', () => {
    const s = (o: object) => ({
      status: 'active',
      last_status: 'ok',
      last_synced_at: ago(1),
      provider: 'ical_feed',
      ...o,
    });
    expect(sourceState(s({}), now)).toBe('ok');
    expect(sourceState(s({ last_synced_at: ago(9) }), now)).toBe('stale');
    expect(sourceState(s({ last_synced_at: ago(9), provider: 'file' }), now)).toBe('ok');
    expect(sourceState(s({ last_status: 'failed' }), now)).toBe('failing');
    expect(sourceState(s({ status: 'paused' }), now)).toBe('paused');
    expect(sourceState(s({ last_status: null, last_synced_at: null }), now)).toBe('new');
  });
});
