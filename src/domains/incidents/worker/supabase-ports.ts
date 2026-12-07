import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { IncidentPort, ReportSnapshot } from './types';

/**
 * Supabase implementation of the incidents worker port. The client is the service-role client
 * built in src/lib/cron/jobs.ts. Only the two service_role worker functions are called; neither
 * returns a summary, a name or an injury detail. A failure carries the function name and the
 * error code, never a row.
 */
type Client = SupabaseClient<Database>;

export function createIncidentPort(client: Client): IncidentPort {
  return {
    async reportForEvent(eventId): Promise<ReportSnapshot | null> {
      const { data, error } = await client.rpc('worker_incident_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_incident_for_event', error.code);
      const row = data?.[0];
      if (!row) return null;
      return {
        incidentId: row.incident_id,
        kind: row.kind,
        locationId: row.location_id,
        locationName: row.location_name,
        timezone: row.location_timezone,
        spaceName: row.space_name,
        occurredAt: row.occurred_at,
        status: row.status,
      };
    },
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_incident_event_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_incident_event_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
  };
}
