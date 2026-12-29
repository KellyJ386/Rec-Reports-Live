import 'server-only';
// The composition root of the background worker, and the ONLY place the service-role client is
// created for it (src/lib/admin-client-usage.test.ts allowlists this file). It hands the client
// to the domains' port factories, which call nothing but the service_role worker functions.
// Only src/app/api/cron/** routes may import this file.
import { randomUUID } from 'node:crypto';
import { createAdminClient } from '@/lib/supabase/admin';
import { getDeliveryEnv, getRinkReportsUrl, getSiteUrl } from '@/lib/env';
import {
  buildHandlerRegistry,
  createOutboxPort,
  createTaskReader,
  createWorkflowPort,
  drainOutbox,
} from '@/domains/workflows';
import {
  createChannels,
  createDeliveryPort,
  createMessageNotifyHandler,
  createNoticeNotifyHandler,
  createNoticeReader,
  createNotificationPort,
  createWebPushSender,
  deliverNotifications,
} from '@/domains/communications';
import {
  createQualificationExpiryHandlers,
  createQualificationExpiryPort,
  createStaffingHandlers,
  createStaffingPort,
} from '@/domains/staffing';
import { createIncidentHandlers, createIncidentPort } from '@/domains/incidents';
import { createHandoffHandlers, createHandoffPort } from '@/domains/daily-log';
import { createOverCapacityHandlers, createOverCapacityPort } from '@/domains/headcounts';
import { createChecklistPort, runChecklistSweep } from '@/domains/checklists';
import {
  createBookingHandlers,
  createBookingPort,
  createBookingRequestHandlers,
  createBookingRequestPort,
} from '@/domains/scheduling';
import { createMaintenanceHandlers, createMaintenancePort } from '@/domains/maintenance';
import { runContractInvoices } from '@/domains/billing';
import { createTimeClockHandlers, createTimeClockPort } from '@/domains/time-clock';
import { createReminderHandlers, createRemindersPort } from '@/domains/reminders';
import { createReadingsHandlers, createReadingsPort } from '@/domains/readings';
import {
  createRinkAlertHandlers,
  createRinkLinkPort,
  pollRinkLinks,
  rinkClient,
} from '@/domains/rink-link';
import {
  createAuditDestructionHandlers,
  createAuditDestructionPort,
  createRetentionPort,
} from '@/domains/retention';
import { createDocumentExpiryHandlers, createDocumentExpiryPort } from '@/domains/documents';
import { createPeriodReportHandlers, createPeriodReportPort } from '@/domains/reports';
import {
  createImportAlertPort,
  createImportHandlers,
  runDueImports,
} from '@/domains/schedule-imports';
import {
  CHECKLIST_HORIZON_HOURS,
  COVERAGE_WITHIN_HOURS,
  DELIVERY_BATCH_SIZE,
  HARD_BUDGET_MS,
  IMPORT_SYNC_LIMIT,
  LOCK_SECONDS,
  OUTBOX_BATCH_SIZE,
  ON_SHIFT_SWEEP_LIMIT,
  OVERDUE_SWEEP_LIMIT,
  MISSED_CHECKLIST_LIMIT,
  PREVENTIVE_SWEEP_LIMIT,
  RETENTION_MAX_ROWS,
  RETENTION_MAX_SECONDS,
  RECORDS_SWEEP_LIMIT,
  REMINDER_SWEEP_LIMIT,
  REPORT_EMAIL_SWEEP_LIMIT,
  READINGS_SWEEP_LIMIT,
  RINK_LINK_POLL_LIMIT,
  SOFT_BUDGET_MS,
  TIME_CLOCK_SWEEP_LIMIT,
  UNCOVERED_WITHIN_HOURS,
} from './budget';
import { resolveDeliveryConfig } from './delivery-config';
import type { CronSummary } from './with-cron-route';

/** A fresh id per run, so every claim can be traced to the run that holds it. */
function workerId(job: string): string {
  return `${job}:${randomUUID()}`;
}

