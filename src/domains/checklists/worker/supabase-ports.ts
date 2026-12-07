import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { ChecklistPort } from './types';

/**
 * Supabase implementation of the checklist worker port. The client must be the service-role
 * client built in src/lib/cron/jobs.ts. Only the two service_role worker functions are called;
 * no table is read or written directly. Both functions are idempotent.
 */
type Client = SupabaseClient<Database>;

export function createChecklistPort(client: Client): ChecklistPort {
  return {
    async generateRuns(horizonHours) {
      const { data, error } = await client.rpc('generate_checklist_runs', {
        p_horizon_hours: horizonHours,
      });
      if (error) throw new PortError('generate_checklist_runs', error.code);
      return data ?? 0;
    },
    async markMissed() {
      const { data, error } = await client.rpc('mark_missed_checklist_runs');
      if (error) throw new PortError('mark_missed_checklist_runs', error.code);
      return data ?? 0;
    },
  };
}
