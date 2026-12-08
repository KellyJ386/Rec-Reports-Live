import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { TimeClockPort } from './types';

/**
 * Supabase implementation of the time clock worker port. The client is the service-role client
 * built in src/lib/cron/jobs.ts. Every call is a service_role worker function; none of them returns
 * a person's name or a fix reason. A failure carries the function name and the error code, never a
 * row.
 */
type Client = SupabaseClient<Database>;

export function createTimeClockPort(client: Client): TimeClockPort {
  return {
    async flagExceptions(limit) {
      const { data, error } = await client.rpc('flag_time_clock_exceptions', {
        ...(limit === undefined ? {} : { p_limit: limit }),
      });
      if (error) throw new PortError('flag_time_clock_exceptions', error.code);
      return data ?? 0;
    },
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_time_clock_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_time_clock_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
    async place(eventId) {
      const { data, error } = await client.rpc('worker_time_clock_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_time_clock_for_event', error.code);
      const row = data?.[0];
      if (!row || (row.kind !== 'no_show' && row.kind !== 'missed_clock_out')) return null;
      return {
        kind: row.kind,
        locationId: row.location_id,
        locationName: row.location_name,
        timezone: row.location_timezone,
        shiftId: row.shift_id,
        punchId: row.punch_id,
        startsAt: row.starts_at,
      };
    },
  };
}
