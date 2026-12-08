import { chunk, clip } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import { dayClockText, localDateOf } from '../logic';
import type { TimeClockNotifier, TimeClockPlace, TimeClockPort } from './types';

/** Ledger names (stored in outbox_event_handlers: add, never rename). */
export const NO_SHOW_HANDLER_NAME = 'notify_shift_no_show';
export const MISSED_CLOCK_OUT_HANDLER_NAME = 'notify_missed_clock_out';

export const TIME_CLOCK_EVENT_TYPES = ['shift.no_show', 'time_punch.missed_clock_out'] as const;

export const NO_SHOW_KIND = 'shift_no_show';
export const MISSED_CLOCK_OUT_KIND = 'missed_clock_out';

/** People per create_notifications call. */
export const NOTIFY_CHUNK = 200;

/** Used when the database has no place for the event: no name, no time. */
export const NO_SHOW_TITLE = 'Someone did not clock in for their shift';
export const OWN_PUNCH_TITLE = 'You are still clocked in';
export const ADMIN_OPEN_TITLE = 'Someone is still clocked in';

const when = (place: TimeClockPlace) => dayClockText(place.startsAt, place.timezone);

/**
 * The title of a no-show: the location and the shift start, never the person. The admins who get
 * it open the day view to see who.
 */
export function noShowTitle(place: TimeClockPlace | null): string {
  if (!place) return NO_SHOW_TITLE;
  const at = place.locationName.trim();
  const time = when(place);
  if (time === '') return at === '' ? NO_SHOW_TITLE : clip(`No-show at ${at}`, 120);
  return clip(at === '' ? `No-show: shift at ${time}` : `No-show at ${at}: shift at ${time}`, 120);
}

/**
 * The title of a missed clock-out. To the person: "You are still clocked in at <location> (since
 * <time>)". To an admin: the same place and time, never the person's name.
 */
export function missedClockOutTitle(reason: string, place: TimeClockPlace | null): string {
  const own = reason === 'own_punch';
  const base = own ? OWN_PUNCH_TITLE : ADMIN_OPEN_TITLE;
  if (!place) return base;
  const at = place.locationName.trim();
  const time = when(place);
  const where = at === '' ? base : `${base} at ${at}`;
  return clip(time === '' ? where : `${where} (since ${time})`, 120);
}

/** Where a notification leads: the admin day view (or its open punches), or "My time". */
export function timeClockLink(
  reason: string,
  ids: { locationId?: string | null; startsAt?: string | null; timezone?: string | null },
): string {
  if (reason === 'own_punch') return '/app/time';
  const params = new URLSearchParams();
  if (reason === 'time_clock_admin') params.set('view', 'open');
  if (reason === 'no_show' && ids.startsAt && ids.timezone) {
    const date = localDateOf(Date.parse(ids.startsAt), ids.timezone);
    if (date) params.set('date', date);
  }
  if (ids.locationId) params.set('location', ids.locationId);
  const query = params.toString();
  return query === '' ? '/app/admin/time' : `/app/admin/time?${query}`;
}

/** Sends one notification per person (event + person + kind), so a re-run creates nothing new. */
async function notifyPeople(
  deps: { notifier: TimeClockNotifier },
  ctx: HandlerContext,
  event: OutboxEvent,
  recipients: readonly { personId: string; reason: string }[],
  make: (reason: string) => { kind: string; title: string; linkPath: string },
): Promise<void> {
  const seen = new Set<string>();
  const byReason = new Map<string, string[]>();
  for (const r of recipients) {
    if (seen.has(r.personId)) continue;
    seen.add(r.personId);
    byReason.set(r.reason, [...(byReason.get(r.reason) ?? []), r.personId]);
  }
  for (const [reason, people] of byReason) {
    const note = make(reason);
    for (const personIds of chunk(people, NOTIFY_CHUNK)) {
      await ctx.checkpoint();
      await deps.notifier.createNotifications({
        eventId: event.id,
        personIds,
        kind: note.kind,
        title: note.title,
        body: null,
        linkPath: note.linkPath,
      });
    }
  }
}

/**
 * shift.no_show tells the time clock admins at the location (since 20261213000200; not the
 * schedule admins)
 * (worker_time_clock_recipients: nobody once the person clocked in for it, or the shift was
 * cancelled or given to someone else).
 */
export function createNoShowNotifyHandler(deps: {
  timeClock: TimeClockPort;
  notifier: TimeClockNotifier;
}): EventHandler {
  return {
    name: NO_SHOW_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.timeClock.recipients(event.id);
      if (recipients.length === 0) return;
      const place = await deps.timeClock.place(event.id);
      const title = noShowTitle(place);
      await notifyPeople(deps, ctx, event, recipients, (reason) => ({
        kind: NO_SHOW_KIND,
        title,
        linkPath: timeClockLink(reason, {
          locationId: place?.locationId ?? event.locationId,
          startsAt: place?.startsAt ?? null,
          timezone: place?.timezone ?? null,
        }),
      }));
    },
  };
}

/**
 * time_punch.missed_clock_out tells the person and the time clock admins at the location
 * (nobody once the punch is closed).
 */
export function createMissedClockOutNotifyHandler(deps: {
  timeClock: TimeClockPort;
  notifier: TimeClockNotifier;
}): EventHandler {
  return {
    name: MISSED_CLOCK_OUT_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.timeClock.recipients(event.id);
      if (recipients.length === 0) return;
      const place = await deps.timeClock.place(event.id);
      await notifyPeople(deps, ctx, event, recipients, (reason) => ({
        kind: MISSED_CLOCK_OUT_KIND,
        title: missedClockOutTitle(reason, place),
        linkPath: timeClockLink(reason, { locationId: place?.locationId ?? event.locationId }),
      }));
    },
  };
}

/** The (type, handler) pairs for the registry's `external` list. */
export function createTimeClockHandlers(deps: {
  timeClock: TimeClockPort;
  notifier: TimeClockNotifier;
}): { type: string; handler: EventHandler }[] {
  return [
    { type: 'shift.no_show', handler: createNoShowNotifyHandler(deps) },
    { type: 'time_punch.missed_clock_out', handler: createMissedClockOutNotifyHandler(deps) },
  ];
}
