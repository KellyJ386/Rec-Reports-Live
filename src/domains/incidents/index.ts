// Public interface of the incidents domain (incident and accident reports).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/incidents may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export {
  addReportNote,
  archiveLookup,
  findIncidentBySubmission,
  getReport,
  getSensitiveDetails,
  listAccidentSummaries,
  listHistory,
  listLookups,
  listParties,
  listReports,
  reorderLookups,
  saveLookup,
  submitAccident,
  submitIncident,
  transitionReport,
} from './service';
export type {
  AccidentSummary,
  HistoryRow,
  LookupRow,
  PartyRow,
  ReportDetail,
  ReportFilter,
  ReportRow,
  SensitiveDetails,
} from './service';

// Photos and the PDF (slice 4d).
export {
  addReportPhoto,
  listReportPhotos,
  openReportPhoto,
  recordReportExport,
  removeReportPhoto,
} from './photos';
export type { ReportPhoto } from './photos';
export { buildReportPdf, toPdfText } from './pdf';
export type { PdfBlock, ReportPdfInput } from './pdf';

// Background worker (notifications for incident and accident events). Composed in src/lib/cron.
export {
  INCIDENT_EVENT_TYPES,
  INCIDENT_HANDLER_NAME,
  createIncidentHandlers,
  createIncidentNotifyHandler,
} from './worker/handlers';
export { createIncidentPort } from './worker/supabase-ports';
export type {
  IncidentNotifier,
  IncidentPort,
  IncidentRecipient,
  ReportSnapshot,
} from './worker/types';