/** Claims outbox events and runs their handlers (rules -> tasks, notifications). */
export async function runDrainOutbox(): Promise<CronSummary> {
  const client = createAdminClient();
  const notifier = createNotificationPort(client);
  const notices = createNoticeReader(client);
  const registry = buildHandlerRegistry({
    workflows: createWorkflowPort(client),
    tasks: createTaskReader(client),
    notifier,
    external: [
      { type: 'notice.published', handler: createNoticeNotifyHandler({ notices, notifier }) },
      { type: 'message.sent', handler: createMessageNotifyHandler({ notifier }) },
      ...createStaffingHandlers({ staffing: createStaffingPort(client), notifier }),
      ...createIncidentHandlers({ incidents: createIncidentPort(client), notifier }),
      ...createHandoffHandlers({ handoffs: createHandoffPort(client), notifier }),
      ...createOverCapacityHandlers({ counts: createOverCapacityPort(client), notifier }),
      ...createBookingHandlers({ bookings: createBookingPort(client), notifier }),
      ...createBookingRequestHandlers({ requests: createBookingRequestPort(client), notifier }),
      ...createMaintenanceHandlers({ maintenance: createMaintenancePort(client), notifier }),
      ...createTimeClockHandlers({ timeClock: createTimeClockPort(client), notifier }),
      ...createQualificationExpiryHandlers({
        expiry: createQualificationExpiryPort(client),
        notifier,
      }),
      ...createDocumentExpiryHandlers({ expiry: createDocumentExpiryPort(client), notifier }),
      ...createPeriodReportHandlers({ reports: createPeriodReportPort(client) }),
      ...createAuditDestructionHandlers({
        destructions: createAuditDestructionPort(client),
        notifier,
      }),
      ...createImportHandlers({ imports: createImportAlertPort(client), notifier }),
      ...createReadingsHandlers({ readings: createReadingsPort(client), notifier }),
      ...createReminderHandlers({ reminders: createRemindersPort(client), notifier }),
      ...createRinkAlertHandlers({ rink: createRinkLinkPort(client), notifier }),
    ],
  });
  const summary = await drainOutbox(createOutboxPort(client), registry, {
    workerId: workerId('drain-outbox'),
    softBudgetMs: SOFT_BUDGET_MS,
    hardBudgetMs: HARD_BUDGET_MS,
    batchSize: OUTBOX_BATCH_SIZE,
    lockSeconds: LOCK_SECONDS,
  });
  return { ...summary };
}

/** Sends pending email and push deliveries. */
export async function runDeliverNotifications(): Promise<CronSummary> {
  const client = createAdminClient();
  const port = createDeliveryPort(client);
  const config = resolveDeliveryConfig(getDeliveryEnv(), getSiteUrl());
  const siteUrl = getSiteUrl();
  const channels = createChannels({
    email: { config: config.email, siteUrl, people: port },
    push: {
      vapid: config.vapid,
      siteUrl,
      devices: port,
      // Only called when VAPID is configured; the channel skips otherwise.
      send: config.vapid
        ? createWebPushSender(config.vapid)
        : async () => {
            throw new Error('push is not configured');
          },
    },
  });
  const summary = await deliverNotifications(port, channels, {
    workerId: workerId('deliver-notifications'),
    softBudgetMs: SOFT_BUDGET_MS,
    hardBudgetMs: HARD_BUDGET_MS,
    batchSize: DELIVERY_BATCH_SIZE,
    lockSeconds: LOCK_SECONDS,
  });
  return { ...summary };
}

/**
 * The three small quarter-hour sweeps: tasks that wait for someone on shift go to whoever is on
 * shift now, then task.overdue once per overdue task, and reminder.due once per recurring reminder
 * and due time (the drain turns those events into notifications). All run even when one fails; the
 * first failure is then thrown. Reminders share this job so that no new
 * one has to be scheduled.
 */
export async function runTaskOverdue(): Promise<CronSummary> {
  const client = createAdminClient();
  const workflows = createWorkflowPort(client);
  // First, so that an overdue task is announced as the person's who has just been given it.
  const [given] = await Promise.allSettled([workflows.giveOnShiftTasks(ON_SHIFT_SWEEP_LIMIT)]);
  const [tasks, reminders] = await Promise.allSettled([
    workflows.emitOverdueEvents(OVERDUE_SWEEP_LIMIT),
    createRemindersPort(client).emitDue(REMINDER_SWEEP_LIMIT),
  ]);
  if (given.status === 'rejected') throw given.reason;
  if (tasks.status === 'rejected') throw tasks.reason;
  if (reminders.status === 'rejected') throw reminders.reason;
  return { emitted: tasks.value, reminders: reminders.value, given: given.value };
}

/** Emits shift.uncovered for open shifts that start within 48 hours (the drain turns those into notifications). */
export async function runUncoveredShifts(): Promise<CronSummary> {
  const emitted =
    await createStaffingPort(createAdminClient()).emitUncovered(UNCOVERED_WITHIN_HOURS);
  return { emitted };
}

/** Makes the checklist runs due in the next day, then marks runs that ran out of time as missed. */
export async function runChecklists(): Promise<CronSummary> {
  const { generated, missed } = await runChecklistSweep(
    createChecklistPort(createAdminClient()),
    CHECKLIST_HORIZON_HOURS,
  );
  return { generated, missed };
}

