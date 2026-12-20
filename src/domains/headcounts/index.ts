// Public interface of the headcounts domain (counting points and counts).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/headcounts may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export {
  archivePoint,
  findCountBySubmission,
  listCounts,
  listPoints,
  recordCount,
  savePoint,
} from './service';
export type { CountRow, PointRow } from './service';

// Background worker (notifications for headcount.over_capacity). Composed in src/lib/cron.
export {
  OVER_CAPACITY_EVENT_TYPES,
  OVER_CAPACITY_HANDLER_NAME,
  createOverCapacityHandlers,
  createOverCapacityNotifyHandler,
  overCapacityTitle,
} from './worker/handlers';
export { createOverCapacityPort } from './worker/supabase-ports';
export type {
  CountPlace,
  OverCapacityNotifier,
  OverCapacityPort,
  OverCapacityRecipient,
} from './worker/types';
