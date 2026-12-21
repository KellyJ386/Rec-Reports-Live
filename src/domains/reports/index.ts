// Public interface of the reports domain (slices 7d and 7e: reports, trends and exports; weekly,
// monthly, quarterly and year-end report emails).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside src/domains/reports
// may reach this domain. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export { buildCsv, csvField, guardFormula } from './csv';
export { buildXlsx, sheetName, xlsxValue } from './xlsx';
export { buildExportPdf } from './pdf';
export {
  exportReport,
  getReport,
  listPeriodReportPeople,
  setPeriodReportRecipient,
} from './service';
export type { PeriodReportPerson } from './service';
// Background worker (report emails). Composed in src/lib/cron.
export {
  PERIOD_REPORT_EVENT_TYPE,
  PERIOD_REPORT_HANDLER_NAME,
  createPeriodReportHandler,
  createPeriodReportHandlers,
} from './worker/handlers';
export { createPeriodReportPort } from './worker/supabase-ports';
export type { PeriodReportPort, PeriodReportRecipient, PeriodReportRun } from './worker/types';
