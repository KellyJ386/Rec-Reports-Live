import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { RemindersPort } from './types';

/**
 * Supabase implementation of the reminders worker port. The client is the service-role client
 * built in src/lib/cron/jobs.ts. A failure carries the function name and the error code, never a row.
 */
export function createRemindersPort(client: SupabaseClient<Database>): RemindersPort {
  return {
    async emitDue(limit) {
      const { data, error } = await client.rpc('emit_due_reminders', {
        ...(limit === undefined ? {} : { p_limit: limit }),
      });
      if (error) throw new PortError('emit_due_reminders', error.code);
      return data ?? 0;
    },
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_reminder_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_reminder_recipients', error.code);
      return (data ?? []).map((r) => r.person_id);
    },
    async message(eventId) {
      const { data, error } = await client.rpc('worker_reminder_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_reminder_for_event', error.code);
      const row = data?.[0];
      if (!row) return null;
      return {
        locationName: row.location_name,
        title: row.title,
        body: row.body,
        screen: row.screen,
      };
    },
  };
}
