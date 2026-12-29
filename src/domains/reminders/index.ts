// Public interface of the reminders domain (recurring reminders and sending them).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/reminders may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export * from './service';

// Background worker. Composed in src/lib/cron.
export {
  REMINDER_HANDLER_NAME,
  createReminderHandlers,
  reminderBody,
  reminderTitle,
} from './worker/handlers';
export { createRemindersPort } from './worker/supabase-ports';
export type { ReminderMessage, RemindersNotifier, RemindersPort } from './worker/types';
