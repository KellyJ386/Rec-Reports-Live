import { chunk } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import { atAGlanceLines, reportEmailBody, reportEmailSubject, reportsLink } from '../logic';
import type { PeriodReportPort } from './types';

/** Ledger name (stored in outbox_event_handlers: add, never rename). */
export const PERIOD_REPORT_HANDLER_NAME = 'send_period_report';
export const PERIOD_REPORT_EVENT_TYPE = 'period_report.due';
/** People per worker_send_period_report call. */
export const SEND_CHUNK = 200;

/**
 * period_report.due sends the period's report email to each current recipient: one notification
 * (kind period_report, in the app and by email, no push) per person, idempotent on the event, the
 * person and the kind, so a re-run sends nothing twice. People who may see the same reports get the
 * same body; the "At a glance" lines only name reports whose source module the person may view.
 * Even with nobody to send to, the run is marked sent (recipient_count 0).
 */
export function createPeriodReportHandler(deps: { reports: PeriodReportPort }): EventHandler {
  return {
    name: PERIOD_REPORT_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const run = await deps.reports.run(event.id);
      if (!run) return;
      const recipients = await deps.reports.recipients(event.id);
      const title = reportEmailSubject(run.period, run.locationName, run.startDate, run.endDate);
      const linkPath = reportsLink(run.locationId, run.startDate, run.endDate);
      if (recipients.length === 0) {
        await deps.reports.send({
          eventId: event.id,
          personIds: [],
          title,
          body: reportEmailBody([]),
          linkPath,
        });
        return;
      }
      const summary = await deps.reports.summary(event.id);
      const seen = new Set<string>();
      const byModules = new Map<string, string[]>();
      for (const r of recipients) {
        if (seen.has(r.personId)) continue;
        seen.add(r.personId);
        const key = [...new Set(r.modules)].sort().join(',');
        byModules.set(key, [...(byModules.get(key) ?? []), r.personId]);
      }
      for (const [key, people] of byModules) {
        const body = reportEmailBody(atAGlanceLines(summary, key === '' ? [] : key.split(',')));
        for (const personIds of chunk(people, SEND_CHUNK)) {
          await ctx.checkpoint();
          await deps.reports.send({ eventId: event.id, personIds, title, body, linkPath });
        }
      }
    },
  };
}

/** The (type, handler) pairs for the registry's `external` list. */
export function createPeriodReportHandlers(deps: {
  reports: PeriodReportPort;
}): { type: string; handler: EventHandler }[] {
  return [{ type: PERIOD_REPORT_EVENT_TYPE, handler: createPeriodReportHandler(deps) }];
}
