import { chunk } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import type { HandoffNotifier, HandoffPort } from './types';

/** Ledger name (stored in outbox_event_handlers: add, never rename). */
export const HANDOFF_HANDLER_NAME = 'notify_handoff_recipients';
export const HANDOFF_EVENT_TYPES = ['handoff.posted'];
export const HANDOFF_KIND = 'handoff_posted';

/** People per create_notifications call. */
export const NOTIFY_CHUNK = 200;

/** Generic: no entry text, no category, no name (the event and the worker result hold none). */
export const HANDOFF_TITLE = 'A handoff was posted for your next shift';

/**
 * Tells the people the database picks (worker_handoff_recipients: next shift and log admins, the
 * author excluded) that a handoff was posted, with a link to the log. The title is fixed text and
 * there is no body. The worker has no read for the location name, so none is shown. A person
 * appears once per event (event + person + kind), so a re-run creates nothing new.
 */
export function createHandoffNotifyHandler(deps: {
  handoffs: HandoffPort;
  notifier: HandoffNotifier;
}): EventHandler {
  return {
    name: HANDOFF_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.handoffs.recipients(event.id);
      if (recipients.length === 0) return;
      const people = [...new Set(recipients.map((r) => r.personId))];
      for (const personIds of chunk(people, NOTIFY_CHUNK)) {
        await ctx.checkpoint();
        await deps.notifier.createNotifications({
          eventId: event.id,
          personIds,
          kind: HANDOFF_KIND,
          title: HANDOFF_TITLE,
          body: null,
          linkPath: '/app/log',
          urgency: 'normal',
        });
      }
    },
  };
}

/** The (type, handler) pairs for the registry's `external` list. */
export function createHandoffHandlers(deps: {
  handoffs: HandoffPort;
  notifier: HandoffNotifier;
}): { type: string; handler: EventHandler }[] {
  return HANDOFF_EVENT_TYPES.map((type) => ({
    type,
    handler: createHandoffNotifyHandler(deps),
  }));
}
