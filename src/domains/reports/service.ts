// Reports services (slices 7d, 7e). Every read is a SECURITY DEFINER RPC through the caller's
// session client: the report RPCs check reports view and view on the source module and answer one
// jsonb value of counts and dates (so PostgREST's 1,000-row cap never cuts them); report_export
// checks the export level, spends one report_export write and writes an audit 'view' row. The
// answers are parsed with zod before anything uses them. Nothing here is logged.
import { createClient } from '@/lib/supabase/server';
import type { Database } from '@/lib/supabase/database.types';
import { GENERIC_ERROR, fail, failure, ok, type Result } from '@/lib/db-errors';
import {
  REPORT_SCHEMAS,
  exportResultSchema,
  type ExportQuery,
  type ExportResult,
  type RecipientSetting,
  type ReportData,
  type ReportKey,
} from './schemas';

type Fns = Database['public']['Functions'];
export type PeriodReportPerson = Fns['period_report_people']['Returns'][number];

const RPC = {
  checklists: 'report_checklists',
  incidents: 'report_incidents',
  accidents: 'report_accidents',
  daily_log: 'report_daily_log',
  headcounts: 'report_headcounts',
  tasks: 'report_tasks',
  bookings: 'report_bookings',
  work_orders: 'report_work_orders',
  time_clock: 'report_time_clock',
} as const satisfies Record<ReportKey, keyof Fns>;

/** One report of one location for a date range (the caller checked the input with reportQuerySchema). */
export async function getReport<K extends ReportKey>(
  report: K,
  locationId: string,
  from: string,
  to: string,
): Promise<Result<ReportData[K]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc(RPC[report], {
    p_location_id: locationId,
    p_from: from,
    p_to: to,
  });
  if (error) return failure(error);
  const parsed = REPORT_SCHEMAS[report].safeParse(data);
  return parsed.success ? ok(parsed.data as ReportData[K]) : fail(GENERIC_ERROR);
}

/** The rows of an export file (at most 2,000, newest first). Spends one report_export write. */
export async function exportReport(input: ExportQuery): Promise<Result<ExportResult>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('report_export', {
    p_location_id: input.location_id,
    p_report: input.report,
    p_from: input.from,
    p_to: input.to,
    p_format: input.format,
  });
  if (error) return failure(error);
  const parsed = exportResultSchema.safeParse(data);
  return parsed.success ? ok(parsed.data) : fail(GENERIC_ERROR);
}

/** The people who can see reports at a location and which report emails each gets (reports admin). */
export async function listPeriodReportPeople(
  locationId: string,
): Promise<Result<PeriodReportPerson[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('period_report_people', { p_location_id: locationId });
  return error ? failure(error) : ok(data ?? []);
}

/** Turn one period's email on or off for one person (reports admin). */
export async function setPeriodReportRecipient(input: RecipientSetting): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_period_report_recipient', {
    p_location_id: input.location_id,
    p_person_id: input.person_id,
    p_period: input.period,
    p_enabled: input.enabled,
  });
  return error ? failure(error) : ok(null);
}
