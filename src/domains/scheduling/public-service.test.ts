import { beforeEach, describe, expect, it, vi } from 'vitest';

const rpc = vi.fn();
vi.mock('@/lib/supabase/anon', () => ({ createAnonClient: () => ({ rpc }) }));

type Options = { revalidate?: number | false; tags?: string[] };
const calls: { keyParts: string[]; options: Options }[] = [];
const store = new Map<string, unknown>();
vi.mock('next/cache', () => ({
  unstable_cache: (cb: () => Promise<unknown>, keyParts: string[], options: Options) => {
    calls.push({ keyParts, options });
    return async () => {
      const id = keyParts.join('|');
      if (store.has(id)) return store.get(id);
      const v = await cb(); // a throw is not stored, as in unstable_cache
      store.set(id, v);
      return v;
    };
  },
}));

const { getPublicSchedule } = await import('./public-service');

const TOKEN = 'Q'.repeat(43);
const answer = {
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

beforeEach(() => {
  rpc.mockReset();
  calls.length = 0;
  store.clear();
});

describe('getPublicSchedule through the shared cache', () => {
  it('keys the shared cache by a hash of the token, the kind and the space; 30 s', async () => {
    rpc.mockResolvedValue({ data: answer, error: null, status: 200 });
    const r = await getPublicSchedule(TOKEN, 'board');
    expect(r.status).toBe('ok');
    expect(calls[0]?.options.revalidate).toBe(30);
    expect(calls[0]?.keyParts.join('|')).not.toContain(TOKEN);
    expect(calls[0]?.keyParts.slice(-2)).toEqual(['board', '']);
    expect(rpc).toHaveBeenCalledWith('public_facility_schedule', {
      p_token: TOKEN,
      p_kind: 'board',
      p_space_id: null,
    });
  });

  it('PT429 comes back as slow_down and is not stored', async () => {
    const token = 'R'.repeat(43);
    rpc.mockResolvedValueOnce({ data: null, error: { code: 'PT429' }, status: 429 });
    expect((await getPublicSchedule(token, 'schedule')).status).toBe('slow_down');
    expect(store.size).toBe(0);
    rpc.mockResolvedValueOnce({ data: answer, error: null, status: 200 });
    expect((await getPublicSchedule(token, 'schedule')).status).toBe('ok');
  });

  it('a malformed token never reaches the database or the cache', async () => {
    expect((await getPublicSchedule('short', 'feed')).status).toBe('not_found');
    expect(rpc).not.toHaveBeenCalled();
    expect(calls).toHaveLength(0);
  });
});
