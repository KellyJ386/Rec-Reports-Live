// Public interface of the daily log domain (entries, handoffs, categories).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/daily-log may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export {
  archiveCategory,
  findEntryBySubmission,
  getEntry,
  listCategories,
  listEntries,
  listMyReadEntryIds,
  markHandoffRead,
  postEntry,
  reorderCategories,
  saveCategory,
} from './service';
export type { CategoryRow, EntryRow } from './service';

// Background worker (notifications for handoff.posted). Composed in src/lib/cron.
export {
  HANDOFF_EVENT_TYPES,
  HANDOFF_HANDLER_NAME,
  HANDOFF_TITLE,
  createHandoffHandlers,
  createHandoffNotifyHandler,
  handoffTitle,
} from './worker/handlers';
export { createHandoffPort } from './worker/supabase-ports';
export type { EventPlace, HandoffNotifier, HandoffPort, HandoffRecipient } from './worker/types';