/** Emits booking.coverage_gap for bookings in the next 48 hours that are short of staff (the drain turns those into notifications). */
export async function runCoverage(): Promise<CronSummary> {
  const emitted =
    await createBookingPort(createAdminClient()).emitCoverageGaps(COVERAGE_WITHIN_HOURS);
  return { emitted };
}

/**
 * Opens one work order per preventive plan and due date (the drain turns the assignments into
 * notifications), then the work orders of flagged failed checklist items that an hourly cap held
 * back (20261212000200).
 */
export async function runMaintenance(): Promise<CronSummary> {
  const port = createMaintenancePort(createAdminClient());
  const opened = await port.openPreventive(PREVENTIVE_SWEEP_LIMIT);
  const recovered = await port.openMissedChecklist(MISSED_CHECKLIST_LIMIT);
  return { opened, recovered };
}

/**
 * Emits shift.no_show for published shifts that started 15 minutes ago with no punch, and
 * time_punch.missed_clock_out for punches open over 16 hours, once each (the drain turns those
 * into notifications).
 */
export async function runTimeClock(): Promise<CronSummary> {
  const emitted =
    await createTimeClockPort(createAdminClient()).flagExceptions(TIME_CLOCK_SWEEP_LIMIT);
  return { emitted };
}

/**
 * Archives and purges what is past its keep period (oldest month first, held records skipped) and
 * proposes audit log deletions for two admins to approve. Bounded per run; counts only in the
 * answer.
 */
export async function runRetention(): Promise<CronSummary> {
  const run = await createRetentionPort(createAdminClient()).run(
    RETENTION_MAX_ROWS,
    RETENTION_MAX_SECONDS,
  );
  return { ...run };
}

/**
 * The daily expiry sweeps of slices 7b and 7c: qualification.expiring and document.expiring at 30,
 * 7 and 1 days and on the day, once per (row, date, step) (the drain turns those into
 * notifications). Both run even when the first fails; the first failure is then thrown.
 */
export async function runRecords(): Promise<CronSummary> {
  const client = createAdminClient();
  const [qualifications, documents] = await Promise.allSettled([
    createQualificationExpiryPort(client).emitReminders(RECORDS_SWEEP_LIMIT),
    createDocumentExpiryPort(client).emitReminders(RECORDS_SWEEP_LIMIT),
  ]);
  if (qualifications.status === 'rejected') throw qualifications.reason;
  if (documents.status === 'rejected') throw documents.reason;
  return { qualifications: qualifications.value, documents: documents.value };
}

/**
 * Emits period_report.due once per location, period and start date when a week, month, quarter or
 * year has ended in the location's time zone (2 days of catch-up); the drain sends the emails.
 */
export async function runReportEmails(): Promise<CronSummary> {
  const emitted =
    await createPeriodReportPort(createAdminClient()).emitDue(REPORT_EMAIL_SWEEP_LIMIT);
  return { emitted };
}

/**
 * Syncs the schedule sources that are due (import_sources_due, at most 20): each in its own try,
 * none started once the soft time budget is spent (they stay due). A source that fails is
 * recorded on the source, and the first failure of an episode tells the facility admins (the
 * drain turns that event into a notification).
 */
export async function runScheduleImports(): Promise<CronSummary> {
  const r = await runDueImports(createAdminClient(), {
    budgetMs: SOFT_BUDGET_MS,
    limit: IMPORT_SYNC_LIMIT,
  });
  return { ...r };
}

/**
 * Drafts the monthly invoices of active season contracts (never issues one; nothing is emailed), one
 * database call per location so each location commits on its own (20261223000100 L5).
 */
export async function runBilling(): Promise<CronSummary> {
  return runContractInvoices(createAdminClient(), SOFT_BUDGET_MS);
}

/**
 * The missed-log watch: emits reading.missed once per expected reading time with no reading in its
 * grace window, and checklist.missed once per missed checklist run (the checklist sweep marks runs
 * missed but tells nobody). The drain turns those into notifications.
 */
export async function runReadings(): Promise<CronSummary> {
  const emitted = await createReadingsPort(createAdminClient()).flagMissed(READINGS_SWEEP_LIMIT);
  return { emitted };
}

/**
 * The RinkReports add-on poll (ADR-0010): every 5 minutes, asks RinkReports about each link that is
 * due, passes on the sessions to end, and records counts and new alerts (the drain turns those into
 * work orders and notifications). Does nothing while RINKREPORTS_URL is not set.
 */
export async function runRinkLink(): Promise<CronSummary> {
  if (!getRinkReportsUrl()) return { skipped: true };
  return pollRinkLinks({
    rink: createRinkLinkPort(createAdminClient()),
    client: rinkClient(),
    limit: RINK_LINK_POLL_LIMIT,
    deadline: Date.now() + SOFT_BUDGET_MS,
  });
}
