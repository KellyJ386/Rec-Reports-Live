// Public interface of the checklists domain (assignments and runs).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/checklists may reach this domain. Never import another domain's internal
// files, only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export {
  archiveAssignment,
  findRunBySubmission,
  getRun,
  listAssignments,
  listFinishedRuns,
  listOpenRuns,
  saveAssignment,
  submitAdHocRun,
  submitRun,
} from './service';
export type { AssignmentRow, RunDetail, RunRow } from './service';

// Background worker (run generation and the missed sweep). Composed in src/lib/cron.
export { createChecklistPort } from './worker/supabase-ports';
export { runChecklistSweep } from './worker/sweep';
export type { ChecklistSweepResult } from './worker/sweep';
export type { ChecklistPort } from './worker/types';
