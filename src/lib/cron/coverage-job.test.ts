// The coverage cron job: one call to the service_role sweep, a count only in the answer. Run
// through the real route handler. The route was missing until Dec 20, 2026, so Supabase Cron got a
// 404 every 15 minutes and no coverage gap was ever announced.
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
      return results[name] ?? { data: 0, error: null };
    },
    from: () => {
      throw new Error('the coverage job must not read or write tables');
    },
  }),
}));

import { GET, maxDuration } from '@/app/api/cron/coverage/route';
import { COVERAGE_WITHIN_HOURS, MAX_DURATION_SECONDS } from './budget';

const SECRET = 'a-long-random-test-secret-value-0123456789';
const request = (authorization?: string) =>
  new Request('http://localhost/api/cron/coverage', {
    headers: authorization === undefined ? {} : { authorization },
  });

beforeEach(() => {
  calls.length = 0;
  results = {};
  process.env.CRON_SECRET = SECRET;
  vi.spyOn(console, 'log').mockImplementation(() => undefined);
});

describe('/api/cron/coverage', () => {
  it('answers 401 and touches nothing without the secret', async () => {
    for (const header of [undefined, 'Bearer wrong', 'Bearer ']) {
      expect((await GET(request(header))).status).toBe(401);
    }
    expect(calls).toHaveLength(0);
  });

  it('keeps the same time budget as the other routes', () => {
    expect(maxDuration).toBe(MAX_DURATION_SECONDS);
  });

  it('runs the sweep once and answers with a count only', async () => {
    results = { emit_coverage_gap_events: { data: 2, error: null } };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(200);
    expect(res.headers.get('cache-control')).toContain('no-store');
    expect(await res.json()).toMatchObject({ ok: true, job: 'coverage', emitted: 2 });
    expect(calls).toEqual([
      { name: 'emit_coverage_gap_events', args: { p_within: `${COVERAGE_WITHIN_HOURS} hours` } },
    ]);
  });

  it('answers 500 with an error class only when the sweep fails', async () => {
    results = {
      emit_coverage_gap_events: {
        data: null,
        error: { code: '57014', message: 'timeout for person@example.com' },
      },
    };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(500);
    const text = JSON.stringify(await res.json());
    expect(text).toContain('code_57014');
    expect(text).not.toContain('person@example.com');
  });
});
