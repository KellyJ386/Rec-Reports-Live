/**
 * Time budgets for the cron routes. Each route exports `maxDuration = 60` (seconds), which every
 * Vercel plan allows (a longer limit needs a plan or setting that raises it; raise these
 * together). A run stops starting new work after SOFT_BUDGET_MS, finishes the item in hand, and
 * leaves the function 15 seconds of slack before the platform would kill it.
 *
 * Lock seconds must exceed the worst case of one batch, so a slow batch is not reclaimed by the
 * next run while it is still working: HARD_BUDGET_MS (when processing stops) + the longest single
 * item, well inside LOCK_SECONDS.
 */
export const MAX_DURATION_SECONDS = 60;
/** No new batch is claimed after this. */
export const SOFT_BUDGET_MS = 35_000;
/** Claimed items not started by this point are left to their lock (never half-done). */
export const HARD_BUDGET_MS = 45_000;
export const LOCK_SECONDS = 120;
export const OUTBOX_BATCH_SIZE = 5;
export const DELIVERY_BATCH_SIZE = 10;
/** Every outbound HTTP call (Resend, push services) gives up after this long. */
export const OUTBOUND_TIMEOUT_MS = 8_000;
export const OVERDUE_SWEEP_LIMIT = 500;
/** An open, published shift starting within this many hours is reported as uncovered. */
export const UNCOVERED_WITHIN_HOURS = 48;
/** Checklist runs are made this many hours ahead of their due time (the job runs every 15 minutes). */
export const CHECKLIST_HORIZON_HOURS = 24;
/** A confirmed booking starting within this many hours is checked for a coverage gap (the job runs every 15 minutes). */
export const COVERAGE_WITHIN_HOURS = 48;
/** Plans opened per run of the preventive sweep (the database allows 1 to 5000; the job runs hourly). */
export const PREVENTIVE_SWEEP_LIMIT = 500;
/**
 * Work orders opened per run for flagged failed checklist items that an hourly cap held back (the
 * database allows 1 to 5000; the job runs hourly and looks back 48 hours).
 */
export const MISSED_CHECKLIST_LIMIT = 200;
/**
 * Rows the time clock sweep handles per run, for each of no-shows and missed clock-outs (the
 * database allows 1 to 5000; the job runs every 15 minutes).
 */
export const TIME_CLOCK_SWEEP_LIMIT = 500;
/**
 * Schedule imports synced per run of the hourly job (the database allows 1 to 100). Each sync can
 * take up to a minute (a 10-second fetch, then one database transaction), so the job also stops
 * starting sources at the soft budget; whatever is left stays due for the next hour.
 */
export const IMPORT_SYNC_LIMIT = 20;
