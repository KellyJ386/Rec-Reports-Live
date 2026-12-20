import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import { PERIODS, periodSummarySchema, type Period } from '../schemas';
import type { PeriodReportPort } from './types';

/**
 * Supabase implementation of the report email port. The client is the service-role client built in
 * src/lib/cron/jobs.ts. Every call is a service_role worker function (never a table read); none of
 * them returns a person's name. A failure carries the function name and the error code, never a row.
 */
type Client = SupabaseClient<Database>;

const isPeriod = (v: unknown): v is Period =>
  typeof v === 'string' && (PERIODS as readonly string[]).includes(v);

export function createPeriodReportPort(client: Client): PeriodReportPort {
  return {
    async emitDue(limit) {
      const { data, error } = await client.rpc('emit_period_report_events', {
        ...(limit === undefined ? {} : { p_limit: limit }),
      });
      if (error) throw new PortError('emit_period_report_events', error.code);
      return data ?? 0;
    },
    async run(eventId) {
      const { data, error } = await client.rpc('worker_period_report_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_period_report_for_event', error.code);
      const row = data?.[0];
      if (!row || !isPeriod(row.period)) return null;
      return {
        runId: row.run_id,
        locationId: row.location_id,
        locationName: row.location_name,
        timezone: row.location_timezone,
        period: row.period,
        startDate: row.start_date,
        endDate: row.end_date,
        sentAt: row.sent_at,
      };
    },
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_period_report_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_period_report_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, modules: r.modules ?? [] }));
    },
    async summary(eventId) {
      const { data, error } = await client.rpc('worker_period_report_summary', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_period_report_summary', error.code);
      const parsed = periodSummarySchema.safeParse(data ?? {});
      if (!parsed.success) throw new PortError('worker_period_report_summary', 'shape');
      return parsed.data;
    },
    async send(input) {
      const { data, error } = await client.rpc('worker_send_period_report', {
        p_event_id: input.eventId,
        p_person_ids: input.personIds,
        p_title: input.title,
        p_body: input.body,
        p_link: input.linkPath,
      });
      if (error) throw new PortError('worker_send_period_report', error.code);
      return data ?? 0;
    },
  };
}
