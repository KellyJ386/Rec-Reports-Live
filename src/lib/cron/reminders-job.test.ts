// Recurring reminders share the task-overdue job: both sweeps run once through the real route
// handler, a failure of one never stops the other, and the drain registry holds one handler.
import { beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('server-only', () => ({}));
vi.mock('@/lib/supabase/server', () => ({ createClient: vi.fn() }));

const calls: { name: string; args: unknown }[] = [];
let results: Record<string, { data: unknown; error: { code: string; message: string } | null }> =
  {};
vi.mock('@/lib/supabase/admin', () => ({
  createAdminClient: () => ({
    rpc: async (name: string, args?: unknown) => {
      calls.push({ name, args });
      return results[name] ?? { data: 0, error: null };
    },
    from: () => {
      throw new Error('this job must not read or write tables');
    },
  }),
}));

import { GET } from '@/app/api/cron/task-overdue/route';
import { buildHandlerRegistry } from '@/domains/workflows';
import { createReminderHandlers } from '@/domains/reminders';
import { OVERDUE_SWEEP_LIMIT, REMINDER_SWEEP_LIMIT } from './budget';
import { InMemoryDb } from './testing/in-memory-db';

const SECRET = 'a-long-random-test-secret-value-0123456789';
const run = (authorization: string) =>
  GET(new Request('http://localhost/api/cron/task-overdue', { headers: { authorization } }));

beforeEach(() => {
  calls.length = 0;
  results = {};
  process.env.CRON_SECRET = SECRET;
  vi.spyOn(console, 'log').mockImplementation(() => undefined);
});

describe('/api/cron/task-overdue with reminders', () => {
  it('touches nothing without the secret', async () => {
    expect((await run('Bearer wrong')).status).toBe(401);
    expect(calls).toHaveLength(0);
  });

  it('runs both sweeps once and answers with counts only', async () => {
    results = {
      emit_overdue_task_events: { data: 2, error: null },
      emit_due_reminders: { data: 3, error: null },
    };
    const res = await run(`Bearer ${SECRET}`);
    expect(res.status).toBe(200);
    expect(await res.json()).toMatchObject({ ok: true, emitted: 2, reminders: 3 });
    expect(calls).toEqual([
      { name: 'emit_overdue_task_events', args: { p_limit: OVERDUE_SWEEP_LIMIT } },
      { name: 'emit_due_reminders', args: { p_limit: REMINDER_SWEEP_LIMIT } },
    ]);
  });

  it.each(['emit_overdue_task_events', 'emit_due_reminders'])(
    'still runs the other sweep when %s fails, then answers 500',
    async (broken) => {
      results = {
        [broken]: { data: null, error: { code: '57014', message: 'for person@example.com' } },
      };
      const res = await run(`Bearer ${SECRET}`);
      expect(res.status).toBe(500);
      expect(calls).toHaveLength(2);
      expect(JSON.stringify(await res.json())).not.toContain('person@example.com');
    },
  );

  it('has one handler for reminder.due', () => {
    const db = new InMemoryDb();
    const registry = buildHandlerRegistry({
      workflows: db,
      tasks: db,
      notifier: db,
      external: createReminderHandlers({
        reminders: {
          emitDue: async () => 0,
          recipients: async () => [],
          message: async () => null,
        },
        notifier: db,
      }),
    });
    expect((registry.get('reminder.due') ?? []).map((h) => h.name)).toEqual([
      'notify_reminder_due',
    ]);
  });
});
