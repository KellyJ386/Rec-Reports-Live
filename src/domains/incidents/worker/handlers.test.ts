import { describe, expect, it } from 'vitest';
import type { HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  INCIDENT_EVENT_TYPES,
  createIncidentHandlers,
  createIncidentNotifyHandler,
} from './handlers';
import type { IncidentNotifier, IncidentPort, ReportSnapshot } from './types';

const ctx: HandlerContext = { checkpoint: async () => {} };
const REPORT: ReportSnapshot = {
  incidentId: 'rep-1',
  kind: 'accident',
  locationId: 'loc',
  locationName: 'Lakeside Rec',
  timezone: 'America/New_York',
  spaceName: 'Pool',
  occurredAt: '2026-12-01T15:00:00Z',
  status: 'submitted',
};

type Note = Parameters<IncidentNotifier['createNotifications']>[0];

function setup(type: string, people: string[], report: ReportSnapshot | null = REPORT) {
  const sent: Note[] = [];
  const seen = new Set<string>();
  const port: IncidentPort = {
    reportForEvent: async () => report,
    recipients: async () => people.map((personId) => ({ personId, reason: 'admin' })),
  };
  const notifier: IncidentNotifier = {
    async createNotifications(n) {
      sent.push(n);
      // Same idempotency key as the database: event + person + kind.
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
  };
  const handler = createIncidentNotifyHandler(type, { incidents: port, notifier });
  const event = { id: 'evt-1', type } as OutboxEvent;
  return { sent, handler, event, seen };
}

describe('incident notify handlers', () => {
  it('registers all four event types', () => {
    expect(INCIDENT_EVENT_TYPES.sort()).toEqual([
      'accident.reviewed',
      'accident.submitted',
      'incident.reviewed',
      'incident.submitted',
    ]);
    const pairs = createIncidentHandlers({
      incidents: setup('incident.submitted', []).handler as never,
      notifier: {} as never,
    });
    expect(pairs.map((p) => p.type).sort()).toEqual(INCIDENT_EVENT_TYPES.sort());
  });

  it('tells each recipient once, also when the event is retried', async () => {
    const { sent, handler, event, seen } = setup('accident.submitted', ['a', 'b', 'a']);
    await handler.run(event, ctx);
    await handler.run(event, ctx);
    expect(seen.size).toBe(2);
    expect(sent[0]?.personIds).toEqual(['a', 'b']);
    expect(sent[0]?.kind).toBe('accident_submitted');
  });

  it('writes generic titles and links to the admin report', async () => {
    const a = setup('accident.submitted', ['a']);
    await a.handler.run(a.event, ctx);
    expect(a.sent[0]).toMatchObject({
      title: 'New accident report at Lakeside Rec',
      body: null,
      linkPath: '/app/admin/accidents/rep-1',
    });
    const i = setup('incident.submitted', ['a'], { ...REPORT, kind: 'incident' });
    await i.handler.run(i.event, ctx);
    expect(i.sent[0]).toMatchObject({
      title: 'An incident was reported at Lakeside Rec',
      linkPath: '/app/admin/incidents/rep-1',
    });
  });

  it('never puts report text, names or injury details in a notification', async () => {
    // The worker functions return none of these; the title is built from the place and status
    // only. Even a hostile snapshot value in a field the title does not use never appears.
    const hostile = { ...REPORT, spaceName: 'SECRET-SPACE' } as ReportSnapshot & {
      summary?: string;
    };
    hostile.summary = 'SECRET-SUMMARY injured_name SECRET-NAME broken arm';
    for (const type of INCIDENT_EVENT_TYPES) {
      const t = setup(type, ['a'], hostile);
      await t.handler.run(t.event, ctx);
      const n = t.sent[0] as Note;
      const all = JSON.stringify(n);
      expect(all).not.toMatch(/SECRET|broken|injur/i);
      expect(n.body).toBeNull();
      expect(n.title.length).toBeLessThanOrEqual(120);
    }
  });

  it('does nothing without recipients (incident.reviewed has none) or without the report', async () => {
    const none = setup('incident.reviewed', []);
    await none.handler.run(none.event, ctx);
    expect(none.sent).toHaveLength(0);
    const gone = setup('accident.reviewed', ['a'], null);
    await gone.handler.run(gone.event, ctx);
    expect(gone.sent).toHaveLength(0);
  });

  it('names the new status in a review notice, nothing else', async () => {
    const t = setup('accident.reviewed', ['a'], { ...REPORT, status: 'resolved' });
    await t.handler.run(t.event, ctx);
    expect(t.sent[0]?.title).toBe('An accident report at Lakeside Rec is now: Resolved');
  });
});

describe('registry', () => {
  it('runs the rules first and then the notification for incident.submitted, and has a handler for every type', async () => {
    const { buildHandlerRegistry } = await import('@/domains/workflows');
    const t = setup('incident.submitted', ['a']);
    const registry = buildHandlerRegistry({
      workflows: {} as never,
      tasks: {} as never,
      notifier: {} as never,
      external: createIncidentHandlers({
        incidents: { reportForEvent: async () => REPORT, recipients: async () => [] },
        notifier: { createNotifications: async () => 0 },
      }),
    });
    for (const type of INCIDENT_EVENT_TYPES) expect(registry.get(type)?.length).toBeGreaterThan(0);
    expect(registry.get('incident.submitted')?.map((h) => h.name)).toEqual([
      'workflow_rules',
      'notify_incident_recipients',
    ]);
    expect(registry.get('accident.submitted')?.map((h) => h.name)).toEqual([
      'notify_incident_recipients',
    ]);
    void t;
  });
});
