import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  ASSIGNED_HANDLER_NAME,
  ASSIGNED_TITLE,
  CHECKLIST_WORK_ORDER_HANDLER_NAME,
  COMPLETED_HANDLER_NAME,
  COMPLETED_TITLE,
  MAINTENANCE_EVENT_TYPES,
  REQUESTED_HANDLER_NAME,
  REQUESTED_TITLE,
  createMaintenanceHandlers,
  maintenanceLink,
  requestedTitle,
  workOrderTitle,
} from './handlers';
import type { MaintenanceNotifier, MaintenancePort, RequestPlace, WorkOrderPlace } from './types';

const ctx: HandlerContext = { checkpoint: async () => {} };
type Note = Parameters<MaintenanceNotifier['createNotifications']>[0];

const REQUEST: RequestPlace = {
  requestId: 'r1',
  locationId: 'loc-1',
  locationName: 'Lakeside',
  timezone: 'America/New_York',
  spaceName: 'Pool deck',
  assetName: 'Pump 2',
  urgency: 'urgent',
  status: 'new',
};
const ORDER: WorkOrderPlace = {
  workOrderId: 'w1',
  locationId: 'loc-1',
  locationName: 'Lakeside',
  timezone: 'America/New_York',
  title: 'Replace pump seal',
  priority: 'high',
  status: 'open',
  dueOn: '2026-12-20',
  source: 'request',
  spaceName: 'Pool deck',
  assetName: 'Pump 2',
};

function port(over: Partial<MaintenancePort> = {}): MaintenancePort & { log: string[] } {
  const log: string[] = [];
  return {
    log,
    createFromChecklist: async (id) => (log.push(`checklist:${id}`), 'w1'),
    requestRecipients: async () => [],
    request: async () => REQUEST,
    workOrderRecipients: async () => [],
    workOrder: async () => ORDER,
    openPreventive: async () => 0,
    openMissedChecklist: async () => 0,
    ...over,
  };
}

function event(type: string, id = 'evt-1'): OutboxEvent {
  // A hostile payload: nothing in it may reach a notification.
  return {
    id,
    organizationId: 'org-1',
    locationId: 'loc-1',
    type,
    schemaVersion: 1,
    entityTable: 'work_orders',
    entityId: 'w1',
    payload: { summary: 'SECRET-SUMMARY', note: 'SECRET-NOTE', person_name: 'SECRET-PERSON' },
    correlationId: 'c1',
    attempts: 1,
  } as unknown as OutboxEvent;
}

function notifier() {
  const sent: Note[] = [];
  const seen = new Set<string>();
  const n: MaintenanceNotifier = {
    async createNotifications(input) {
      sent.push(input);
      let made = 0;
      for (const p of input.personIds) {
        const key = `${input.eventId}:${p}:${input.kind}`;
        if (!seen.has(key)) {
          seen.add(key);
          made++;
        }
      }
      return made;
    },
  };
  return { sent, seen, n };
}

const handlerFor = (maintenance: MaintenancePort, n: MaintenanceNotifier, type: string) =>
  createMaintenanceHandlers({ maintenance, notifier: n }).find((p) => p.type === type)?.handler;

describe('maintenance handlers', () => {
  it('register one handler per event type, with their ledger names', () => {
    const pairs = createMaintenanceHandlers({ maintenance: port(), notifier: notifier().n });
    expect(pairs.map((p) => p.type)).toEqual([...MAINTENANCE_EVENT_TYPES]);
    expect(pairs.map((p) => p.handler.name)).toEqual([
      CHECKLIST_WORK_ORDER_HANDLER_NAME,
      REQUESTED_HANDLER_NAME,
      ASSIGNED_HANDLER_NAME,
      COMPLETED_HANDLER_NAME,
    ]);
    expect(new Set(pairs.map((p) => p.handler.name)).size).toBe(4);
  });

  it('has no handler for asset.out_of_service (the database has no recipients for it)', () => {
    const types = createMaintenanceHandlers({ maintenance: port(), notifier: notifier().n }).map(
      (p) => p.type,
    );
    expect(types).not.toContain('asset.out_of_service');
    expect(types).not.toContain('asset.back_in_service');
  });
});

