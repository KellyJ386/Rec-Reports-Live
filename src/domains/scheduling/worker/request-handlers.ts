import { chunk } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import {
  requestNotificationLink,
  requestNotificationTitle,
  waitlistLink,
  waitlistNotificationTitle,
  type RequestEventKind,
} from '../requests';
import type { BookingNotifier } from './types';
import type { RequestPort } from './request-types';

/** Ledger names (stored in outbox_event_handlers: add, never rename). */
export const REQUEST_HANDLER_NAME = 'notify_booking_request';
export const WAITLIST_HANDLER_NAME = 'notify_booking_waitlist';

export const BOOKING_REQUEST_EVENT_TYPES = [
  'booking_request.submitted',
  'booking_request.approved',
  'booking_request.declined',
] as const;

/** Notification kinds: one notification per (event, person, kind), so a re-run adds nothing. */
export const REQUEST_KINDS: Readonly<Record<RequestEventKind, string>> = {
  submitted: 'booking_request_submitted',
  approved: 'booking_request_approved',
  declined: 'booking_request_declined',
};
export const WAITLIST_KIND = 'booking_waitlist_free';
/** People per create_notifications call. */
export const REQUEST_NOTIFY_CHUNK = 200;

function kindOf(type: string): RequestEventKind | null {
  switch (type) {
    case 'booking_request.submitted':
      return 'submitted';
    case 'booking_request.approved':
      return 'approved';
    case 'booking_request.declined':
      return 'declined';
    default:
      return null;
  }
}

/**
 * booking_request.* -> a notification to the people the database picks
 * (worker_booking_request_recipients: the location's facility_schedule editors for a new request,
 * the requester for a decision; nobody once the request moved on). The title names the space, the
 * location and the local time from worker_booking_request_for_event: never the request's title, its
 * contact or a decline reason (the requester reads the reason on their requests page).
 */
export function createRequestNotifyHandler(deps: {
  requests: RequestPort;
  notifier: BookingNotifier;
}): EventHandler {
  return {
    name: REQUEST_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const kind = kindOf(event.type);
      if (!kind) return;
      const recipients = await deps.requests.requestRecipients(event.id);
      const people = [...new Set(recipients.map((r) => r.personId))];
      if (people.length === 0) return;
      const place = await deps.requests.requestPlace(event.id);
      const title = requestNotificationTitle(kind, place);
      const linkPath = requestNotificationLink(kind, place?.locationId ?? event.locationId);
      for (const personIds of chunk(people, REQUEST_NOTIFY_CHUNK)) {
        await ctx.checkpoint();
        await deps.notifier.createNotifications({
          eventId: event.id,
          personIds,
          kind: REQUEST_KINDS[kind],
          title,
          body: null,
          linkPath,
          urgency: 'normal',
        });
      }
    },
  };
}

/**
 * booking.cancelled / booking.rescheduled -> "A space may be free: <space>, <location>, <time>"
 * to each person still waiting for a space and time the booking held (worker_waitlist_recipients:
 * one row per person, in join order, their earliest matching entry). The time is the person's own
 * waiting window. Nothing is booked for them. One notification per person per event.
 */
export function createWaitlistNotifyHandler(deps: {
  requests: RequestPort;
  notifier: BookingNotifier;
}): EventHandler {
  return {
    name: WAITLIST_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const rows = await deps.requests.waitlistRecipients(event.id);
      if (rows.length === 0) return;
      // One call per (title, link), in join order; a person once (the first row wins).
      const seen = new Set<string>();
      const groups = new Map<string, { title: string; linkPath: string; people: string[] }>();
      for (const r of rows) {
        if (seen.has(r.personId)) continue;
        seen.add(r.personId);
        const title = waitlistNotificationTitle(r);
        const linkPath = waitlistLink(r);
        const key = `${title}\n${linkPath}`;
        const g = groups.get(key) ?? { title, linkPath, people: [] };
        g.people.push(r.personId);
        groups.set(key, g);
      }
      for (const g of groups.values()) {
        for (const personIds of chunk(g.people, REQUEST_NOTIFY_CHUNK)) {
          await ctx.checkpoint();
          await deps.notifier.createNotifications({
            eventId: event.id,
            personIds,
            kind: WAITLIST_KIND,
            title: g.title,
            body: null,
            linkPath: g.linkPath,
            urgency: 'normal',
          });
        }
      }
    },
  };
}

/** The (type, handler) pairs for the registry's `external` list. */
export function createBookingRequestHandlers(deps: {
  requests: RequestPort;
  notifier: BookingNotifier;
}): { type: string; handler: EventHandler }[] {
  const notify = createRequestNotifyHandler(deps);
  const waitlist = createWaitlistNotifyHandler(deps);
  return [
    ...BOOKING_REQUEST_EVENT_TYPES.map((type) => ({ type, handler: notify })),
    { type: 'booking.cancelled', handler: waitlist },
    { type: 'booking.rescheduled', handler: waitlist },
  ];
}
