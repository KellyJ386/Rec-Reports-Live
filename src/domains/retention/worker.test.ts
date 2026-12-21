import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import { buildHandlerRegistry } from '@/domains/workflows';
import { InMemoryDb } from '@/lib/cron/testing/in-memory-db';
import {
  AUDIT_DESTRUCTION_LINK,
  AUDIT_DESTRUCTION_TITLE,
  createAuditDestructionHandlers,
  type RetentionNotifier,
} from './worker';

const ctx: HandlerContext = { checkpoint: async () => {} };
type Note = Parameters<RetentionNotifier['createNotifications']>[0];

const EVENT: OutboxEvent = {
  id: 'ev1',
  organizationId: 'org-1',
  locationId: null,
  type: 'audit_destruction.approved_once',
  schemaVersion: 1,
  entityTable: 'audit_destructions',
  entityId: 'd1',
  payload: { destruction_id: 'd1' },
  correlationId: 'c1',
  attempts: 1,
};

function setup(recipients: { personId: string; reason: string }[]) {
  const notes: Note[] = [];
  const sent = new Set<string>();
  const handlers = createAuditDestructionHandlers({
    destructions: { recipients: async () => recipients },
    notifier: {
      createNotifications: async (input) => {
        notes.push(input);
        for (const p of input.personIds) sent.add(`${input.eventId}:${p}:${input.kind}`);
        return input.personIds.length;
      },
    },
  });
  return { notes, sent, run: () => handlers[0]!.handler.run(EVENT, ctx) };
}

describe('audit log deletion first-approval handler', () => {
  it('tells each named admin once, with a title that names nobody', async () => {
    const { notes, run } = setup([
      { personId: 'a2', reason: 'audit_log_admin' },
      { personId: 'a3', reason: 'audit_log_admin' },
      { personId: 'a2', reason: 'audit_log_admin' },
    ]);
    await run();
    expect(notes).toEqual([
      {
        eventId: 'ev1',
        personIds: ['a2', 'a3'],
        kind: 'audit_destruction_approved_once',
        title: AUDIT_DESTRUCTION_TITLE,
        body: null,
        linkPath: AUDIT_DESTRUCTION_LINK,
      },
    ]);
    expect(AUDIT_DESTRUCTION_TITLE).not.toMatch(/\d/);
  });

  it('sends nothing when nobody is named (no longer waiting)', async () => {
    const { notes, run } = setup([]);
    await run();
    expect(notes).toEqual([]);
  });

  it('is safe to run twice', async () => {
    const { sent, run } = setup([{ personId: 'a2', reason: 'audit_log_admin' }]);
    await run();
    await run();
    expect([...sent]).toEqual(['ev1:a2:audit_destruction_approved_once']);
  });

  it('is one handler in the drain registry', () => {
    const db = new InMemoryDb();
    const registry = buildHandlerRegistry({
      workflows: db,
      tasks: db,
      notifier: db,
      external: createAuditDestructionHandlers({
        destructions: { recipients: async () => [] },
        notifier: db,
      }),
    });
    expect((registry.get('audit_destruction.approved_once') ?? []).map((h) => h.name)).toEqual([
      'notify_audit_destruction_approved_once',
    ]);
  });
});
