import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { HandoffPort } from './types';

/**
 * Supabase implementation of the daily log worker port. The client is the service-role client
 * built in src/lib/cron/jobs.ts. Only worker_handoff_recipients is called; it returns person ids
 * and a reason, never an entry body or a name. A failure carries the function name and the error
 * code, never a row.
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
  };
}
