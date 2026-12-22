// Public interface of the documents domain (slice 7c: facility documents with versions, audience
// and expiry reminders).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/documents may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export {
  addDocumentVersion,
  archiveDocument,
  createDocument,
  getDocument,
  listDocumentCategories,
  listDocumentVersions,
  listDocuments,
  openDocumentVersion,
  updateDocument,
} from './service';
export type {
  DocumentCategory,
  DocumentFilter,
  DocumentListRow,
  DocumentRow,
  DocumentVersionRow,
  OpenedDocument,
} from './service';
// Background worker (expiry reminders). Composed in src/lib/cron.
export {
  DOCUMENT_EXPIRY_EVENT_TYPE,
  DOCUMENT_EXPIRY_FALLBACK,
  DOCUMENT_EXPIRY_HANDLER_NAME,
  DOCUMENT_EXPIRY_KIND,
  createDocumentExpiryHandlers,
  createDocumentExpiryPort,
  documentExpiryLink,
  documentExpiryTitle,
} from './worker/expiry';
export type { DocumentExpiryPlace, DocumentExpiryPort, DocumentNotifier } from './worker/expiry';
