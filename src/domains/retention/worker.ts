import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import { chunk } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';

/**
 * The nightly retention job's port. The client is the service-role client built in
 * src/lib/cron/jobs.ts. Its only call is the service_role function worker_run_retention, which
 * archives and purges inside the database (a SECURITY DEFINER function owned by postgres): the
 * worker never reads or writes a table. The answer holds counts only (`failed`: batches that
 * failed, were rolled back alone and recorded with their SQLSTATE; the run went on). A failure carries the
 * function name and the error code, never a row.
 */
export type RetentionRun = {
  batches: number;
  archived: number;
  purged: number;
  queued: number;
  failed: number;
};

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
        failed: row?.failed ?? 0,
      };
    },
  };
}

// The first approval of an audit log deletion (20261222000700). approve_audit_destruction writes
// audit_destruction.approved_once (the destruction id only); this handler tells every
// organization-scope audit_log admin except the first approver, named by
// worker_audit_destruction_recipients (nobody once the deletion is no longer waiting). The title
// names nobody and no date range.

/** Ledger name (stored in outbox_event_handlers: add, never rename). */
export const AUDIT_DESTRUCTION_HANDLER_NAME = 'notify_audit_destruction_approved_once';
export const AUDIT_DESTRUCTION_EVENT_TYPE = 'audit_destruction.approved_once';
export const AUDIT_DESTRUCTION_KIND = 'audit_destruction_approved_once';
export const AUDIT_DESTRUCTION_CHUNK = 200;
export const AUDIT_DESTRUCTION_TITLE = 'An audit log deletion needs a second approval';
export const AUDIT_DESTRUCTION_LINK = '/app/admin/retention';

export interface AuditDestructionPort {
  recipients(eventId: string): Promise<{ personId: string; reason: string }[]>;
}

export interface RetentionNotifier {
  createNotifications(input: {
    eventId: string;
    personIds: string[];
    kind: string;
    title: string;
    body?: string | null;
    linkPath?: string | null;
    urgency?: 'normal' | 'high' | 'critical';
  }): Promise<number>;
}

export function createAuditDestructionHandler(deps: {
  destructions: AuditDestructionPort;
  notifier: RetentionNotifier;
}): EventHandler {
  return {
    name: AUDIT_DESTRUCTION_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.destructions.recipients(event.id);
      const people = [...new Set(recipients.map((r) => r.personId))];
      for (const personIds of chunk(people, AUDIT_DESTRUCTION_CHUNK)) {
        await ctx.checkpoint();
        await deps.notifier.createNotifications({
          eventId: event.id,
          personIds,
          kind: AUDIT_DESTRUCTION_KIND,
          title: AUDIT_DESTRUCTION_TITLE,
          body: null,
          linkPath: AUDIT_DESTRUCTION_LINK,
        });
      }
    },
  };
}

export function createAuditDestructionHandlers(deps: {
  destructions: AuditDestructionPort;
  notifier: RetentionNotifier;
}): { type: string; handler: EventHandler }[] {
  return [{ type: AUDIT_DESTRUCTION_EVENT_TYPE, handler: createAuditDestructionHandler(deps) }];
}

/** Supabase implementation over the service_role worker function (the client comes from src/lib/cron/jobs.ts). */
export function createAuditDestructionPort(client: Client): AuditDestructionPort {
  return {
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_audit_destruction_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_audit_destruction_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
  };
}
