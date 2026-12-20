// The readings cron job (the missed-log watch): one call to the service_role sweep, counts only in
// the answer, and the three readings handlers in the drain registry. Run through the real route
// handler.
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
      throw new Error('the readings job must not read or write tables');
    },
  }),
}));

import { GET, maxDuration } from '@/app/api/cron/readings/route';
import { buildHandlerRegistry } from '@/domains/workflows';
import { createReadingsHandlers } from '@/domains/readings';
import { createTimeClockHandlers } from '@/domains/time-clock';
import { MAX_DURATION_SECONDS, READINGS_SWEEP_LIMIT } from './budget';
import { InMemoryDb } from './testing/in-memory-db';

const SECRET = 'a-long-random-test-secret-value-0123456789';
const request = (authorization?: string) =>
  new Request('http://localhost/api/cron/readings', {
    headers: authorization === undefined ? {} : { authorization },
  });

beforeEach(() => {
  calls.length = 0;
  results = {};
  process.env.CRON_SECRET = SECRET;
  vi.spyOn(console, 'log').mockImplementation(() => undefined);
});

describe('/api/cron/readings', () => {
  it('answers 401 and touches nothing without the secret', async () => {
    for (const header of [undefined, 'Bearer wrong', 'Bearer ']) {
      expect((await GET(request(header))).status).toBe(401);
    }
    expect(calls).toHaveLength(0);
  });

  it('keeps the same time budget as the other routes', () => {
    expect(maxDuration).toBe(MAX_DURATION_SECONDS);
    expect(READINGS_SWEEP_LIMIT).toBeGreaterThan(0);
    expect(READINGS_SWEEP_LIMIT).toBeLessThanOrEqual(5000);
  });

  it('runs the sweep once and answers with a count only', async () => {
    results = { flag_missed_readings: { data: 3, error: null } };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(200);
    expect(res.headers.get('cache-control')).toContain('no-store');
    expect(await res.json()).toMatchObject({ ok: true, job: 'readings', emitted: 3 });
    expect(calls).toEqual([
      { name: 'flag_missed_readings', args: { p_limit: READINGS_SWEEP_LIMIT } },
    ]);
  });

  it('answers 500 with an error class only when the sweep fails', async () => {
    results = {
      flag_missed_readings: {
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

describe('readings events in the handler registry', () => {
  it('runs one notification handler per type, beside the time clock handlers', () => {
    const db = new InMemoryDb();
    const registry = buildHandlerRegistry({
      workflows: db,
      tasks: db,
      notifier: db,
      external: [
        ...createTimeClockHandlers({
          timeClock: {
            flagExceptions: async () => 0,
            recipients: async () => [],
            place: async () => null,
          },
          notifier: db,
        }),
        ...createReadingsHandlers({
          readings: {
            flagMissed: async () => 0,
            recipients: async () => [],
            place: async () => null,
          },
          notifier: db,
        }),
      ],
    });
    const names = (type: string) => (registry.get(type) ?? []).map((h) => h.name);
    expect(names('reading.out_of_range')).toEqual(['notify_reading_out_of_range']);
    expect(names('reading.missed')).toEqual(['notify_reading_missed']);
    expect(names('checklist.missed')).toEqual(['notify_checklist_missed']);
    expect(names('shift.no_show')).toEqual(['notify_shift_no_show']);
  });
});
