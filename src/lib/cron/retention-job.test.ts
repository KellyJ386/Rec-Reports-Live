// The retention cron job: one call to the service_role function worker_run_retention with the
// bounded budget, counts only in the answer, and no table access. Run through the real route.
import { beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('server-only', () => ({}));
vi.mock('@/lib/supabase/server', () => ({ createClient: vi.fn() }));

type Call = { name: string; args: unknown };
const calls: Call[] = [];
let results: Record<string, { data: unknown; error: { code: string; message: string } | null }> =
  {};

vi.mock('@/lib/supabase/admin', () => ({
  createAdminClient: () => ({
    rpc: async (name: string, args?: unknown) => {
      calls.push({ name, args });
      return results[name] ?? { data: [], error: null };
    },
    from: () => {
      throw new Error('the retention job must not read or write tables');
    },
  }),
}));

import { GET, maxDuration } from '@/app/api/cron/retention/route';
import { MAX_DURATION_SECONDS, RETENTION_MAX_ROWS, RETENTION_MAX_SECONDS } from './budget';

const SECRET = 'a-long-random-test-secret-value-0123456789';
const request = (authorization?: string) =>
  new Request('http://localhost/api/cron/retention', {
    headers: authorization === undefined ? {} : { authorization },
  });

beforeEach(() => {
  calls.length = 0;
  results = {};
  process.env.CRON_SECRET = SECRET;
  vi.spyOn(console, 'log').mockImplementation(() => undefined);
});

describe('/api/cron/retention', () => {
  it('answers 401 and touches nothing without the secret', async () => {
    for (const header of [undefined, 'Bearer wrong', 'Bearer ']) {
      expect((await GET(request(header))).status).toBe(401);
    }
    expect(calls).toHaveLength(0);
  });

  it('stays inside the route and database limits', () => {
    expect(maxDuration).toBe(MAX_DURATION_SECONDS);
    expect(RETENTION_MAX_ROWS).toBeGreaterThan(0);
    expect(RETENTION_MAX_ROWS).toBeLessThanOrEqual(100_000);
    expect(RETENTION_MAX_SECONDS).toBeGreaterThan(0);
    expect(RETENTION_MAX_SECONDS).toBeLessThan(Math.min(50, MAX_DURATION_SECONDS));
  });

  it('runs once and answers with counts only', async () => {
    results = {
      worker_run_retention: {
        data: [{ batches: 2, archived: 30, purged: 30, queued: 1, failed: 1 }],
        error: null,
      },
    };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(200);
    expect(res.headers.get('cache-control')).toContain('no-store');
    expect(await res.json()).toMatchObject({
      ok: true,
      job: 'retention',
      batches: 2,
      archived: 30,
      purged: 30,
      queued: 1,
      failed: 1,
    });
    expect(calls).toEqual([
      {
        name: 'worker_run_retention',
        args: { p_max_rows: RETENTION_MAX_ROWS, p_max_seconds: RETENTION_MAX_SECONDS },
      },
    ]);
  });

  it('answers zeros when nothing was due', async () => {
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(await res.json()).toMatchObject({
      batches: 0,
      archived: 0,
      purged: 0,
      queued: 0,
      failed: 0,
    });
  });

  it('answers 500 with an error class only when the run fails', async () => {
    results = {
      worker_run_retention: {
        data: null,
        error: { code: '57014', message: 'timeout near person@example.com' },
      },
    };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(500);
    const text = JSON.stringify(await res.json());
    expect(text).toContain('code_57014');
    expect(text).not.toContain('person@example.com');
  });
});
