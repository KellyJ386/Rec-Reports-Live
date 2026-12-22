import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { RequestPort } from './request-types';

/**
 * Supabase implementation of the request and waitlist worker port: three service_role worker
 * functions that return ids, names and times only. A failure carries the function name and the
 * error code, never a row.
 */
type Client = SupabaseClient<Database>;

export function createBookingRequestPort(client: Client): RequestPort {
  return {
    async requestRecipients(eventId) {
      const { data, error } = await client.rpc('worker_booking_request_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_booking_request_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
    async requestPlace(eventId) {
      const { data, error } = await client.rpc('worker_booking_request_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_booking_request_for_event', error.code);
      const row = data?.[0];
      return row
        ? {
            locationId: row.location_id,
            locationName: row.location_name,
            timezone: row.location_timezone,
            spaceName: row.space_name,
            startAt: row.start_at,
            endAt: row.end_at,
          }
        : null;
    },
    async waitlistRecipients(eventId) {
      const { data, error } = await client.rpc('worker_waitlist_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_waitlist_recipients', error.code);
      return (data ?? []).map((r) => ({
        personId: r.person_id,
        entryId: r.entry_id,
        locationId: r.location_id,
        locationName: r.location_name,
        timezone: r.location_timezone,
        spaceName: r.space_name,
        startAt: r.window_start,
        endAt: r.window_end,
      }));
    },
  };
}
