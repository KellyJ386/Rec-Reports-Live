import { chunk, clip } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import type { MaintenanceNotifier, MaintenancePort, RequestPlace, WorkOrderPlace } from './types';

/** Ledger names (stored in outbox_event_handlers: add, never rename). */
export const CHECKLIST_WORK_ORDER_HANDLER_NAME = 'create_work_order_from_checklist';
export const REQUESTED_HANDLER_NAME = 'notify_maintenance_requested';
export const ASSIGNED_HANDLER_NAME = 'notify_work_order_assigned';
export const COMPLETED_HANDLER_NAME = 'notify_work_order_completed';

export const MAINTENANCE_EVENT_TYPES = [
  'checklist.item_failed_maintenance',
  'maintenance.requested',
  'work_order.assigned',
  'work_order.completed',
] as const;

export const REQUESTED_KIND = 'maintenance_requested';
export const ASSIGNED_KIND = 'work_order_assigned';
export const COMPLETED_KIND = 'work_order_completed';

/** People per create_notifications call. */
export const NOTIFY_CHUNK = 200;

/** Used when the database has no request for the event: no name. */
export const REQUESTED_TITLE = 'An urgent problem was reported';
export const ASSIGNED_TITLE = 'A work order was given to you';
export const COMPLETED_TITLE = 'Your problem report was fixed';

/**
 * The title of an urgent problem report: the place (location, then the asset or space), never the
 * summary and never the reporter.
 */
export function requestedTitle(place: RequestPlace | null): string {
  if (!place) return REQUESTED_TITLE;
  const where = (place.assetName ?? '').trim() || (place.spaceName ?? '').trim();
  const at = place.locationName.trim();
  if (at === '' && where === '') return REQUESTED_TITLE;
  if (where === '') return clip(`Urgent problem reported at ${at}`, 120);
  return clip(at === '' ? `Urgent problem: ${where}` : `Urgent problem at ${at}: ${where}`, 120);
}

/**
 * The title of a work order notification. To the owner (assigned): the work order's title and the
 * location. To the reporter (completed): the place only, "Your problem report was fixed (<location>)",
 * never the work order's title (an admin wrote it for the team, not for the reporter).
 */
export function workOrderTitle(
  kind: 'assigned' | 'completed',
  place: WorkOrderPlace | null,
): string {
  if (kind === 'completed') {
    const at = (place?.locationName ?? '').trim();
    return at === '' ? COMPLETED_TITLE : clip(`${COMPLETED_TITLE} (${at})`, 120);
  }
  if (!place) return ASSIGNED_TITLE;
  const name = place.title.trim();
  if (name === '') return ASSIGNED_TITLE;
  const at = place.locationName.trim();
  return clip(
    at === '' ? `Work order for you: ${name}` : `Work order for you: ${name} (${at})`,
    120,
  );
}

/** Where a notification leads. */
export function maintenanceLink(
  reason: string,
  ids: { workOrderId?: string; locationId?: string | null },
) {
  if (reason === 'maintenance_admin') {
    return ids.locationId
      ? `/app/admin/maintenance?location=${ids.locationId}`
      : '/app/admin/maintenance';
  }
  if (reason === 'assignee' && ids.workOrderId) return `/app/maintenance/orders/${ids.workOrderId}`;
  return '/app/maintenance';
}

/** A handler that runs one worker function for the event. Each function is safe to run twice. */
export function createChecklistWorkOrderHandler(deps: {
  maintenance: MaintenancePort;
}): EventHandler {
  return {
    name: CHECKLIST_WORK_ORDER_HANDLER_NAME,
    async run(event: OutboxEvent) {
      await deps.maintenance.createFromChecklist(event.id);
    },
  };
}

/** Sends one notification per person (event + person + kind), so a re-run creates nothing new. */
async function notifyPeople(
  deps: { notifier: MaintenanceNotifier },
  ctx: HandlerContext,
  event: OutboxEvent,
  recipients: readonly { personId: string; reason: string }[],
  make: (reason: string) => { kind: string; title: string; linkPath: string; urgency?: 'high' },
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
        ...(note.urgency ? { urgency: note.urgency } : {}),
      });
    }
  }
}

/**
 * Tells the maintenance admins (worker_maintenance_request_recipients: nobody unless the request
 * is urgent and still new; the reporter excluded) about an urgent problem report.
 */
export function createRequestedNotifyHandler(deps: {
  maintenance: MaintenancePort;
  notifier: MaintenanceNotifier;
}): EventHandler {
  return {
    name: REQUESTED_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.maintenance.requestRecipients(event.id);
      if (recipients.length === 0) return;
      const place = await deps.maintenance.request(event.id);
      const locationId = place?.locationId ?? event.locationId;
      const title = requestedTitle(place);
      await notifyPeople(deps, ctx, event, recipients, (reason) => ({
        kind: REQUESTED_KIND,
        title,
        linkPath: maintenanceLink(reason, { locationId }),
        urgency: 'high',
      }));
    },
  };
}

/**
 * work_order.assigned tells the owner; work_order.completed tells whoever reported the request it
 * came from (worker_work_order_recipients holds both rules: nobody once it changed again).
 */
export function createWorkOrderNotifyHandler(
  kind: 'assigned' | 'completed',
  deps: { maintenance: MaintenancePort; notifier: MaintenanceNotifier },
): EventHandler {
  return {
    name: kind === 'assigned' ? ASSIGNED_HANDLER_NAME : COMPLETED_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.maintenance.workOrderRecipients(event.id);
      if (recipients.length === 0) return;
      const place = await deps.maintenance.workOrder(event.id);
      const title = workOrderTitle(kind, place);
      await notifyPeople(deps, ctx, event, recipients, (reason) => ({
        kind: kind === 'assigned' ? ASSIGNED_KIND : COMPLETED_KIND,
        title,
        linkPath: maintenanceLink(reason, {
          workOrderId: place?.workOrderId ?? event.entityId,
          locationId: place?.locationId ?? event.locationId,
        }),
      }));
    },
  };
}

/**
 * The (type, handler) pairs for the registry's `external` list: a failed checklist item opens its
 * work order, an urgent report tells the maintenance admins, an assignment tells the owner and a
 * finished work order tells the person who reported the problem. asset.out_of_service and
 * asset.back_in_service have no recipients in the database (the warning is on the booking form),
 * so no handler is registered for them.
 */
export function createMaintenanceHandlers(deps: {
  maintenance: MaintenancePort;
  notifier: MaintenanceNotifier;
}): { type: string; handler: EventHandler }[] {
  return [
    { type: 'checklist.item_failed_maintenance', handler: createChecklistWorkOrderHandler(deps) },
    { type: 'maintenance.requested', handler: createRequestedNotifyHandler(deps) },
    { type: 'work_order.assigned', handler: createWorkOrderNotifyHandler('assigned', deps) },
    { type: 'work_order.completed', handler: createWorkOrderNotifyHandler('completed', deps) },
  ];
}
