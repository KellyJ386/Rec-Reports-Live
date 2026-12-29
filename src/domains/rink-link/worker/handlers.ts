import { chunk, clip } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import { pollRequest, rinkAlertTitle } from '../contract';
import type { RinkClient } from '../client-core';
import type { RinkAlertPlace, RinkLinkPort, RinkNotifier } from './types';

/** Ledger names (stored in outbox_event_handlers: add, never rename). */
export const RINK_ALERT_WORK_ORDER_HANDLER_NAME = 'rink_alert_work_order';
export const RINK_ALERT_NOTIFY_HANDLER_NAME = 'notify_rink_alert';
export const RINK_ALERT_EVENT_TYPE = 'rink_alert.received';
export const RINK_ALERT_KIND = 'rink_alert';
export const RINK_ALERT_FALLBACK_TITLE = 'A rink alert came in';
export const NOTIFY_CHUNK = 200;

function whenText(iso: string, timeZone: string): string {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  try {
    return new Intl.DateTimeFormat('en-US', {
      timeZone,
      month: 'short',
      day: 'numeric',
      hour: 'numeric',
      minute: '2-digit',
    }).format(d);
  } catch {
    return '';
  }
}

/** "Refrigeration: alarm, Lakeside Arena, Dec 29, 9:05 AM". Never a reading, a note or a person. */
export function rinkAlertNotificationTitle(place: RinkAlertPlace | null): string {
  if (!place) return RINK_ALERT_FALLBACK_TITLE;
  const parts = [place.locationName.trim(), whenText(place.occurredAt, place.timezone)].filter(
    (p) => p !== '',
  );
  return clip([rinkAlertTitle(place.kind, place.module), ...parts].join(', '), 120);
}

export function rinkAlertLink(place: RinkAlertPlace | null, locationId: string | null): string {
  const loc = place?.locationId ?? locationId;
  return loc ? `/app/rink?location=${encodeURIComponent(loc)}` : '/app/rink';
}

/**
 * Two handlers per rink_alert.received: one makes the work order (only for the kinds the link
 * chose; the database keeps one per alert, so a re-run makes nothing new), the other tells the
 * people with rink modules edit at the location (one notification per event and person).
 */
export function createRinkAlertHandlers(deps: {
  rink: RinkLinkPort;
  notifier: RinkNotifier;
}): { type: string; handler: EventHandler }[] {
  const workOrder: EventHandler = {
    name: RINK_ALERT_WORK_ORDER_HANDLER_NAME,
    async run(event: OutboxEvent) {
      await deps.rink.makeWorkOrder(event.id);
    },
  };
  const notify: EventHandler = {
    name: RINK_ALERT_NOTIFY_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const people = [...new Set(await deps.rink.recipients(event.id))];
      if (people.length === 0) return;
      const place = await deps.rink.place(event.id);
      const urgent = place?.kind === 'alarm';
      for (const personIds of chunk(people, NOTIFY_CHUNK)) {
        await ctx.checkpoint();
        await deps.notifier.createNotifications({
          eventId: event.id,
          personIds,
          kind: RINK_ALERT_KIND,
          title: rinkAlertNotificationTitle(place),
          body: null,
          linkPath: rinkAlertLink(place, event.locationId),
          ...(urgent ? { urgency: 'high' as const } : {}),
        });
      }
    },
  };
  return [
    { type: RINK_ALERT_EVENT_TYPE, handler: workOrder },
    { type: RINK_ALERT_EVENT_TYPE, handler: notify },
  ];
}

/**
 * The every-5-minutes poll: asks RinkReports about each link that is due (pending, active, or ended
 * but not yet told), sends the sessions to end, and records the answer or the error. A failed call to one rink
 * never stops the others. Returns counts only.
 */
export async function pollRinkLinks(deps: {
  rink: RinkLinkPort;
  client: RinkClient;
  limit: number;
  deadline: number;
  now?: () => number;
}): Promise<{ links: number; failed: number; new_alerts: number; events: number }> {
  const now = deps.now ?? Date.now;
  const due = await deps.rink.due(deps.limit);
  const out = { links: 0, failed: 0, new_alerts: 0, events: 0 };
  for (const link of due) {
    if (now() > deps.deadline) break;
    out.links += 1;
    const request = pollRequest(link);
    const result = request
      ? await deps.client.poll(request, link.sendSecret)
      : ({ ok: false, error: 'bad_answer' } as const);
    if (!result.ok) out.failed += 1;
    try {
      const r = await deps.rink.answer(link.linkId, result);
      out.new_alerts += r?.newAlerts ?? 0;
      out.events += r?.events ?? 0;
    } catch (e) {
      // The database refused the answer's shape (22023): record it as an answer it cannot use.
      const code = (e as { code?: string | null }).code;
      if (result.ok && code === '22023') {
        out.failed += 1;
        await deps.rink.answer(link.linkId, { ok: false, error: 'bad_answer' });
      } else {
        throw e;
      }
    }
  }
  return out;
}
