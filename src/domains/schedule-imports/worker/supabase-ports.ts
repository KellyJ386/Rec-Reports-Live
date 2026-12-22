import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { ImportAlertPort } from './types';

/**
 * Supabase implementation of the import alert port. The client is the service-role client built in
 * src/lib/cron/jobs.ts. Both calls are service_role worker functions; neither returns a link, an
 * error text or a count. A failure carries the function name and the error code, never a row.
 */
type Client = SupabaseClient<Database>;

export function createImportAlertPort(client: Client): ImportAlertPort {
  return {
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_import_alert_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_import_alert_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
    async place(eventId) {
      const { data, error } = await client.rpc('worker_import_alert_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_import_alert_for_event', error.code);
      const row = data?.[0];
      return row
        ? {
            sourceId: row.source_id,
            locationId: row.location_id,
            locationName: row.location_name,
            sourceName: row.source_name,
          }
        : null;
    },
  };
}
