import { chunk, clip } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import type { ImportAlertNotifier, ImportAlertPlace, ImportAlertPort } from './types';

/** Ledger name (stored in outbox_event_handlers: add, never rename). */
export const IMPORT_ALERT_HANDLER_NAME = 'notify_schedule_import_failed';

export const IMPORT_EVENT_TYPES = ['schedule_import.failed'] as const;

export const IMPORT_ALERT_KIND = 'schedule_import_failed';

/** People per create_notifications call. */
export const NOTIFY_CHUNK = 200;

/** Used when the database has no source for the event: no name. */
export const IMPORT_ALERT_TITLE = 'Schedule import needs attention';

/**
 * "Schedule import needs attention (<location>)": the place only. Never the source's error, its
 * link or a count; no body.
 */
export function importAlertTitle(place: ImportAlertPlace | null): string {
  const at = (place?.locationName ?? '').trim();
  return at === '' ? IMPORT_ALERT_TITLE : clip(`${IMPORT_ALERT_TITLE} (${at})`, 120);
}

/** Where the alert leads: the imports screen of the location. */
export function importAlertLink(locationId: string | null | undefined): string {
  return locationId
    ? `/app/admin/facility/imports?location=${locationId}`
    : '/app/admin/facility/imports';
}

/**
 * Tells the facility_schedule admins of the location when a source starts failing (the first
 * failure of an episode; worker_import_alert_recipients is empty once the source is back to
 * working, paused or archived). One notification per person and event, so a re-run adds none.
 */
export function createImportAlertHandler(deps: {
  imports: ImportAlertPort;
  notifier: ImportAlertNotifier;
}): EventHandler {
  return {
    name: IMPORT_ALERT_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.imports.recipients(event.id);
      if (recipients.length === 0) return;
      const place = await deps.imports.place(event.id);
      const title = importAlertTitle(place);
      const linkPath = importAlertLink(place?.locationId ?? event.locationId);
      const people = [...new Set(recipients.map((r) => r.personId))];
      for (const personIds of chunk(people, NOTIFY_CHUNK)) {
        await ctx.checkpoint();
        await deps.notifier.createNotifications({
          eventId: event.id,
          personIds,
          kind: IMPORT_ALERT_KIND,
          title,
          body: null,
          linkPath,
        });
      }
    },
  };
}

/** The (type, handler) pairs for the registry's `external` list. */
export function createImportHandlers(deps: {
  imports: ImportAlertPort;
  notifier: ImportAlertNotifier;
}): { type: string; handler: EventHandler }[] {
  return [{ type: 'schedule_import.failed', handler: createImportAlertHandler(deps) }];
}
