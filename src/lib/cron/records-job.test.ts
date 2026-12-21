// The records cron job (slices 7b and 7c): one call to each service_role expiry sweep, counts only
// in the answer, and the two expiry handlers in the drain registry. Run through the real route.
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
      throw new Error('the records job must not read or write tables');
    },
  }),
}));

import { GET, maxDuration } from '@/app/api/cron/records/route';
import { buildHandlerRegistry } from '@/domains/workflows';
import { createQualificationExpiryHandlers } from '@/domains/staffing';
import { createDocumentExpiryHandlers } from '@/domains/documents';
import { MAX_DURATION_SECONDS, RECORDS_SWEEP_LIMIT } from './budget';
import { InMemoryDb } from './testing/in-memory-db';

const SECRET = 'a-long-random-test-secret-value-0123456789';
const request = (authorization?: string) =>
  new Request('http://localhost/api/cron/records', {
    headers: authorization === undefined ? {} : { authorization },
  });

beforeEach(() => {
  calls.length = 0;
  results = {};
  process.env.CRON_SECRET = SECRET;
  vi.spyOn(console, 'log').mockImplementation(() => undefined);
});

describe('/api/cron/records', () => {
  it('answers 401 and touches nothing without the secret', async () => {
    for (const header of [undefined, 'Bearer wrong']) {
      expect((await GET(request(header))).status).toBe(401);
    }
    expect(calls).toHaveLength(0);
  });

  it('keeps the same time budget as the other routes', () => {
    expect(maxDuration).toBe(MAX_DURATION_SECONDS);
    expect(RECORDS_SWEEP_LIMIT).toBeGreaterThan(0);
    expect(RECORDS_SWEEP_LIMIT).toBeLessThanOrEqual(5000);
  });

  it('runs both sweeps once and answers with counts only', async () => {
    results = {
      emit_qualification_expiry_reminders: { data: 4, error: null },
      emit_document_expiry_reminders: { data: 2, error: null },
    };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({
      ok: true,
      job: 'records',
      qualifications: 4,
      documents: 2,
    });
    expect(calls.map((c) => c.name).sort()).toEqual([
      'emit_document_expiry_reminders',
      'emit_qualification_expiry_reminders',
    ]);
    for (const c of calls) expect(c.args).toEqual({ p_limit: RECORDS_SWEEP_LIMIT });
  });

  it('still runs the document sweep when the certification sweep fails, then answers 500 with a class only', async () => {
    results = {
      emit_qualification_expiry_reminders: {
        data: null,
        error: { code: '57014', message: 'timeout for person@example.com' },
      },
    };
    const res = await GET(request(`Bearer ${SECRET}`));
    expect(res.status).toBe(500);
    const text = JSON.stringify(await res.json());
    expect(text).toContain('code_57014');
    expect(text).not.toContain('person@example.com');
    expect(calls.map((c) => c.name)).toContain('emit_document_expiry_reminders');
  });
});

describe('expiry events in the handler registry', () => {
  it('runs one notification handler per type', () => {
    const db = new InMemoryDb();
    const port = {
      emitReminders: async () => 0,
      recipients: async () => [],
      place: async () => null,
    };
    const registry = buildHandlerRegistry({
      workflows: db,
      tasks: db,
      notifier: db,
      external: [
        ...createQualificationExpiryHandlers({ expiry: port, notifier: db }),
        ...createDocumentExpiryHandlers({ expiry: port, notifier: db }),
      ],
    });
    const names = (type: string) => (registry.get(type) ?? []).map((h) => h.name);
    expect(names('qualification.expiring')).toEqual(['notify_qualification_expiring']);
    expect(names('document.expiring')).toEqual(['notify_document_expiring']);
  });
});
