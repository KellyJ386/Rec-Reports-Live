// Public interface of the scheduling domain (the facility schedule: bookings, series, free
// spaces, booking task templates, coverage rules and gaps).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/scheduling may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export * from './month';
export * from './public-links';
export * from './ics';
export { getPublicSchedule } from './public-service';
export type { PublicRead } from './public-service';
export {
  archiveBookingTaskTemplate,
  archiveCoverageRule,
  cancelBooking,
  cancelBookingSeries,
  coverageGaps,
  createBooking,
  createBookingSeries,
  findFreeSpaces,
  getBooking,
  getBookingContact,
  getSeries,
  issuePublicLink,
  listPublicLinks,
  moveBooking,
  setBookingPublicTitle,
  setPublicLinkOptions,
  setSeriesPublicTitle,
  turnOffPublicLink,
  listBookingTaskTemplates,
  listBookings,
  listCoverageRules,
  saveBookingTaskTemplate,
  saveCoverageRule,
  updateBooking,
} from './service';
export type {
  BookingContact,
  BookingDetail,
  BookingRow,
  CoverageGap,
  CoverageRuleRow,
  FreeSpace,
  PublicLinkRow,
  SeriesRow,
  TaskTemplateRow,
} from './service';

// Background worker (booking tasks and coverage gap notifications). Composed in src/lib/cron.
export {
  BOOKING_EVENT_TYPES,
  CANCEL_TASKS_HANDLER_NAME,
  COVERAGE_HANDLER_NAME,
  COVERAGE_TITLE,
  CREATE_TASKS_HANDLER_NAME,
  MOVE_TASKS_HANDLER_NAME,
  coverageLink,
  coverageTitle,
  createBookingHandlers,
  createCoverageNotifyHandler,
} from './worker/handlers';
export { createBookingPort } from './worker/supabase-ports';
export type { BookingNotifier, BookingPlace, BookingPort, CoverageRecipient } from './worker/types';

// Booking requests and the waitlist (Phase 8, 20261225000200).
export * from './requests';
export {
  approveBookingRequest,
  declineBookingRequest,
  getBookingRequest,
  getBookingRequestContact,
  joinWaitlist,
  leaveWaitlist,
  listMyBookingRequests,
  listMyWaitlist,
  listPendingBookingRequests,
  requestBooking,
  withdrawBookingRequest,
} from './requests-service';
export type { BookingRequestRow, BookingRequestContact, WaitlistRow } from './requests-service';
export {
  BOOKING_REQUEST_EVENT_TYPES,
  REQUEST_HANDLER_NAME,
  REQUEST_KINDS,
  WAITLIST_HANDLER_NAME,
  WAITLIST_KIND,
  createBookingRequestHandlers,
  createRequestNotifyHandler,
  createWaitlistNotifyHandler,
} from './worker/request-handlers';
export { createBookingRequestPort } from './worker/request-ports';
export type { RequestPort, RequestRecipient, WaitlistRecipient } from './worker/request-types';
