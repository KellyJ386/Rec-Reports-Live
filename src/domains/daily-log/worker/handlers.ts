import { chunk, clip } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import type { EventPlace, HandoffNotifier, HandoffPort } from './types';

/** Ledger name (stored in outbox_event_handlers: add, never rename). */
export const HANDOFF_HANDLER_NAME = 'notify_handoff_recipients';
export const HANDOFF_EVENT_TYPES = ['handoff.posted'];
export const HANDOFF_KIND = 'handoff_posted';

/** People per create_notifications call. */
export const NOTIFY_CHUNK = 200;

/** Used when the database has no place for the event: no entry text, no category, no name. */
export const HANDOFF_TITLE = 'A handoff was posted for your next shift';

/** The title: the location name (worker_place_for_event), never the entry text or a person. */
export function handoffTitle(place: EventPlace | null): string {
  const name = place?.locationName.trim();
  return name ? clip(`Handoff posted at ${name}`, 120) : HANDOFF_TITLE;
}

/**
 * Tells the people the database picks (worker_handoff_recipients: next shift and log admins, the
 * author excluded; nobody for a handoff whose alert was held back) that a handoff was posted, with
 * a link to the log. The title names the location only and there is no body. A person appears
 * once per event (event + person + kind), so a re-run creates nothing new.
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
      const title = handoffTitle(await deps.handoffs.place(event.id));
      const people = [...new Set(recipients.map((r) => r.personId))];
      for (const personIds of chunk(people, NOTIFY_CHUNK)) {
        await ctx.checkpoint();
        await deps.notifier.createNotifications({
          eventId: event.id,
          personIds,
          kind: HANDOFF_KIND,
          title,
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
