// Public interface of the forms domain (form templates and their versions).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/forms may reach this domain. Never import another domain's internal
// files, only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export {
  applyStarterChecklists,
  archiveFormTemplate,
  getFormTemplate,
  getFormVersionsByIds,
  getLatestPublishedVersions,
  listFormTemplates,
  listFormVersions,
  publishFormDraft,
  pushForm,
  saveFormDraft,
  saveFormTemplate,
} from './service';
export type { FormTemplateRow, FormVersionRow, FormVersionSummary } from './service';
