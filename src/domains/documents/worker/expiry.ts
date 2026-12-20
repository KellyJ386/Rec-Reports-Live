// Document expiry reminders (slice 7c). The daily sweep emit_document_expiry_reminders writes
// document.expiring (ids, the date and the step only) once per (document, expires_on, step); this
// handler turns each event into notifications for the documents admins of the document's scope,
// named by worker_document_expiry_recipients (nobody once it is archived or its date changed).
//
// Titles name the document's title and the days. A title is an admin-written label of a facility
// document ("Pool operating permit"), and every recipient is a documents admin who can open the
// document anyway, so it is not treated as sensitive; descriptions and file names never go in a
// notification.
import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import { chunk, clip } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import { expiresPhrase } from '@/lib/expiry-text';

/** Ledger name (stored in outbox_event_handlers: add, never rename). */
export const DOCUMENT_EXPIRY_HANDLER_NAME = 'notify_document_expiring';
export const DOCUMENT_EXPIRY_EVENT_TYPE = 'document.expiring';
export const DOCUMENT_EXPIRY_KIND = 'document_expiring';
export const DOCUMENT_EXPIRY_CHUNK = 200;
export const DOCUMENT_EXPIRY_FALLBACK = 'A document is expiring';

export interface DocumentExpiryPlace {
  documentId: string;
  locationId: string | null;
  title: string;
  categoryLabel: string;
  locationName: string | null;
  expiresOn: string;
  step: number;
  daysLeft: number;
}

export interface DocumentExpiryPort {
  /** emit_document_expiry_reminders: returns how many events it wrote. */
  emitReminders(limit?: number): Promise<number>;
  recipients(eventId: string): Promise<{ personId: string; reason: string }[]>;
  place(eventId: string): Promise<DocumentExpiryPlace | null>;
}

export interface DocumentNotifier {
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

/** "Pool permit expires in 7 days (Lakeside)". */
export function documentExpiryTitle(place: DocumentExpiryPlace | null): string {
  if (!place) return DOCUMENT_EXPIRY_FALLBACK;
  const name = place.title.trim() || place.categoryLabel.trim();
  if (name === '') return DOCUMENT_EXPIRY_FALLBACK;
  const at = place.locationName?.trim() ?? '';
  const phrase = expiresPhrase(place.daysLeft);
  return clip(at === '' ? `${name} ${phrase}` : `${name} ${phrase} (${at})`, 120);
}

export function documentExpiryLink(documentId: string | null | undefined): string {
  return documentId ? `/app/admin/documents/${documentId}` : '/app/admin/documents?view=expiring';
}

export function createDocumentExpiryHandler(deps: {
  expiry: DocumentExpiryPort;
  notifier: DocumentNotifier;
}): EventHandler {
  return {
    name: DOCUMENT_EXPIRY_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.expiry.recipients(event.id);
      if (recipients.length === 0) return;
      const place = await deps.expiry.place(event.id);
      const people = [...new Set(recipients.map((r) => r.personId))];
      for (const personIds of chunk(people, DOCUMENT_EXPIRY_CHUNK)) {
        await ctx.checkpoint();
        await deps.notifier.createNotifications({
          eventId: event.id,
          personIds,
          kind: DOCUMENT_EXPIRY_KIND,
          title: documentExpiryTitle(place),
          body: null,
          linkPath: documentExpiryLink(place?.documentId ?? event.entityId),
        });
      }
    },
  };
}

export function createDocumentExpiryHandlers(deps: {
  expiry: DocumentExpiryPort;
  notifier: DocumentNotifier;
}): { type: string; handler: EventHandler }[] {
  return [{ type: DOCUMENT_EXPIRY_EVENT_TYPE, handler: createDocumentExpiryHandler(deps) }];
}

/** Supabase implementation over the service_role worker functions (the client comes from src/lib/cron/jobs.ts). */
export function createDocumentExpiryPort(client: SupabaseClient<Database>): DocumentExpiryPort {
  return {
    async emitReminders(limit) {
      const { data, error } = await client.rpc('emit_document_expiry_reminders', {
        ...(limit === undefined ? {} : { p_limit: limit }),
      });
      if (error) throw new PortError('emit_document_expiry_reminders', error.code);
      return data ?? 0;
    },
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_document_expiry_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_document_expiry_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
    async place(eventId) {
      const { data, error } = await client.rpc('worker_document_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_document_for_event', error.code);
      const row = data?.[0];
      if (!row) return null;
      return {
        documentId: row.document_id,
        locationId: row.location_id,
        title: row.title,
        categoryLabel: row.category_label,
        locationName: row.location_name,
        expiresOn: row.expires_on,
        step: row.step,
        daysLeft: row.days_left,
      };
    },
  };
}
