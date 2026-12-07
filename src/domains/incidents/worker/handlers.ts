import { chunk, clip } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import { statusLabel } from '../logic';
import type { IncidentNotifier, IncidentPort, ReportSnapshot } from './types';

/** Ledger name (stored in outbox_event_handlers: add, never rename). */
export const INCIDENT_HANDLER_NAME = 'notify_incident_recipients';

/** People per create_notifications call. */
export const NOTIFY_CHUNK = 200;

type Spec = {
  /** One notification kind per event type (the idempotency key is event + person + kind). */
  kind: string;
  /** Title from the place and the status only: never the summary, names or injury details. */
  title: (r: ReportSnapshot) => string;
  link: (r: ReportSnapshot) => string;
  urgency?: 'normal' | 'high';
};

const SPECS: Record<string, Spec> = {
  'incident.submitted': {
    kind: 'incident_submitted',
    title: (r) => `An incident was reported at ${r.locationName}`,
    link: (r) => `/app/admin/incidents/${r.incidentId}`,
  },
  'incident.reviewed': {
    kind: 'incident_reviewed',
    title: (r) => `An incident report at ${r.locationName} is now: ${statusLabel(r.status)}`,
    link: (r) => `/app/admin/incidents/${r.incidentId}`,
  },
  'accident.submitted': {
    kind: 'accident_submitted',
    title: (r) => `New accident report at ${r.locationName}`,
    link: (r) => `/app/admin/accidents/${r.incidentId}`,
    urgency: 'high',
  },
  'accident.reviewed': {
    kind: 'accident_reviewed',
    title: (r) => `An accident report at ${r.locationName} is now: ${statusLabel(r.status)}`,
    link: (r) => `/app/admin/accidents/${r.incidentId}`,
  },
};

/** Every event type this worker turns into notifications. */
export const INCIDENT_EVENT_TYPES = Object.keys(SPECS);

/**
 * One handler for an incident event type. It asks the database who to tell
 * (`worker_incident_event_recipients`) and what the report is (`worker_incident_for_event`), then
 * creates the notifications with `create_notifications`, in chunks, with a deadline check before
 * each. The title holds the place name and at most the status. There is no body. A person
 * appears once per event, so a re-run creates nothing new.
 */
export function createIncidentNotifyHandler(
  type: string,
  deps: { incidents: IncidentPort; notifier: IncidentNotifier },
): EventHandler {
  const spec = SPECS[type];
  if (!spec) throw new Error(`no incident notification for ${type}`);
  return {
    name: INCIDENT_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.incidents.recipients(event.id);
      if (recipients.length === 0) return;
      const report = await deps.incidents.reportForEvent(event.id);
      if (!report) return;
      const title = clip(spec.title(report), 120);
      const link = spec.link(report);
      const people = [...new Set(recipients.map((r) => r.personId))];
      for (const personIds of chunk(people, NOTIFY_CHUNK)) {
        await ctx.checkpoint();
        await deps.notifier.createNotifications({
          eventId: event.id,
          personIds,
          kind: spec.kind,
          title,
          body: null,
          linkPath: link,
          urgency: spec.urgency ?? 'normal',
        });
      }
    },
  };
}

/** The (type, handler) pairs for the registry's `external` list. */
export function createIncidentHandlers(deps: {
  incidents: IncidentPort;
  notifier: IncidentNotifier;
}): { type: string; handler: EventHandler }[] {
  return INCIDENT_EVENT_TYPES.map((type) => ({
    type,
    handler: createIncidentNotifyHandler(type, deps),
  }));
}
