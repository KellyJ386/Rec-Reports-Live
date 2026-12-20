// The short server cache in front of public_facility_schedule (Phase 8 review fix M1). Every page
// view, board refresh and feed poll of a public link would otherwise be one database call counted
// against the link's per-token limit, so one visitor (or a busy lobby) could keep the link on PT429
// for everyone. With this cache the database is called for a link at most about once per
// PUBLIC_CACHE_SECONDS per server instance, whatever the traffic.
//
// Two layers, both keyed by (a hash of the token, the kind, the space filter), never across tokens:
//   1. memory: this server instance, PUBLIC_CACHE_SECONDS, one load at a time per key (concurrent
//      visitors wait for the same load), at most MEMORY_ENTRIES keys;
//   2. shared: the Next.js data cache (unstable_cache; on Vercel the Runtime / Data cache of the
//      region, shared by every instance), revalidated after PUBLIC_CACHE_SECONDS.
// The shared cache serves a stale entry while it refreshes in the background, so every answer
// carries the time it was read from the database and an answer older than PUBLIC_MAX_AGE_SECONDS is
// never served: it is read again directly. So a link that is turned off or replaced stops working
// within PUBLIC_MAX_AGE_SECONDS (60 s) at most, usually within PUBLIC_CACHE_SECONDS.
//
// Only working answers and "this link does not work" are kept. "Slow down" and errors are never
// cached (the next visit asks again). The key never holds the token itself: it holds
// sha256('rec-reports-public-cache:' + token), which is not the token_hash stored in the database.
import { createHash } from 'node:crypto';
import type { PublicLinkKind, PublicSchedule } from './public-links';

export const PUBLIC_CACHE_SECONDS = 30;
export const PUBLIC_MAX_AGE_SECONDS = 60;
export const MEMORY_ENTRIES = 500;

export type PublicRead =
  | { status: 'ok'; data: PublicSchedule }
  | { status: 'not_found' }
  | { status: 'slow_down' }
  | { status: 'error' };

/** An answer that may be kept, with when it was read from the database (ms). */
export type StampedRead = {
  at: number;
  read: { status: 'ok'; data: PublicSchedule } | { status: 'not_found' };
};

export type PublicCacheKey = { token: string; kind: PublicLinkKind; spaceId: string | null };

/** The cache key of a token: never the token, and not the database's token_hash either. */
export function tokenCacheKey(token: string): string {
  return createHash('sha256').update(`rec-reports-public-cache:${token}`).digest('hex');
}

export function cacheId(key: PublicCacheKey): string {
  return `${tokenCacheKey(key.token)}|${key.kind}|${key.spaceId ?? ''}`;
}

/**
 * Thrown inside a shared-cache load for an answer the shared cache must not keep: slow down and
 * errors (never kept), and not found (kept only in this instance's memory).
 */
export class UncachedRead extends Error {
  constructor(readonly status: 'slow_down' | 'error' | 'not_found') {
    super(`public schedule read: ${status}`);
    this.name = 'UncachedRead';
  }
}

export type PublicCacheDeps = {
  now: () => number;
  /** The shared cache: a StampedRead, or throws UncachedRead (or anything, when it is unusable). */
  readShared: (key: PublicCacheKey) => Promise<StampedRead>;
  /** The database itself. */
  readDirect: (key: PublicCacheKey) => Promise<PublicRead>;
  memoryEntries?: number;
};

export function createPublicReadCache(deps: PublicCacheDeps) {
  const limit = deps.memoryEntries ?? MEMORY_ENTRIES;
  const memory = new Map<string, { until: number; value: StampedRead }>();
  const loading = new Map<string, Promise<PublicRead>>();
  const ttl = PUBLIC_CACHE_SECONDS * 1000;
  const maxAge = PUBLIC_MAX_AGE_SECONDS * 1000;

  function keep(id: string, value: StampedRead) {
    memory.delete(id);
    memory.set(id, { until: deps.now() + ttl, value });
    while (memory.size > limit) {
      const oldest = memory.keys().next().value;
      if (oldest === undefined) break;
      memory.delete(oldest);
    }
  }

  async function direct(id: string, key: PublicCacheKey): Promise<PublicRead> {
    const at = deps.now();
    const read = await deps.readDirect(key);
    if (read.status === 'ok' || read.status === 'not_found') keep(id, { at, read });
    return read;
  }

  async function load(id: string, key: PublicCacheKey): Promise<PublicRead> {
    let value: StampedRead;
    try {
      value = await deps.readShared(key);
    } catch (e) {
      if (e instanceof UncachedRead) {
        if (e.status === 'not_found') {
          const read: PublicRead = { status: 'not_found' };
          keep(id, { at: deps.now(), read });
          return read;
        }
        return { status: e.status };
      }
      // The shared cache is not usable here (no cache in this context, or it failed): the database.
      return direct(id, key);
    }
    if (deps.now() - value.at > maxAge) return direct(id, key);
    keep(id, value);
    return value.read;
  }

  return {
    async read(key: PublicCacheKey): Promise<PublicRead> {
      const id = cacheId(key);
      const now = deps.now();
      const hit = memory.get(id);
      if (hit && hit.until > now && now - hit.value.at <= maxAge) return hit.value.read;
      const pending = loading.get(id);
      if (pending) return pending;
      const p = load(id, key).finally(() => loading.delete(id));
      loading.set(id, p);
      return p;
    },
    /** For tests. */
    size: () => memory.size,
  };
}
