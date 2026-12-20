import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';

/**
 * The nightly retention job's port. The client is the service-role client built in
 * src/lib/cron/jobs.ts. Its only call is the service_role function worker_run_retention, which
 * archives and purges inside the database (a SECURITY DEFINER function owned by postgres): the
 * worker never reads or writes a table. The answer holds counts only. A failure carries the
 * function name and the error code, never a row.
 */
export type RetentionRun = { batches: number; archived: number; purged: number; queued: number };

export type RetentionPort = {
  run(maxRows: number, maxSeconds: number): Promise<RetentionRun>;
};

type Client = SupabaseClient<Database>;

export function createRetentionPort(client: Client): RetentionPort {
  return {
    async run(maxRows, maxSeconds) {
      const { data, error } = await client.rpc('worker_run_retention', {
        p_max_rows: maxRows,
        p_max_seconds: maxSeconds,
      });
      if (error) throw new PortError('worker_run_retention', error.code);
      const row = data?.[0];
      return {
        batches: row?.batches ?? 0,
        archived: row?.archived ?? 0,
        purged: row?.purged ?? 0,
        queued: row?.queued ?? 0,
      };
    },
  };
}
