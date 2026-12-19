import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import type { MaintenancePort } from './types';

/**
 * Supabase implementation of the maintenance worker port. The client is the service-role client
 * built in src/lib/cron/jobs.ts. Every call is a service_role worker function; none of them returns
 * a request summary, a description, a note or a person's name. A failure carries the function name
 * and the error code, never a row.
 */
type Client = SupabaseClient<Database>;

export function createMaintenancePort(client: Client): MaintenancePort {
  return {
    async createFromChecklist(eventId) {
      const { data, error } = await client.rpc('create_work_order_from_checklist_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('create_work_order_from_checklist_event', error.code);
      return data ?? null;
    },
    async requestRecipients(eventId) {
      const { data, error } = await client.rpc('worker_maintenance_request_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_maintenance_request_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
    async request(eventId) {
      const { data, error } = await client.rpc('worker_maintenance_request_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_maintenance_request_for_event', error.code);
      const row = data?.[0];
      return row
        ? {
            requestId: row.request_id,
            locationId: row.location_id,
            locationName: row.location_name,
            timezone: row.location_timezone,
            spaceName: row.space_name,
            assetName: row.asset_name,
            urgency: row.urgency,
            status: row.status,
          }
        : null;
    },
    async workOrderRecipients(eventId) {
      const { data, error } = await client.rpc('worker_work_order_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_work_order_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
    async workOrder(eventId) {
      const { data, error } = await client.rpc('worker_work_order_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_work_order_for_event', error.code);
      const row = data?.[0];
      return row
        ? {
            workOrderId: row.work_order_id,
            locationId: row.location_id,
            locationName: row.location_name,
            timezone: row.location_timezone,
            title: row.title,
            priority: row.priority,
            status: row.status,
            dueOn: row.due_on,
            source: row.source,
            spaceName: row.space_name,
            assetName: row.asset_name,
          }
        : null;
    },
    async openPreventive(limit) {
      const { data, error } = await client.rpc('open_preventive_work_orders', {
        ...(limit === undefined ? {} : { p_limit: limit }),
      });
      if (error) throw new PortError('open_preventive_work_orders', error.code);
      return data ?? 0;
    },
    async openMissedChecklist(limit) {
      const { data, error } = await client.rpc('open_missed_checklist_work_orders', {
        ...(limit === undefined ? {} : { p_limit: limit }),
      });
      if (error) throw new PortError('open_missed_checklist_work_orders', error.code);
      return data ?? 0;
    },
  };
}
