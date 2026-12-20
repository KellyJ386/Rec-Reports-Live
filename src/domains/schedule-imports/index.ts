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
