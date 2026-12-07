import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { HandoffPort } from './types';

/**
 * Supabase implementation of the daily log worker port. The client is the service-role client
 * built in src/lib/cron/jobs.ts. worker_handoff_recipients returns person ids and a reason;
 * worker_place_for_event returns the location and space names. Neither returns an entry body. A
 * failure carries the function name and the error code, never a row.
 */
type Client = SupabaseClient<Database>;

export function createHandoffPort(client: Client): HandoffPort {
  return {
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_handoff_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_handoff_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
    async place(eventId) {
      const { data, error } = await client.rpc('worker_place_for_event', { p_event_id: eventId });
      if (error) throw new PortError('worker_place_for_event', error.code);
      const row = data?.[0];
      return row ? { locationName: row.location_name, spaceName: row.space_name } : null;
    },
  };
}
