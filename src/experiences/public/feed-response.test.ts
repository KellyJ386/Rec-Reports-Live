import { describe, expect, it } from 'vitest';
import { feedResponse } from './feed-response';

describe('feedResponse', () => {
  it('serves the feed as text/calendar with short private caching', async () => {
    const r = feedResponse({ status: 'ok', body: 'BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n' });
    expect(r.status).toBe(200);
    expect(r.headers.get('content-type')).toBe('text/calendar; charset=utf-8');
    expect(r.headers.get('cache-control')).toBe('private, max-age=300');
    expect(r.headers.get('x-robots-tag')).toContain('noindex');
    expect(r.headers.get('referrer-policy')).toBe('no-referrer');
    expect(await r.text()).toContain('BEGIN:VCALENDAR');
  });
  it('answers 404, 429 and 503 without caching', () => {
    expect(feedResponse({ status: 'not_found' }).status).toBe(404);
    const slow = feedResponse({ status: 'slow_down' });
    expect(slow.status).toBe(429);
    expect(slow.headers.get('retry-after')).toBe('60');
    expect(feedResponse({ status: 'error' }).status).toBe(503);
    for (const s of ['not_found', 'slow_down', 'error'] as const) {
      expect(feedResponse({ status: s }).headers.get('cache-control')).toBe('no-store');
    }
  });
});
