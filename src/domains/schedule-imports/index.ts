// Public interface of the schedule-imports domain (outside schedule imports): the pure pieces.
// The database wiring (`sync.ts`, `service.ts`, `worker/`) is added with the SQL functions and is
// server-only; the network pieces live in src/lib/net.
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/schedule-imports may reach this domain.
export * from './types';
export * from './schemas';
export * from './logic';
export { buildMapper, mapEvents, placesFound } from './mapping';
export type { MappingConfig, Mapper } from './mapping';
export { parseIcs } from './readers/ics';
export { parseCsv } from './readers/csv';
export { readDaySmart } from './readers/daysmart-core';
export { previewFeed, runSync, sweepSources, windowFor } from './sync-core';
export type {
  PreviewConfig,
  PreviewEvent,
  PreviewResult,
  RunSyncOptions,
  SweepResult,
  SyncFile,
  SyncOutcome,
} from './sync-core';

// Services (reads through RLS, every change an RPC) and "Sync now" / "Test connection".
export {
  RUNS_SHOWN,
  confirmRemoval,
  deleteKindRule,
  deletePlaceRule,
  getSource,
  importScheduleStatus,
  listKindRules,
  listPlaceRules,
  listRuns,
  listSources,
  placeSuggestions,
  saveKindRule,
  savePlaceRule,
  saveSource,
  setDaysmartKeys,
  setFeedLink,
  setSourceStatus,
  syncNow,
  testFeed,
  uploadFile,
} from './service';
export type {
  ImportStatusRow,
  KindRuleRow,
  PlaceRuleRow,
  RunRow,
  SourceRow,
  SyncSummary,
  TestLocation,
  UploadInput,
} from './service';

// The cron's sweep (server-only; composed in src/lib/cron).
export { DUE_SOURCES_LIMIT, runDueImports } from './sync';

// Background worker (the failure alert). Composed in src/lib/cron.
export {
  IMPORT_ALERT_HANDLER_NAME,
  IMPORT_ALERT_KIND,
  IMPORT_ALERT_TITLE,
  IMPORT_EVENT_TYPES,
  createImportAlertHandler,
  createImportHandlers,
  importAlertLink,
  importAlertTitle,
} from './worker/handlers';
export { createImportAlertPort } from './worker/supabase-ports';
export type {
  ImportAlertNotifier,
  ImportAlertPlace,
  ImportAlertPort,
  ImportAlertRecipient,
} from './worker/types';
