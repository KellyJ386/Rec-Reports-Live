// Certification expiry reminders (slice 7b). The daily sweep emit_qualification_expiry_reminders
// writes qualification.expiring (ids, the date and the step only) once per (person qualification,
// expires_on, step); this handler turns each event into notifications for the person and the
// certifications admins over them, named by worker_qualification_expiry_recipients. Titles name the
// qualification and the days only, never the person.
import type { SupabaseClient } from '@supabase/supabase-js';
import type { Database } from '@/lib/supabase/database.types';
import { PortError } from '@/lib/cron/error-class';
import { chunk, clip } from '@/lib/cron/run-all';
import type { EventHandler, HandlerContext, OutboxEvent } from '@/lib/cron/outbox-types';
import { expiresPhrase } from '@/lib/expiry-text';
import type { StaffingNotifier } from './types';

/** Ledger name (stored in outbox_event_handlers: add, never rename). */
export const QUALIFICATION_EXPIRY_HANDLER_NAME = 'notify_qualification_expiring';
export const QUALIFICATION_EXPIRY_EVENT_TYPE = 'qualification.expiring';
export const QUALIFICATION_EXPIRY_KIND = 'qualification_expiring';
export const QUALIFICATION_EXPIRY_CHUNK = 200;

/** Used when the database has no row for the event any more. */
export const OWN_QUALIFICATION_FALLBACK = 'One of your certifications is expiring';
export const ADMIN_QUALIFICATION_FALLBACK = 'A staff certification is expiring';

export interface QualificationExpiryPlace {
  personQualificationId: string;
  qualificationName: string;
  expiresOn: string;
  step: number;
  /** Days from today (organization time zone) when the handler runs. */
  daysLeft: number;
}

export interface QualificationExpiryRecipient {
  personId: string;
  /** own or certifications_admin. */
  reason: string;
}

export interface QualificationExpiryPort {
  /** emit_qualification_expiry_reminders: returns how many events it wrote. */
  emitReminders(limit?: number): Promise<number>;
  recipients(eventId: string): Promise<QualificationExpiryRecipient[]>;
  place(eventId: string): Promise<QualificationExpiryPlace | null>;
}

/** "Your CPR expires in 7 days" / "Someone's CPR expires in 7 days". */
export function qualificationExpiryTitle(
  reason: string,
  place: QualificationExpiryPlace | null,
): string {
  const own = reason === 'own';
  const name = place?.qualificationName.trim() ?? '';
  if (!place || name === '') return own ? OWN_QUALIFICATION_FALLBACK : ADMIN_QUALIFICATION_FALLBACK;
  const phrase = expiresPhrase(place.daysLeft);
  return clip(own ? `Your ${name} ${phrase}` : `Someone's ${name} ${phrase}`, 120);
}

/** The person goes to their home page (their expiring list); admins to the "Expiring" view. */
export function qualificationExpiryLink(reason: string): string {
  return reason === 'own' ? '/app' : '/app/admin/qualifications?view=expiring';
}

export function createQualificationExpiryHandler(deps: {
  expiry: QualificationExpiryPort;
  notifier: StaffingNotifier;
}): EventHandler {
  return {
    name: QUALIFICATION_EXPIRY_HANDLER_NAME,
    async run(event: OutboxEvent, ctx: HandlerContext) {
      const recipients = await deps.expiry.recipients(event.id);
      if (recipients.length === 0) return;
      const place = await deps.expiry.place(event.id);
      const seen = new Set<string>();
      const byReason = new Map<string, string[]>();
      for (const r of recipients) {
        if (seen.has(r.personId)) continue;
        seen.add(r.personId);
        byReason.set(r.reason, [...(byReason.get(r.reason) ?? []), r.personId]);
      }
      for (const [reason, people] of byReason) {
        for (const personIds of chunk(people, QUALIFICATION_EXPIRY_CHUNK)) {
          await ctx.checkpoint();
          await deps.notifier.createNotifications({
            eventId: event.id,
            personIds,
            kind: QUALIFICATION_EXPIRY_KIND,
            title: qualificationExpiryTitle(reason, place),
            body: null,
            linkPath: qualificationExpiryLink(reason),
          });
        }
      }
    },
  };
}

export function createQualificationExpiryHandlers(deps: {
  expiry: QualificationExpiryPort;
  notifier: StaffingNotifier;
}): { type: string; handler: EventHandler }[] {
  return [
    { type: QUALIFICATION_EXPIRY_EVENT_TYPE, handler: createQualificationExpiryHandler(deps) },
  ];
}

/** Supabase implementation over the service_role worker functions (the client comes from src/lib/cron/jobs.ts). */
export function createQualificationExpiryPort(
  client: SupabaseClient<Database>,
): QualificationExpiryPort {
  return {
    async emitReminders(limit) {
      const { data, error } = await client.rpc('emit_qualification_expiry_reminders', {
        ...(limit === undefined ? {} : { p_limit: limit }),
      });
      if (error) throw new PortError('emit_qualification_expiry_reminders', error.code);
      return data ?? 0;
    },
    async recipients(eventId) {
      const { data, error } = await client.rpc('worker_qualification_expiry_recipients', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_qualification_expiry_recipients', error.code);
      return (data ?? []).map((r) => ({ personId: r.person_id, reason: r.reason }));
    },
    async place(eventId) {
      const { data, error } = await client.rpc('worker_qualification_for_event', {
        p_event_id: eventId,
      });
      if (error) throw new PortError('worker_qualification_for_event', error.code);
      const row = data?.[0];
      if (!row) return null;
      return {
        personQualificationId: row.person_qualification_id,
        qualificationName: row.qualification_name,
        expiresOn: row.expires_on,
        step: row.step,
        daysLeft: row.days_left,
      };
    },
  };
}
