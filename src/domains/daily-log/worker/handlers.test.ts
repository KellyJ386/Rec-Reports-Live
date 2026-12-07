import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  HANDOFF_EVENT_TYPES,
  HANDOFF_TITLE,
  createHandoffHandlers,
  createHandoffNotifyHandler,
  handoffTitle,
} from './handlers';
import type { EventPlace, HandoffNotifier } from './types';

const ctx: HandlerContext = { checkpoint: async () => {} };
type Note = Parameters<HandoffNotifier['createNotifications']>[0];

function setup(
  people: string[],
  place: EventPlace | null = { locationName: 'Lakeside Pool', spaceName: 'Lap pool' },
) {
  const sent: Note[] = [];
  const seen = new Set<string>();
  const handler = createHandoffNotifyHandler({
    handoffs: {
      recipients: async () => people.map((personId) => ({ personId, reason: 'next_shift' })),
      place: async () => place,
    },
    notifier: {
      async createNotifications(n) {
        sent.push(n);
        let made = 0;
        for (const p of n.personIds) {
          const key = `${n.eventId}:${p}:${n.kind}`;
          if (!seen.has(key)) {
            seen.add(key);
            made++;
          }
        }
        return made;
      },
    },
  });
  // A hostile payload: nothing in it may reach a notification.
  const event = {
    id: 'evt-1',
    type: 'handoff.posted',
    payload: { entry_id: 'e1', location_id: 'l1', body: 'SECRET-BODY' },
  } as unknown as OutboxEvent;
  return { sent, seen, handler, event };
}

describe('handoff notify handler', () => {
  it('registers handoff.posted', () => {
    const pairs = createHandoffHandlers({
      handoffs: { recipients: async () => [], place: async () => null },
      notifier: { createNotifications: async () => 0 },
    });
    expect(pairs.map((p) => p.type)).toEqual(HANDOFF_EVENT_TYPES);
    expect(HANDOFF_EVENT_TYPES).toEqual(['handoff.posted']);
  });

  it('tells each recipient once, also when the event is retried', async () => {
    const { sent, seen, handler, event } = setup(['a', 'b', 'a']);
    await handler.run(event, ctx);
    await handler.run(event, ctx);
    expect(seen.size).toBe(2);
    expect(sent[0]?.personIds).toEqual(['a', 'b']);
    expect(sent[0]?.kind).toBe('handoff_posted');
  });

  it('names the location, with no body and a link to the log', async () => {
    const { sent, handler, event } = setup(['a']);
    await handler.run(event, ctx);
    expect(sent[0]).toMatchObject({
      title: 'Handoff posted at Lakeside Pool',
      body: null,
      linkPath: '/app/log',
    });
    expect(JSON.stringify(sent[0])).not.toMatch(/SECRET/);
  });

  it('falls back to a generic title without a place', async () => {
    const { sent, handler, event } = setup(['a'], null);
    await handler.run(event, ctx);
    expect(sent[0]?.title).toBe(HANDOFF_TITLE);
    expect(handoffTitle({ locationName: '  ', spaceName: null })).toBe(HANDOFF_TITLE);
    expect(handoffTitle({ locationName: 'x'.repeat(300), spaceName: null }).length).toBe(120);
  });

  it('does nothing without recipients', async () => {
    const { sent, handler, event } = setup([]);
    await handler.run(event, ctx);
    expect(sent).toHaveLength(0);
  });

  it('is part of the registry for handoff.posted', async () => {
    const { buildHandlerRegistry } = await import('@/domains/workflows');
    const registry = buildHandlerRegistry({
      workflows: {} as never,
      tasks: {} as never,
      notifier: {} as never,
      external: createHandoffHandlers({
        handoffs: { recipients: async () => [], place: async () => null },
        notifier: { createNotifications: async () => 0 },
      }),
    });
    expect(registry.get('handoff.posted')?.map((h) => h.name)).toEqual([
      'notify_handoff_recipients',
    ]);
  });
});
