// Public interface of the time clock domain (Phase 5c: punches, fixes, the day view, "My time",
// and the no-show and missed clock-out sweep).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/time-clock may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export * from './timesheet-schemas';
export * from './timesheet-logic';
export * from './payroll-file';
export * from './timesheet-service';
export * from './kiosk-service';
export {
  OPEN_PUNCH_LIMIT,
  addPunch,
  clockIn,
  clockOut,
  fixPunch,
  getMyOpenPunch,
  getPunch,
  getTimeClockDay,
  listMyPunches,
  listOpenPunches,
} from './service';
export type * from './rpc';
export type { DayRow, MyOpenPunch, MyPunchRow, OpenPunch, PunchRow } from './service';
// Background worker (the exception sweep's notifications). Composed in src/lib/cron.
export {
  ADMIN_OPEN_TITLE,
  MISSED_CLOCK_OUT_HANDLER_NAME,
  NO_SHOW_HANDLER_NAME,
  NO_SHOW_TITLE,
  OWN_PUNCH_TITLE,
  TIME_CLOCK_EVENT_TYPES,
  createTimeClockHandlers,
  missedClockOutTitle,
  noShowTitle,
  timeClockLink,
} from './worker/handlers';
export { createTimeClockPort } from './worker/supabase-ports';
export type {
  TimeClockNotifier,
  TimeClockPlace,
  TimeClockPort,
  TimeClockRecipient,
} from './worker/types';
