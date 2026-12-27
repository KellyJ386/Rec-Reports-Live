// Reminder services (admins of communications). Reads go through the caller's session client under
// RLS; every change is a database RPC. Sending is the worker's job (./worker).
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows } from '@/lib/paging';
import type { ReminderSave } from './schemas';

export type ReminderRow = Pick<
  Tables<'reminders'>,
  | 'id'
  | 'title'
  | 'body'
  | 'audience'
  | 'job_title_id'
  | 'repeats'
  | 'days_of_week'
  | 'day_of_month'
  | 'at_time'
  | 'screen'
  | 'status'
> & {
  /** The last time it went out (only the newest run is read). */
  reminder_runs: { due_at: string }[];
};

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

export async function listReminders(
  orgId: string,
  locationId: string,
): Promise<Result<ReminderRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<ReminderRow>((from, to) =>
    supabase
      .from('reminders')
      .select(
        'id, title, body, audience, job_title_id, repeats, days_of_week, day_of_month, at_time, screen, status, reminder_runs(due_at)',
      )
      .eq('organization_id', orgId)
      .eq('location_id', locationId)
      .is('archived_at', null)
      .order('at_time')
      .order('id')
      .order('due_at', { referencedTable: 'reminder_runs', ascending: false })
      .limit(1, { referencedTable: 'reminder_runs' })
      .range(from, to),
  );
}

export async function saveReminder(input: ReminderSave): Promise<Result<string>> {
  const supabase = await createClient();
  const weekly = input.repeats === 'weekly';
  const { data, error } = await supabase.rpc('save_reminder', {
    p_location_id: input.location_id,
    p_title: input.title,
    p_audience: input.audience,
    p_repeats: input.repeats,
    p_at_time: input.at_time,
    p_days_of_week: weekly ? input.days_of_week : null,
    p_day_of_month: weekly ? null : input.day_of_month,
    p_body: input.body === '' ? null : input.body,
    p_job_title_id: input.audience === 'job_title' ? input.job_title_id : null,
    p_screen: input.screen,
    p_reminder_id: input.reminder_id,
  });
  return done(error, data as string);
}

export async function setReminderStatus(id: string, status: string): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_reminder_status', {
    p_reminder_id: id,
    p_status: status,
  });
  return done(error, null);
}
