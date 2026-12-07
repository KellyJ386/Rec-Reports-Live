import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  OVER_CAPACITY_EVENT_TYPES,
  createOverCapacityHandlers,
  createOverCapacityNotifyHandler,
  overCapacityTitle,
} from './handlers';
import type { CountPlace, OverCapacityNotifier } from './types';

const ctx: HandlerContext = { checkpoint: async () => {} };
type Note = Parameters<OverCapacityNotifier['createNotifications']>[0];

function setup(
  people: string[],
  payload: Record<string, unknown> = { count: 120, capacity: 100 },
  place: CountPlace | null = { locationName: 'Lakeside', spaceName: 'Main Gym' },
) {
  const sent: Note[] = [];
  const seen = new Set<string>();
  const handler = createOverCapacityNotifyHandler({
    counts: {
      recipients: async () => people.map((personId) => ({ personId, reason: 'manager_on_shift' })),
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
  const event = { id: 'evt-1', type: 'headcount.over_capacity', payload } as unknown as OutboxEvent;
  return { sent, seen, handler, event };
}

describe('over capacity notify handler', () => {
  it('registers headcount.over_capacity', () => {
    const pairs = createOverCapacityHandlers({
      counts: { recipients: async () => [], place: async () => null },
      notifier: { createNotifications: async () => 0 },
    });
    expect(pairs.map((p) => p.type)).toEqual(OVER_CAPACITY_EVENT_TYPES);
    expect(OVER_CAPACITY_EVENT_TYPES).toEqual(['headcount.over_capacity']);
  });

  it('tells each recipient once, also when the event is retried', async () => {
    const { sent, seen, handler, event } = setup(['a', 'b', 'a']);
    await handler.run(event, ctx);
    await handler.run(event, ctx);
    expect(seen.size).toBe(2);
    expect(sent[0]?.personIds).toEqual(['a', 'b']);
  });

  it('names the space and the numbers and nothing else, with no body', async () => {
    const { sent, handler, event } = setup(['a'], {
      count: 120,
      capacity: 100,
      note: 'SECRET-NOTE',
      space_id: 'SECRET-SPACE',
    });
    await handler.run(event, ctx);
    expect(sent[0]).toMatchObject({
      title: 'Main Gym is over capacity: 120 counted, capacity 100',
      body: null,
      linkPath: '/app/headcounts',
      urgency: 'high',
    });
    expect(JSON.stringify(sent[0])).not.toMatch(/SECRET/);
  });

  it('says "A space" without a space name', async () => {
    const { sent, handler, event } = setup(['a'], { count: 120, capacity: 100 }, null);
    await handler.run(event, ctx);
    expect(sent[0]?.title).toBe('A space is over capacity: 120 counted, capacity 100');
    expect(
      overCapacityTitle({ count: 5, capacity: 3 }, { locationName: 'L', spaceName: ' ' }),
    ).toBe('A space is over capacity: 5 counted, capacity 3');
    expect(overCapacityTitle({}, { locationName: 'L', spaceName: 'Main Gym' })).toBe(
      'Main Gym is over capacity',
    );
  });

  it('falls back to a fixed title when the numbers are missing or not numbers', () => {
    expect(overCapacityTitle({})).toBe('A space is over capacity');
    expect(overCapacityTitle({ count: '5; drop', capacity: 3 })).toBe('A space is over capacity');
    expect(overCapacityTitle({ count: -1, capacity: 3 })).toBe('A space is over capacity');
  });

  it('does nothing without recipients', async () => {
    const { sent, handler, event } = setup([]);
    await handler.run(event, ctx);
    expect(sent).toHaveLength(0);
  });

  it('is part of the registry for headcount.over_capacity', async () => {
    const { buildHandlerRegistry } = await import('@/domains/workflows');
    const registry = buildHandlerRegistry({
      workflows: {} as never,
      tasks: {} as never,
      notifier: {} as never,
      external: createOverCapacityHandlers({
        counts: { recipients: async () => [], place: async () => null },
        notifier: { createNotifications: async () => 0 },
      }),
    });
    expect(registry.get('headcount.over_capacity')?.map((h) => h.name)).toEqual([
      'notify_over_capacity_recipients',
    ]);
  });
});
