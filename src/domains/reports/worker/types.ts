// Ports of the report email worker (slice 7e). Production: ./supabase-ports.ts. Tests use fakes.
import type { Period, PeriodSummary } from '../schemas';

/** worker_period_report_for_event: the run, its place and its dates. Nothing else. */
export interface PeriodReportRun {
  runId: string;
  locationId: string;
  locationName: string;
  timezone: string;
  period: Period;
  startDate: string;
  endDate: string;
  sentAt: string | null;
}

export interface PeriodReportRecipient {
  personId: string;
  /** The report keys this person may see at the location (source-module view). */
  modules: string[];
}

export interface PeriodReportPort {
  /** emit_period_report_events: one period_report.due per location, period and start. Returns how many. */
  emitDue(limit?: number): Promise<number>;
  run(eventId: string): Promise<PeriodReportRun | null>;
  /** The run's recipients as they are now. */
  recipients(eventId: string): Promise<PeriodReportRecipient[]>;
  /** Totals per report whose module is on at the location (no names). */
  summary(eventId: string): Promise<PeriodSummary>;
  /** worker_send_period_report: one notification per person (idempotent). Returns how many have it. */
  send(input: {
    eventId: string;
    personIds: string[];
    title: string;
    body: string;
    linkPath: string;
  }): Promise<number>;
}
