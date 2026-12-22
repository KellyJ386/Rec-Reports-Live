import { createHash } from 'node:crypto';
import { describe, expect, it, vi } from 'vitest';
import {
  cacheId,
  createPublicReadCache,
  PUBLIC_CACHE_SECONDS,
  PUBLIC_MAX_AGE_SECONDS,
  tokenCacheKey,
  UncachedRead,
  type PublicCacheKey,
  type PublicRead,
  type StampedRead,
} from './public-cache';
import type { PublicSchedule } from './public-links';

const T1 = 'A'.repeat(43);
const T2 = 'B'.repeat(43);
const data: PublicSchedule = {
  location: 'A1 Arena',
  time_zone: 'America/New_York',
  kind: 'board',
  from: '2026-12-20T05:00:00+00:00',
  to: '2026-12-27T05:00:00+00:00',
  generated_at: '2026-12-20T17:30:00+00:00',
  truncated: false,
  spaces: [],
  bookings: [],
};
const ok: PublicRead = { status: 'ok', data };
const key = (token = T1, spaceId: string | null = null): PublicCacheKey => ({
  token,
  kind: 'board',
  spaceId,
});

/** A shared cache stand-in that behaves like unstable_cache: fresh, then stale-while-revalidate. */
function setup(answer: () => PublicRead = () => ok) {
  let now = 1_000_000;
  const db = vi.fn(async (k: PublicCacheKey) => (void k, answer()));
  const store = new Map<string, StampedRead>();
  const shared = vi.fn(async (k: PublicCacheKey): Promise<StampedRead> => {
    const id = cacheId(k);
    const entry = store.get(id);
    const load = async () => {
      const at = now;
      const read = await db(k);
      if (read.status !== 'ok') throw new UncachedRead(read.status);
      const v = { at, read };
      store.set(id, v);
      return v;
    };
    if (!entry) return load();
    if (now - entry.at > PUBLIC_CACHE_SECONDS * 1000) void load().catch(() => {}); // background
    return entry;
  });
  const cache = createPublicReadCache({ now: () => now, readShared: shared, readDirect: db });
  return {
    cache,
    db,
    shared,
    store,
    advance: (s: number) => {
      now += s * 1000;
    },
  };
}

describe('public read cache (review fix M1)', () => {
  it('a burst of visits to one link is one database call', async () => {
    const s = setup();
    const reads = await Promise.all(Array.from({ length: 500 }, () => s.cache.read(key())));
    expect(reads.every((r) => r.status === 'ok')).toBe(true);
    expect(s.db).toHaveBeenCalledTimes(1);
    for (let i = 0; i < 100; i++) await s.cache.read(key());
    expect(s.db).toHaveBeenCalledTimes(1);
    expect(s.shared).toHaveBeenCalledTimes(1);
  });

  it('a steady stream of visits for 10 minutes reads the database about once per 30 s', async () => {
    const s = setup();
    for (let second = 0; second < 600; second++) {
      for (let i = 0; i < 20; i++) await s.cache.read(key());
      s.advance(1);
    }
    expect(s.db.mock.calls.length).toBeLessThanOrEqual(2 * (600 / PUBLIC_CACHE_SECONDS) + 1);
  });

  it('never shares an answer across tokens or space filters', async () => {
    const s = setup();
    await s.cache.read(key(T1));
    await s.cache.read(key(T2));
    await s.cache.read(key(T1, '22222222-2222-4222-8222-222222222222'));
    expect(s.db).toHaveBeenCalledTimes(3);
    expect(new Set(s.db.mock.calls.map((c) => c[0].token))).toEqual(new Set([T1, T2]));
  });

  it('the key never holds the token, nor the database token hash (sha256 of the token)', () => {
    const id = cacheId(key(T1));
    expect(id).not.toContain(T1);
    expect(tokenCacheKey(T1)).toMatch(/^[0-9a-f]{64}$/);
    expect(tokenCacheKey(T1)).not.toBe(tokenCacheKey(T2));
    expect(tokenCacheKey(T1)).not.toBe(createHash('sha256').update(T1).digest('hex'));
  });

  it('a turned-off link stops within 60 s, even when the shared cache serves stale', async () => {
    let on = true;
    const s = setup(() => (on ? ok : { status: 'not_found' }));
    expect((await s.cache.read(key())).status).toBe('ok');
    on = false;
    // No visit for a while: the shared entry is old. The next visit must not see it.
    s.advance(PUBLIC_MAX_AGE_SECONDS + 5);
    expect((await s.cache.read(key())).status).toBe('not_found');
  });

  it('within the cache time a turned-off link may still show, never past 60 s of visits', async () => {
    let on = true;
    const s = setup(() => (on ? ok : { status: 'not_found' }));
    await s.cache.read(key());
    on = false;
    let lastOk = 0;
    for (let second = 1; second <= 120; second++) {
      s.advance(1);
      if ((await s.cache.read(key())).status === 'ok') lastOk = second;
    }
    expect(lastOk).toBeLessThanOrEqual(PUBLIC_MAX_AGE_SECONDS);
  });

  it('never keeps "slow down" or an error: the next visit asks again', async () => {
    let answer: PublicRead = { status: 'slow_down' };
    const s = setup(() => answer);
    expect((await s.cache.read(key())).status).toBe('slow_down');
    answer = { status: 'error' };
    expect((await s.cache.read(key())).status).toBe('error');
    answer = ok;
    expect((await s.cache.read(key())).status).toBe('ok');
    expect(s.db).toHaveBeenCalledTimes(3);
  });

  it('keeps "this link does not work" for the cache time', async () => {
    const s = setup(() => ({ status: 'not_found' }));
    await s.cache.read(key());
    await s.cache.read(key());
    expect(s.db).toHaveBeenCalledTimes(1);
    // Only in this instance's memory: made-up tokens never fill the shared cache.
    expect(s.store.size).toBe(0);
  });

  it('falls back to the database when the shared cache is not usable', async () => {
    const db = vi.fn(async () => ok);
    const cache = createPublicReadCache({
      now: () => 5,
      readShared: async () => {
        throw new Error('Invariant: incrementalCache missing');
      },
      readDirect: db,
    });
    expect((await cache.read(key())).status).toBe('ok');
    await cache.read(key());
    expect(db).toHaveBeenCalledTimes(1);
  });

  it('holds at most the given number of keys in memory', async () => {
    let now = 0;
    const cache = createPublicReadCache({
      now: () => now,
      readShared: async () => ({ at: now, read: ok }),
      readDirect: async () => ok,
      memoryEntries: 3,
    });
    for (let i = 0; i < 10; i++) await cache.read(key(String(i).padStart(43, 'x')));
    now += 1;
    expect(cache.size()).toBe(3);
  });
});
