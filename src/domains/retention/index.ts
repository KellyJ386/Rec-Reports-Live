// Public interface of the retention domain (slice 7a: keep periods, archives, the nightly purge,
// legal holds and the two-admin audit log deletion).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/retention may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export {
  ARCHIVE_LIST_LIMIT,
  DESTRUCTION_LIST_LIMIT,
  HOLD_LIST_LIMIT,
  approveAuditDestruction,
  cancelAuditDestruction,
  downloadRetentionArchive,
  getLegalHold,
  getRetentionOverview,
  listAuditDestructions,
  listLegalHolds,
  listLocationSettings,
  listRetentionArchives,
  placeLegalHold,
  releaseLegalHold,
  setRetentionSetting,
} from './service';
export type {
  ArchiveDownload,
  AuditDestruction,
  LegalHold,
  LocationSetting,
  RetentionArchive,
  RetentionOverviewRow,
} from './service';
// The nightly job (composed in src/lib/cron).
export { createRetentionPort, type RetentionPort, type RetentionRun } from './worker';
// The first-approval notice of an audit log deletion (drained in src/lib/cron).
export {
  AUDIT_DESTRUCTION_EVENT_TYPE,
  AUDIT_DESTRUCTION_HANDLER_NAME,
  createAuditDestructionHandlers,
  createAuditDestructionPort,
  type AuditDestructionPort,
  type RetentionNotifier,
} from './worker';
