import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import type { RinkClient } from '../client-core';
import {
  RINK_ALERT_FALLBACK_TITLE,
  RINK_ALERT_NOTIFY_HANDLER_NAME,
  RINK_ALERT_WORK_ORDER_HANDLER_NAME,
  createRinkAlertHandlers,
  pollRinkLinks,
  rinkAlertLink,
  rinkAlertNotificationTitle,
} from './handlers';
import type { DueLink, RinkAlertPlace, RinkLinkPort, RinkNotifier } from './types';

const ctx: HandlerContext = { checkpoint: async () => {} };
const LINK = '11111111-1111-4111-8111-111111111111';
const PLACE: RinkAlertPlace = {
  locationId: 'loc-1',
  locationName: 'Lakeside Arena',
  timezone: 'America/New_York',
  linkId: LINK,
  kind: 'alarm',
  module: 'refrigeration',
  tile: 'refrigeration',
  occurredAt: '2026-12-29T14:05:00Z',
};
const event = { id: 'ev-1', locationId: 'loc-1' } as unknown as OutboxEvent;

function port(
  over: Partial<RinkLinkPort> = {},
): RinkLinkPort & { orders: string[]; answers: unknown[] } {
  const orders: string[] = [];
  const answers: unknown[] = [];
  return {
    orders,
    answers,
    due: async () => [],
    answer: async (_id, r) => {
      answers.push(r);
      return { newAlerts: 0, events: 0 };
    },
    recipients: async () => ['p1', 'p2', 'p1'],
    place: async () => PLACE,
    makeWorkOrder: async (id) => {
      orders.push(id);
      return null;
    },
    ...over,
  };
}

describe('rink alert handlers', () => {
  it('names the module, the kind, the place and the local time only', () => {
    expect(rinkAlertNotificationTitle(PLACE)).toBe(
      'Refrigeration: alarm, Lakeside Arena, Dec 29, 9:05 AM',
    );
    expect(rinkAlertNotificationTitle(null)).toBe(RINK_ALERT_FALLBACK_TITLE);
    expect(rinkAlertLink(PLACE, null)).toBe('/app/rink?location=loc-1');
    expect(rinkAlertLink(null, null)).toBe('/app/rink');
  });

  it('makes the work order and tells each person once, urgent for an alarm', async () => {
    const p = port();
    const notes: Parameters<RinkNotifier['createNotifications']>[0][] = [];
    const handlers = createRinkAlertHandlers({
      rink: p,
      notifier: { createNotifications: async (n) => (notes.push(n), n.personIds.length) },
    });
    expect(handlers.map((h) => [h.type, h.handler.name])).toEqual([
      ['rink_alert.received', RINK_ALERT_WORK_ORDER_HANDLER_NAME],
      ['rink_alert.received', RINK_ALERT_NOTIFY_HANDLER_NAME],
    ]);
    for (const h of handlers) await h.handler.run(event, ctx);
    expect(p.orders).toEqual(['ev-1']);
    expect(notes).toHaveLength(1);
    expect(notes[0]).toMatchObject({
      eventId: 'ev-1',
      personIds: ['p1', 'p2'],
      urgency: 'high',
      body: null,
    });
  });

  it('tells nobody when nobody holds the alert', async () => {
    const notes: unknown[] = [];
    const [, notify] = createRinkAlertHandlers({
      rink: port({ recipients: async () => [] }),
      notifier: { createNotifications: async (n) => (notes.push(n), 0) },
    });
    await notify!.handler.run(event, ctx);
    expect(notes).toEqual([]);
  });
});

describe('pollRinkLinks', () => {
  const due: DueLink = {
    linkId: LINK,
    rinkRef: 'rink_1',
    state: 'active',
    sendSecret: 's'.repeat(43),
    wantCounts: true,
    endSessions: [],
  };

  it('records each answer, and a failed call as its code', async () => {
    const p = port({
      due: async () => [due, { ...due, linkId: '22222222-2222-4222-8222-222222222222' }],
    });
    let n = 0;
    const client = {
      poll: async () =>
        n++ === 0
          ? { ok: true, data: { version: 1, link_state: 'confirmed' } }
          : { ok: false, error: 'timeout' },
    } as unknown as RinkClient;
    const out = await pollRinkLinks({ rink: p, client, limit: 10, deadline: Date.now() + 10_000 });
    expect(out).toMatchObject({ links: 2, failed: 1 });
    expect(p.answers).toEqual([
      { ok: true, data: { version: 1, link_state: 'confirmed' } },
      { ok: false, error: 'timeout' },
    ]);
  });

  it('records an answer the database refuses as bad_answer', async () => {
    let calls = 0;
    const p = port({
      due: async () => [due],
      answer: async (_id, r) => {
        calls += 1;
        if (r.ok) throw Object.assign(new Error('x'), { code: '22023' });
        return { newAlerts: 0, events: 0 };
      },
    });
    const client = {
      poll: async () => ({ ok: true, data: { version: 1, link_state: 'confirmed' } }),
    } as unknown as RinkClient;
    const out = await pollRinkLinks({ rink: p, client, limit: 10, deadline: Date.now() + 10_000 });
    expect(out.failed).toBe(1);
    expect(calls).toBe(2);
  });

  it('stops starting links after the deadline', async () => {
    const p = port({ due: async () => [due, due] });
    const client = { poll: async () => ({ ok: false, error: 'network' }) } as unknown as RinkClient;
    const out = await pollRinkLinks({ rink: p, client, limit: 10, deadline: 0, now: () => 1 });
    expect(out.links).toBe(0);
  });
});
