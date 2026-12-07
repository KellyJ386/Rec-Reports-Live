import { chunk } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import type { OverCapacityNotifier, OverCapacityPort } from './types';

/** Ledger name (stored in outbox_event_handlers: add, never rename). */
export const OVER_CAPACITY_HANDLER_NAME = 'notify_over_capacity_recipients';
export const OVER_CAPACITY_EVENT_TYPES = ['headcount.over_capacity'];
export const OVER_CAPACITY_KIND = 'headcount_over_capacity';

/** People per create_notifications call. */
export const NOTIFY_CHUNK = 200;

/** A whole number from the payload, or null. */
function whole(value: unknown): number | null {
  return typeof value === 'number' && Number.isInteger(value) && value >= 0 ? value : null;
}

/**
 * The title: the numbers from the event payload (count and capacity: not sensitive), no space or
 * place name (the worker has no read for names) and never a note. Falls back to a fixed sentence
 * when the payload has no usable numbers.
 */
export function overCapacityTitle(payload: Readonly<Record<string, unknown>>): string {
  const count = whole(payload.count);
  const capacity = whole(payload.capacity);
  return count !== null && capacity !== null
    ? `A space is over capacity: ${count} counted, capacity ${capacity}`
    : 'A space is over capacity';
}

/**
 * Tells the people the database picks (worker_over_capacity_recipients: managers on shift, else
 * the headcounts admins; the person who counted excluded) that a count is over capacity. No
 * body. A person appears once per event (event + person + kind), so a re-run creates nothing new.
 */
export function createOverCapacityNotifyHandler(deps: {
  counts: OverCapacityPort;
  notifier: OverCapacityNotifier;
}): EventHandler {
  return {
    name: OVER_CAPACITY_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.counts.recipients(event.id);
      if (recipients.length === 0) return;
      const title = overCapacityTitle(event.payload);
      const people = [...new Set(recipients.map((r) => r.personId))];
      for (const personIds of chunk(people, NOTIFY_CHUNK)) {
        await ctx.checkpoint();
        await deps.notifier.createNotifications({
          eventId: event.id,
          personIds,
          kind: OVER_CAPACITY_KIND,
          title,
          body: null,
          linkPath: '/app/headcounts',
          urgency: 'high',
        });
      }
    },
  };
}

/** The (type, handler) pairs for the registry's `external` list. */
export function createOverCapacityHandlers(deps: {
  counts: OverCapacityPort;
  notifier: OverCapacityNotifier;
}): { type: string; handler: EventHandler }[] {
  return OVER_CAPACITY_EVENT_TYPES.map((type) => ({
    type,
    handler: createOverCapacityNotifyHandler(deps),
  }));
}
