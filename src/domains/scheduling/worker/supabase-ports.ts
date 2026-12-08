import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { BookingPort } from './types';

/**
 * Supabase implementation of the scheduling worker port. The client is the service-role client
 * built in src/lib/cron/jobs.ts. Every call is a service_role worker function: the three booking
 * task functions, worker_coverage_gap_recipients and worker_booking_for_event (which never returns
 * the contact name or note). A failure carries the function name and the error code, never a row.
 */
type Client = SupabaseClient<Database>;

export function createBookingPort(client: Client): BookingPort {
  return {
    async createTasks(eventId) {
      const { data, error } = await client.rpc('create_booking_tasks', { p_event_id: eventId });
      if (error) throw new PortError('create_booking_tasks', error.code);
      return data ?? 0;
    },
    async moveTasks(eventId) {
      const { data, error } = await client.rpc('move_booking_tasks', { p_event_id: eventId });
      if (error) throw new PortError('move_booking_tasks', error.code);
      return data ?? 0;
    },
    async cancelTasks(eventId) {
      const { data, error } = await client.rpc('cancel_booking_tasks', { p_event_id: eventId });
      if (error) throw new PortError('cancel_booking_tasks', error.code);
      return data ?? 0;
    },
    async coverageRecipients(eventId) {
      const { data, error } = await client.rpc('worker_coverage_gap_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_coverage_gap_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
    async emitCoverageGaps(withinHours, limit) {
      const { data, error } = await client.rpc('emit_coverage_gap_events', {
        p_within: `${withinHours} hours`,
        ...(limit === undefined ? {} : { p_limit: limit }),
      });
      if (error) throw new PortError('emit_coverage_gap_events', error.code);
      return data ?? 0;
    },
    async booking(eventId) {
      const { data, error } = await client.rpc('worker_booking_for_event', { p_event_id: eventId });
      if (error) throw new PortError('worker_booking_for_event', error.code);
      const row = data?.[0];
      return row
        ? {
            bookingId: row.booking_id,
            locationId: row.location_id,
            locationName: row.location_name,
            timezone: row.location_timezone,
            spaceName: row.space_name,
            startAt: row.start_at,
            endAt: row.end_at,
            status: row.status,
          }
        : null;
    },
  };
}