describe('checklist.item_failed_maintenance', () => {
  it('opens the work order with the event id, and the same call twice is the same call', async () => {
    const maintenance = port();
    const h = handlerFor(maintenance, notifier().n, 'checklist.item_failed_maintenance');
    await h?.run(event('checklist.item_failed_maintenance', 'same'), ctx);
    await h?.run(event('checklist.item_failed_maintenance', 'same'), ctx);
    expect(maintenance.log).toEqual(['checklist:same', 'checklist:same']);
  });

  it('lets a database failure fail the event, so it is retried', async () => {
    const maintenance = port({
      createFromChecklist: async () => {
        throw new Error('create_work_order_from_checklist_event failed (XX000)');
      },
    });
    const h = handlerFor(maintenance, notifier().n, 'checklist.item_failed_maintenance');
    await expect(h?.run(event('checklist.item_failed_maintenance'), ctx)).rejects.toThrow(
      /create_work_order_from_checklist_event/,
    );
  });
});

describe('maintenance.requested', () => {
  const admins = [
    { personId: 'a1', reason: 'maintenance_admin' },
    { personId: 'a2', reason: 'maintenance_admin' },
    { personId: 'a1', reason: 'maintenance_admin' },
  ];

  it('tells the maintenance admins, naming the place and asset and nothing the reporter wrote', async () => {
    const { sent, n } = notifier();
    const h = handlerFor(
      port({ requestRecipients: async () => admins }),
      n,
      'maintenance.requested',
    );
    await h?.run(event('maintenance.requested'), ctx);
    expect(sent).toHaveLength(1);
    expect(sent[0]?.personIds).toEqual(['a1', 'a2']);
    expect(sent[0]?.title).toBe('Urgent problem at Lakeside: Pump 2');
    expect(sent[0]?.body).toBeNull();
    expect(sent[0]?.kind).toBe('maintenance_requested');
    expect(sent[0]?.urgency).toBe('high');
    expect(sent[0]?.linkPath).toBe('/app/admin/maintenance?location=loc-1');
    expect(JSON.stringify(sent)).not.toMatch(/SECRET/);
  });

  it('tells nobody when the database names nobody (a request that is not urgent or already handled)', async () => {
    const { sent, n } = notifier();
    const h = handlerFor(port(), n, 'maintenance.requested');
    await h?.run(event('maintenance.requested'), ctx);
    expect(sent).toEqual([]);
  });

  it('creates nothing new when the event is run again', async () => {
    const { seen, n } = notifier();
    const h = handlerFor(
      port({ requestRecipients: async () => admins }),
      n,
      'maintenance.requested',
    );
    await h?.run(event('maintenance.requested', 'req-1'), ctx);
    await h?.run(event('maintenance.requested', 'req-1'), ctx);
    expect(seen.size).toBe(2);
  });

  it('falls back to a generic title and the event location without a request', async () => {
    const { sent, n } = notifier();
    const h = handlerFor(
      port({ requestRecipients: async () => admins, request: async () => null }),
      n,
      'maintenance.requested',
    );
    await h?.run(event('maintenance.requested'), ctx);
    expect(sent[0]?.title).toBe(REQUESTED_TITLE);
    expect(sent[0]?.linkPath).toBe('/app/admin/maintenance?location=loc-1');
  });

  it('words the title from the asset, else the space, else the location only', () => {
    expect(requestedTitle(REQUEST)).toBe('Urgent problem at Lakeside: Pump 2');
    expect(requestedTitle({ ...REQUEST, assetName: null })).toBe(
      'Urgent problem at Lakeside: Pool deck',
    );
    expect(requestedTitle({ ...REQUEST, assetName: null, spaceName: ' ' })).toBe(
      'Urgent problem reported at Lakeside',
    );
    expect(
      requestedTitle({ ...REQUEST, assetName: null, spaceName: null, locationName: ' ' }),
    ).toBe(REQUESTED_TITLE);
    expect(requestedTitle(null)).toBe(REQUESTED_TITLE);
    expect(requestedTitle({ ...REQUEST, assetName: 'x'.repeat(300) }).length).toBeLessThanOrEqual(
      120,
    );
  });
});

