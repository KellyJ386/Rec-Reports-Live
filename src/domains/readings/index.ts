// Public interface of the readings domain (reading types, readings, the missed-log watch).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/readings may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export {
  applyStarterReadingTypes,
  archiveReadingType,
  listReadingTypes,
  listReadings,
  missedLogsDay,
  readingsDay,
  findReadingBySubmission,
  recordReading,
  saveReadingType,
  setReadingTypeStatus,
} from './service';
export type { DayReading, MissedLog, ReadingRow, ReadingTypeRow } from './service';

// Background worker (the missed-log watch and the notifications). Composed in src/lib/cron.
export {
  CHECKLIST_MISSED_HANDLER_NAME,
  OUT_OF_RANGE_HANDLER_NAME,
  READINGS_EVENT_TYPES,
  READING_MISSED_HANDLER_NAME,
  checklistMissedTitle,
  createReadingsHandlers,
  outOfRangeTitle,
  readingMissedTitle,
  readingsLink,
} from './worker/handlers';
export { createReadingsPort } from './worker/supabase-ports';
export type {
  ReadingPlace,
  ReadingRecipient,
  ReadingsNotifier,
  ReadingsPort,
} from './worker/types';
