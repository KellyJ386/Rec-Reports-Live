import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { ReadingPlace, ReadingsPort } from './types';

/**
 * Supabase implementation of the readings worker port. The client is the service-role client
 * built in src/lib/cron/jobs.ts. Every call is a service_role worker function; none of them
 * returns a value, a note or a person's name. A failure carries the function name and the error
 * code, never a row.
 */
type Client = SupabaseClient<Database>;

const KINDS: readonly ReadingPlace['kind'][] = ['out_of_range', 'missed', 'checklist_missed'];

export function createReadingsPort(client: Client): ReadingsPort {
  return {
    async flagMissed(limit) {
      const { data, error } = await client.rpc('flag_missed_readings', {
        ...(limit === undefined ? {} : { p_limit: limit }),
      });
      if (error) throw new PortError('flag_missed_readings', error.code);
      return data ?? 0;
    },
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_reading_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_reading_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
    async place(eventId) {
      const { data, error } = await client.rpc('worker_reading_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_reading_for_event', error.code);
      const row = data?.[0];
      if (!row || !(KINDS as readonly string[]).includes(row.kind)) return null;
      return {
        kind: row.kind as ReadingPlace['kind'],
        locationId: row.location_id,
        locationName: row.location_name,
        timezone: row.location_timezone,
        subjectName: row.subject_name,
        at: row.at,
      };
    },
  };
}
