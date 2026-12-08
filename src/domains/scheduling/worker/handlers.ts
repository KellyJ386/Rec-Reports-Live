import { chunk, clip } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import { formatBookingSpan } from '../logic';
import type { BookingNotifier, BookingPlace, BookingPort } from './types';

/** Ledger names (stored in outbox_event_handlers: add, never rename). */
export const CREATE_TASKS_HANDLER_NAME = 'create_booking_tasks';
export const MOVE_TASKS_HANDLER_NAME = 'move_booking_tasks';
export const CANCEL_TASKS_HANDLER_NAME = 'cancel_booking_tasks';
export const COVERAGE_HANDLER_NAME = 'notify_coverage_gap';

export const BOOKING_EVENT_TYPES = [
  'booking.confirmed',
  'booking.rescheduled',
  'booking.cancelled',
  'booking.coverage_gap',
] as const;

export const COVERAGE_KIND = 'coverage_gap';
/** People per create_notifications call. */
export const NOTIFY_CHUNK = 200;

/** Used when the database has no booking for the event: no name, no time. */
export const COVERAGE_TITLE = 'A booking needs more staff';

/**
 * The title: where and when, from worker_booking_for_event (space, location, local time). Never
 * the booking's title, a contact name or a note.
 */
export function coverageTitle(place: BookingPlace | null): string {
  if (!place) return COVERAGE_TITLE;
  const when = formatBookingSpan(place.startAt, place.endAt, place.timezone);
  const where = [place.spaceName.trim(), place.locationName.trim()].filter((p) => p !== '');
  if (where.length === 0 || when === '') return COVERAGE_TITLE;
  const [space, ...rest] = where;
  const at = rest.length > 0 ? `${space} at ${rest.join(', ')}` : space;
  return clip(`Needs staff: ${at}, ${when}`, 120);
}

/** Where a notification leads: schedulers to the schedule (to fill the gap), facility admins to the facility page. */
export function coverageLink(reason: string, locationId: string): string {
  return reason === 'scheduler'
    ? `/app/admin/schedule?location=${locationId}`
    : `/app/admin/facility?location=${locationId}`;
}

/** A handler that runs one worker function for the event. Each function is safe to run twice. */
function taskHandler(name: string, run: (eventId: string) => Promise<number>): EventHandler {
  return {
    name,
    async run(event: OutboxEvent) {
      await run(event.id);
    },
  };
}

/**
 * Tells the people the database picks (worker_coverage_gap_recipients: schedulers, then facility
 * admins; nobody once the gap is covered, moved or cancelled) that a booking needs more staff.
 * One notification per person per event (event + person + kind), so a re-run creates nothing new.
 */
export function createCoverageNotifyHandler(deps: {
  bookings: BookingPort;
  notifier: BookingNotifier;
}): EventHandler {
  return {
    name: COVERAGE_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.bookings.coverageRecipients(event.id);
      if (recipients.length === 0) return;
      const place = await deps.bookings.booking(event.id);
      const title = coverageTitle(place);
      const locationId = place?.locationId ?? event.locationId;
      // One list per link; a person is in one list (the database sends one row per person).
      const seen = new Set<string>();
      const byLink = new Map<string, string[]>();
      for (const r of recipients) {
        if (seen.has(r.personId)) continue;
        seen.add(r.personId);
        const link = locationId ? coverageLink(r.reason, locationId) : '/app/admin';
        byLink.set(link, [...(byLink.get(link) ?? []), r.personId]);
      }
      for (const [linkPath, people] of byLink) {
        for (const personIds of chunk(people, NOTIFY_CHUNK)) {
          await ctx.checkpoint();
          await deps.notifier.createNotifications({
            eventId: event.id,
            personIds,
            kind: COVERAGE_KIND,
            title,
            body: null,
            linkPath,
            urgency: 'normal',
          });
        }
      }
    },
  };
}

/**
 * The (type, handler) pairs for the registry's `external` list: the booking's tasks follow the
 * booking (made, moved, cancelled) and a coverage gap tells the people who can fix it. They run
 * after the workflow rules handler, which makes the tasks of rules from the same event.
 */
export function createBookingHandlers(deps: {
  bookings: BookingPort;
  notifier: BookingNotifier;
}): { type: string; handler: EventHandler }[] {
  return [
    {
      type: 'booking.confirmed',
      handler: taskHandler(CREATE_TASKS_HANDLER_NAME, (id) => deps.bookings.createTasks(id)),
    },
    {
      type: 'booking.rescheduled',
      handler: taskHandler(MOVE_TASKS_HANDLER_NAME, (id) => deps.bookings.moveTasks(id)),
    },
    {
      type: 'booking.cancelled',
      handler: taskHandler(CANCEL_TASKS_HANDLER_NAME, (id) => deps.bookings.cancelTasks(id)),
    },
    { type: 'booking.coverage_gap', handler: createCoverageNotifyHandler(deps) },
  ];
}
