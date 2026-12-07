import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { OverCapacityPort } from './types';

/**
 * Supabase implementation of the headcounts worker port. The client is the service-role client
 * built in src/lib/cron/jobs.ts. Only worker_over_capacity_recipients is called; it returns
 * person ids and a reason. A failure carries the function name and the error code, never a row.
 */
type Client = SupabaseClient<Database>;

export function createOverCapacityPort(client: Client): OverCapacityPort {
  return {
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_over_capacity_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_over_capacity_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
  };
}
