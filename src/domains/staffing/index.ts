// Public interface of the staffing domain (positions, qualifications, schedules, shifts,
// templates, availability, time off, swaps, drops and open-shift claims).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/staffing may reach this domain. Never import another domain's internal
// files, only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export {
  addAvailability,
  addTemplateItem,
  applyTemplate,
  archivePosition,
  archiveQualification,
  archiveTemplate,
  assignShift,
  cancelClaim,
  cancelShift,
  cancelSwap,
  cancelTimeOff,
  createSchedule,
  createShift,
  decideClaim,
  decideSwap,
  decideTimeOff,
  getMyNextShift,
  getSchedule,
  getShift,
  getShiftsByIds,
  getTemplate,
  listClaimableShifts,
  listShiftOverrides,
  listSwapCandidates,
  positionShiftsMissingQualification,
  listClaimsAwaitingDecision,
  listExpiringQualifications,
  listMyAvailability,
  listMyExpiringQualifications,
  listMyClaims,
  listMySwaps,
  listMyTimeOff,
  listMyUpcomingShifts,
  listPendingTimeOff,
  listPositions,
  listQualificationHolders,
  listQualifications,
  listScheduleShifts,
  listSchedules,
  listSwapsAwaitingDecision,
  listTemplateItems,
  listTemplates,
  publishSchedule,
  removeAvailability,
  removePersonQualification,
  removeTemplateItem,
  requestClaim,
  requestDrop,
  requestSwap,
  requestTimeOff,
  respondToSwap,
  saveQualification,
  savePosition,
  saveTemplate,
  setPersonQualification,
  setShiftSpace,
  setTemplateItemSpace,
  updateShift,
} from './service';
export * from './shift-feed';
export {
  getMyShiftFeed,
  issueMyShiftFeed,
  readShiftFeed,
  turnOffMyShiftFeed,
} from './shift-feed-service';
export type { MyShiftFeed, ShiftFeedRead } from './shift-feed-service';
export type {
  AssignResult,
  AvailabilityRow,
  ClaimRow,
  ClaimableShift,
  ExpiringQualificationRow,
  MyExpiringQualificationRow,
  PersonQualificationRow,
  PositionRow,
  QualificationRow,
  ScheduleRow,
  ShiftOverride,
  ShiftRow,
  SwapCandidate,
  SwapRow,
  TemplateApplyRow,
  TemplateItemRow,
  TemplateRow,
  TimeOffRow,
} from './service';

// Background worker (notifications for staffing events). Composed in src/lib/cron.
export {
  STAFFING_EVENT_TYPES,
  STAFFING_HANDLER_NAME,
  createStaffingHandlers,
  createStaffingNotifyHandler,
} from './worker/handlers';
export { createStaffingPort } from './worker/supabase-ports';
export type {
  ShiftSnapshot,
  StaffingNotifier,
  StaffingPort,
  StaffingRecipient,
} from './worker/types';

// Certification expiry reminders (slice 7b). Composed in src/lib/cron.
export {
  ADMIN_QUALIFICATION_FALLBACK,
  OWN_QUALIFICATION_FALLBACK,
  QUALIFICATION_EXPIRY_EVENT_TYPE,
  QUALIFICATION_EXPIRY_HANDLER_NAME,
  QUALIFICATION_EXPIRY_KIND,
  createQualificationExpiryHandlers,
  createQualificationExpiryPort,
  qualificationExpiryLink,
  qualificationExpiryTitle,
} from './worker/qualification-expiry';
export type {
  QualificationExpiryPlace,
  QualificationExpiryPort,
  QualificationExpiryRecipient,
} from './worker/qualification-expiry';
