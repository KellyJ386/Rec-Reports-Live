import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database, Json } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { RinkLinkPort } from './types';

/**
 * Supabase implementation of the RinkReports add-on worker port. The client is the service-role
 * client built in src/lib/cron/jobs.ts; every call is a service_role worker function. A failure
 * carries the function name and the error code, never a row or a secret.
 */
type Client = SupabaseClient<Database>;

export function createRinkLinkPort(client: Client): RinkLinkPort {
  return {
    async due(limit) {
      const { data, error } = await client.rpc('worker_rink_links_due', { p_limit: limit });
      if (error) throw new PortError('worker_rink_links_due', error.code);
      return (data ?? []).map((r) => ({
        linkId: r.link_id,
        rinkRef: r.rink_ref,
        state: r.state,
        sendSecret: r.send_secret,
        wantCounts: r.want_counts,
        endSessions: r.end_sessions,
      }));
    },
    async answer(linkId, result) {
      const args = result.ok
        ? {
            p_link_id: linkId,
            p_error: null,
            p_link_state: result.data.link_state,
            p_counts: (result.data.counts ?? null) as Json | null,
            p_counts_as_of: result.data.counts_as_of ?? null,
            p_alerts: (result.data.alerts ?? null) as Json | null,
          }
        : {
            p_link_id: linkId,
            p_error: result.error,
            p_link_state: null,
            p_counts: null,
            p_counts_as_of: null,
            p_alerts: null,
          };
      const { data, error } = await client.rpc('worker_rink_link_answer', args);
      if (error) throw new PortError('worker_rink_link_answer', error.code);
      if (!data || typeof data !== 'object' || Array.isArray(data)) return null;
      const d = data as { new_alerts?: unknown; events?: unknown };
      return {
        newAlerts: typeof d.new_alerts === 'number' ? d.new_alerts : 0,
        events: typeof d.events === 'number' ? d.events : 0,
      };
    },
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_rink_alert_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_rink_alert_recipients', error.code);
      return (data ?? []).map((r) => r.person_id);
    },
    async place(eventId) {
      const { data, error } = await client.rpc('worker_rink_alert_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_rink_alert_for_event', error.code);
      const row = data?.[0];
      if (!row) return null;
      return {
        locationId: row.location_id,
        locationName: row.location_name,
        timezone: row.location_timezone,
        linkId: row.link_id,
        kind: row.kind,
        module: row.module,
        tile: row.tile,
        occurredAt: row.occurred_at,
      };
    },
    async makeWorkOrder(eventId) {
      const { data, error } = await client.rpc('create_work_order_from_rink_alert', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('create_work_order_from_rink_alert', error.code);
      return data ?? null;
    },
  };
}
