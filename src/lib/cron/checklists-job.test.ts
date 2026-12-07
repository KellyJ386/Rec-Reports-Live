// The checklists cron job: generates runs 24 hours ahead, then marks missed runs, using only the
// two service_role worker functions. Run through the real route handler.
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
      throw new Error('the checklist job must not read or write tables');
    },
  }),
}));

import { GET, maxDuration } from '@/app/api/cron/checklists/route';
import { CHECKLIST_HORIZON_HOURS, MAX_DURATION_SECONDS } from './budget';

const SECRET = 'a-long-random-test-secret-value-0123456789';
const request = (authorization?: string) =>
  new Request('http://localhost/api/cron/checklists', {
    headers: authorization === undefined ? {} : { authorization },
  });

beforeEach(() => {
  calls.length = 0;
  results = {};
  process.env.CRON_SECRET = SECRET;
  vi.spyOn(console, 'log').mockImplementation(() => undefined);
});

describe('/api/cron/checklists', () => {
  it('answers 401 and touches nothing without the secret', async () => {
    for (const header of [undefined, 'Bearer wrong', 'Bearer ']) {
      expect((await GET(request(header))).status).toBe(401);
    }
    expect(calls).toHaveLength(0);
  });

  it('keeps the same time budget as the other routes and a 24 hour horizon', () => {
    expect(maxDuration).toBe(MAX_DURATION_SECONDS);
    expect(CHECKLIST_HORIZON_HOURS).toBe(24);
  });

  it('generates 24 hours ahead, then marks missed runs, and answers with counts only', async () => {
    results = {
      generate_checklist_runs: { data: 5, error: null },
      mark_missed_checklist_runs: { data: 2, error: null },
    };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(200);
    expect(res.headers.get('cache-control')).toContain('no-store');
    expect(await res.json()).toMatchObject({
      ok: true,
      job: 'checklists',
      generated: 5,
      missed: 2,
    });
    expect(calls).toEqual([
      { name: 'generate_checklist_runs', args: { p_horizon_hours: 24 } },
      { name: 'mark_missed_checklist_runs', args: undefined },
    ]);
  });

  it('still marks missed runs when generating fails, and answers 500 with a class only', async () => {
    results = {
      generate_checklist_runs: {
        data: null,
        error: { code: '57014', message: 'timeout for person@example.com' },
      },
      mark_missed_checklist_runs: { data: 1, error: null },
    };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(500);
    const text = JSON.stringify(await res.json());
    expect(text).toContain('code_57014');
    expect(text).not.toContain('person@example.com');
    expect(calls.map((c) => c.name)).toEqual([
      'generate_checklist_runs',
      'mark_missed_checklist_runs',
    ]);
  });

  it('is safe to call twice: each call only reports what the database wrote', async () => {
    results = {
      generate_checklist_runs: { data: 0, error: null },
      mark_missed_checklist_runs: { data: 0, error: null },
    };
    const a = await (await GET(request(`Bearer ${SECRET}`))).json();
    const b = await (await GET(request(`Bearer ${SECRET}`))).json();
    expect(a).toMatchObject({ generated: 0, missed: 0 });
    expect(b).toMatchObject({ generated: 0, missed: 0 });
  });
});
