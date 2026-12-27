import { chunk, clip } from '@/lib/cron/run-all';
import type { EventHandler } from '@/lib/cron/outbox-types';
import { screenPath } from '../logic';
import type { ReminderMessage, RemindersNotifier, RemindersPort } from './types';

/** Ledger name (stored in outbox_event_handlers: never rename). */
export const REMINDER_HANDLER_NAME = 'notify_reminder_due';
export const REMINDER_KIND = 'reminder';
/** People per create_notifications call. */
export const NOTIFY_CHUNK = 200;

/** "Reminder: <title>". */
export function reminderTitle(message: ReminderMessage): string {
  return clip(`Reminder: ${message.title.trim()}`, 120);
}

/** "<place>. <details>", or the place alone. */
export function reminderBody(message: ReminderMessage): string {
  const place = message.locationName.trim();
  const body = message.body?.trim();
  return clip(body ? `${place}. ${body}` : place, 500);
}

/** One notification per person (event + person + kind), so a re-run creates nothing new. */
export function createReminderHandlers(deps: {
  reminders: RemindersPort;
  notifier: RemindersNotifier;
}): { type: string; handler: EventHandler }[] {
  return [
    {
      type: 'reminder.due',
      handler: {
        name: REMINDER_HANDLER_NAME,
        async run(event, ctx) {
          const people = [...new Set(await deps.reminders.recipients(event.id))];
          if (people.length === 0) return;
          const message = await deps.reminders.message(event.id);
          if (!message) return;
          for (const personIds of chunk(people, NOTIFY_CHUNK)) {
            await ctx.checkpoint();
            await deps.notifier.createNotifications({
              eventId: event.id,
              personIds,
              kind: REMINDER_KIND,
              title: reminderTitle(message),
              body: reminderBody(message),
              linkPath: screenPath(message.screen),
            });
          }
        },
      },
    },
  ];
}
