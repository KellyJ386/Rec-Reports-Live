// The public views' one read: public_facility_schedule, called as anon (no session) with the link
// token, behind the short server cache in ./public-cache (review fix M1: database calls per link
// are bounded whatever the traffic; a turned-off or replaced link stops within 60 s). Never logs
// the token or the answer. A wrong, rotated or turned-off token, a token of another kind, an
// archived location, the module switched off and a space filter that is not the location's all
// come back as `not_found`, so a page cannot tell them apart either.
import { unstable_cache } from 'next/cache';
import { createAnonClient } from '@/lib/supabase/anon';
import { isTokenShape, parsePublicSchedule, type PublicLinkKind } from './public-links';
import {
  createPublicReadCache,
  PUBLIC_CACHE_SECONDS,
  tokenCacheKey,
  UncachedRead,
  type PublicCacheKey,
  type PublicRead,
  type StampedRead,
} from './public-cache';

export type { PublicRead } from './public-cache';

/** The database itself, every time. */
async function readDatabase(key: PublicCacheKey): Promise<PublicRead> {
  const supabase = createAnonClient();
  const { data, error, status } = await supabase.rpc('public_facility_schedule', {
    p_token: key.token,
    p_kind: key.kind,
    p_space_id: key.spaceId,
  });
  if (error) {
    if (error.code === 'PT429' || status === 429) return { status: 'slow_down' };
    console.error('public schedule read failed', error.code ?? '');
    return { status: 'error' };
  }
  if (data === null) return { status: 'not_found' };
  const parsed = parsePublicSchedule(data);
  if (!parsed) {
    console.error('public schedule answer was not in the expected shape');
    return { status: 'error' };
  }
  return { status: 'ok', data: parsed };
}

/**
 * The shared server cache (Next.js data cache; Vercel's Runtime / Data cache, on every plan). One
 * entry per (token key, kind, space): the token itself is not in the key, only tokenCacheKey of
 * it. Only an "ok" answer is stored there: "not found", "slow down" and errors are thrown.
 */
function readShared(key: PublicCacheKey): Promise<StampedRead> {
  const cached = unstable_cache(
    async (): Promise<StampedRead> => {
      const at = Date.now();
      const read = await readDatabase(key);
      // A wrong or turned-off token is not stored in the shared cache either, so made-up tokens
      // cannot fill it or spend its write allowance; the per-instance memory still keeps it.
      if (read.status !== 'ok') throw new UncachedRead(read.status);
      return { at, read };
    },
    ['public-facility-schedule', 'v1', tokenCacheKey(key.token), key.kind, key.spaceId ?? ''],
    { revalidate: PUBLIC_CACHE_SECONDS },
  );
  return cached();
}

const cache = createPublicReadCache({
  now: () => Date.now(),
  readShared,
  readDirect: readDatabase,
});

export async function getPublicSchedule(
  token: string,
  kind: PublicLinkKind,
  spaceId: string | null = null,
): Promise<PublicRead> {
  if (!isTokenShape(token)) return { status: 'not_found' };
  return cache.read({ token, kind, spaceId });
}