describe('work_order.assigned and work_order.completed', () => {
  it('tells the owner, with the work order title and the location, linking to the work order', async () => {
    const { sent, n } = notifier();
    const h = handlerFor(
      port({ workOrderRecipients: async () => [{ personId: 'p1', reason: 'assignee' }] }),
      n,
      'work_order.assigned',
    );
    await h?.run(event('work_order.assigned'), ctx);
    expect(sent).toHaveLength(1);
    expect(sent[0]).toMatchObject({
      personIds: ['p1'],
      kind: 'work_order_assigned',
      title: 'Work order for you: Replace pump seal (Lakeside)',
      body: null,
      linkPath: '/app/maintenance/orders/w1',
    });
    expect(JSON.stringify(sent)).not.toMatch(/SECRET/);
  });

  it('tells the requester a problem was fixed, linking to their reports', async () => {
    const { sent, n } = notifier();
    const h = handlerFor(
      port({ workOrderRecipients: async () => [{ personId: 'req', reason: 'requester' }] }),
      n,
      'work_order.completed',
    );
    await h?.run(event('work_order.completed'), ctx);
    expect(sent[0]).toMatchObject({
      personIds: ['req'],
      kind: 'work_order_completed',
      title: 'Your problem report was fixed (Lakeside)',
      linkPath: '/app/maintenance',
    });
    // The place only: never the work order's title (20261212000200, L3).
    expect(sent[0]?.title).not.toContain('Replace pump seal');
  });

  it('tells nobody when the database names nobody, and nothing new on a re-run', async () => {
    const quiet = notifier();
    await handlerFor(port(), quiet.n, 'work_order.assigned')?.run(
      event('work_order.assigned'),
      ctx,
    );
    expect(quiet.sent).toEqual([]);
    const again = notifier();
    const h = handlerFor(
      port({ workOrderRecipients: async () => [{ personId: 'p1', reason: 'assignee' }] }),
      again.n,
      'work_order.assigned',
    );
    await h?.run(event('work_order.assigned', 'e9'), ctx);
    await h?.run(event('work_order.assigned', 'e9'), ctx);
    expect(again.seen.size).toBe(1);
  });

  it('falls back to a generic title and the event entity without a work order', async () => {
    const { sent, n } = notifier();
    const h = handlerFor(
      port({
        workOrderRecipients: async () => [{ personId: 'p1', reason: 'assignee' }],
        workOrder: async () => null,
      }),
      n,
      'work_order.assigned',
    );
    await h?.run(event('work_order.assigned'), ctx);
    expect(sent[0]?.title).toBe(ASSIGNED_TITLE);
    expect(sent[0]?.linkPath).toBe('/app/maintenance/orders/w1');
    expect(workOrderTitle('completed', null)).toBe(COMPLETED_TITLE);
    expect(workOrderTitle('completed', { ...ORDER, locationName: ' ' })).toBe(COMPLETED_TITLE);
    expect(workOrderTitle('assigned', { ...ORDER, title: ' ' })).toBe(ASSIGNED_TITLE);
    expect(workOrderTitle('assigned', { ...ORDER, locationName: ' ' })).toBe(
      'Work order for you: Replace pump seal',
    );
  });

  it('links each reason to its screen', () => {
    expect(maintenanceLink('maintenance_admin', { locationId: 'l' })).toBe(
      '/app/admin/maintenance?location=l',
    );
    expect(maintenanceLink('maintenance_admin', {})).toBe('/app/admin/maintenance');
    expect(maintenanceLink('assignee', { workOrderId: 'w' })).toBe('/app/maintenance/orders/w');
    expect(maintenanceLink('requester', { workOrderId: 'w' })).toBe('/app/maintenance');
  });
});
