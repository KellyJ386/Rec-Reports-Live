// Readings services: reading types, readings, and the admin day views. Reads of the tables go
// through the caller's session client, so RLS decides what is visible (staff see the types in use
// at their locations; the admins also see drafts). Every change is a database RPC. "What was done"
// is free text and is never logged; who was on duty comes only from missed_logs_day (admins).
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows, fetchClampedPage, type Paged } from '@/lib/paging';
import {
  normalizeTime,
  type ReadingRecord,
  type ReadingTypeSave,
  type StarterKey,
} from './schemas';

export type ReadingTypeRow = Pick<
  Tables<'reading_types'>,
  | 'id'
  | 'location_id'
  | 'space_id'
  | 'name'
  | 'unit'
  | 'min_value'
  | 'max_value'
  | 'decimals'
  | 'schedule_kind'
  | 'times'
  | 'every_minutes'
  | 'window_start'
  | 'window_end'
  | 'days_of_week'
  | 'grace_minutes'
  | 'status'
  | 'starter_key'
  | 'archived_at'
>;

/** A reading as the staff screen shows it: no note, no person. */
export type ReadingRow = Pick<
  Tables<'readings'>,
  | 'id'
  | 'reading_type_id'
  | 'value'
  | 'unit'
  | 'min_value'
  | 'max_value'
  | 'out_of_range'
  | 'taken_at'
  | 'corrects_reading_id'
>;

export type DayReading = {
  reading_id: string;
  reading_type_id: string;
  reading_type_name: string;
  value: number;
  unit: string | null;
  min_value: number | null;
  max_value: number | null;
  out_of_range: boolean;
  action_note: string | null;
  taken_at: string;
  taken_by_name: string | null;
  corrects_reading_id: string | null;
  corrected: boolean;
  events_capped: boolean;
};

export type MissedLog = {
  kind: 'reading' | 'checklist';
  item_id: string;
  subject_id: string;
  subject_name: string;
  due_at: string;
  /** A reading of the type taken late now falls in the slot's grace window. */
  covered: boolean;
  /** The watch flagged it (and told the admins); a checklist run before the watch started is not. */
  flagged: boolean;
  /**
   * Who was on duty (published shifts covering the time), by name. Admin screen only. Null when
   * the caller cannot see the staff schedule at the location (the row itself still shows).
   */
  on_duty_names: string[] | null;
};

const TYPE_COLUMNS =
  'id, location_id, space_id, name, unit, min_value, max_value, decimals, schedule_kind, times, every_minutes, window_start, window_end, days_of_week, grace_minutes, status, starter_key, archived_at';
const READING_COLUMNS =
  'id, reading_type_id, value, unit, min_value, max_value, out_of_range, taken_at, corrects_reading_id';

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

/** The reading types of a location, by name. Staff get the types in use only (RLS). */
export async function listReadingTypes(
  orgId: string,
  locationId: string,
  opts: { includeArchived?: boolean; activeOnly?: boolean } = {},
): Promise<Result<ReadingTypeRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<ReadingTypeRow>((from, to) => {
    let q = supabase
      .from('reading_types')
      .select(TYPE_COLUMNS)
      .eq('organization_id', orgId)
      .eq('location_id', locationId);
    if (!opts.includeArchived) q = q.is('archived_at', null);
    if (opts.activeOnly) q = q.eq('status', 'active');
    return q.order('name').order('id').range(from, to);
  });
}

/** Readings of one location taken between two instants (end exclusive), newest first. */
export async function listReadings(
  orgId: string,
  locationId: string,
  range: { start: string; end: string },
  page: number,
): Promise<Result<Paged<ReadingRow>>> {
  const supabase = await createClient();
  return fetchClampedPage(page, (from, to) =>
    supabase
      .from('readings')
      .select(READING_COLUMNS, { count: 'exact' })
      .eq('organization_id', orgId)
      .eq('location_id', locationId)
      .gte('taken_at', range.start)
      .lt('taken_at', range.end)
      .order('taken_at', { ascending: false })
      .order('id')
      .range(from, to),
  );
}

/** Record a reading. A repeat with the same submission id returns the first reading's id. */
/** This person's reading with this submission id, if it already arrived (offline replays). */
export async function findReadingBySubmission(
  orgId: string,
  personId: string,
  clientSubmissionId: string,
): Promise<Result<string | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('readings')
    .select('id')
    .eq('organization_id', orgId)
    .eq('taken_by_person_id', personId)
    .eq('client_submission_id', clientSubmissionId)
    .maybeSingle();
  return done(error, data ? data.id : null);
}

export async function recordReading(input: ReadingRecord): Promise<Result<string>> {
  const supabase = await createClient();
  const note =
    input.action_note && input.action_note.trim() !== '' ? input.action_note.trim() : null;
  const { data, error } = await supabase.rpc('record_reading', {
    p_reading_type_id: input.reading_type_id,
    p_value: input.value,
    p_client_submission_id: input.client_submission_id,
    p_taken_at: input.taken_at ?? null,
    p_action_note: note,
    p_corrects_reading_id: input.corrects_reading_id ?? null,
  });
  return done(error, data as string);
}

export async function saveReadingType(input: ReadingTypeSave): Promise<Result<string>> {
  const supabase = await createClient();
  const unit = input.unit && input.unit.trim() !== '' ? input.unit.trim() : null;
  const { data, error } = await supabase.rpc('save_reading_type', {
    p_location_id: input.location_id,
    p_name: input.name.trim(),
    p_unit: unit,
    p_min_value: input.min_value,
    p_max_value: input.max_value,
    p_decimals: input.decimals,
    p_schedule_kind: input.schedule_kind,
    p_times: input.times ? input.times.map(normalizeTime) : null,
    p_every_minutes: input.every_minutes,
    p_window_start: input.window_start ? normalizeTime(input.window_start) : null,
    p_window_end: input.window_end ? normalizeTime(input.window_end) : null,
    p_days: input.days,
    p_grace_minutes: input.grace_minutes,
    p_space_id: input.space_id ?? null,
    p_reading_type_id: input.reading_type_id ?? null,
  });
  return done(error, data as string);
}

export async function setReadingTypeStatus(
  id: string,
  status: 'draft' | 'active',
): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_reading_type_status', {
    p_reading_type_id: id,
    p_status: status,
  });
  return done(error, null);
}

export async function archiveReadingType(id: string, archived: boolean): Promise<Result<null>> {
  const supabase = await createClient();
  const { error } = await supabase.rpc('archive_reading_type', {
    p_reading_type_id: id,
    p_archived: archived,
  });
  return done(error, null);
}

/** Adds the chosen starters as drafts; returns the ids made (keys already added are skipped). */
export async function applyStarterReadingTypes(
  locationId: string,
  keys: readonly StarterKey[],
): Promise<Result<string[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('apply_starter_reading_types', {
    p_location_id: locationId,
    p_keys: [...keys],
  });
  return done(error, (data as string[] | null) ?? []);
}

/** One location's local day of readings with who took them and the notes (readings admin). */
export async function readingsDay(locationId: string, date: string): Promise<Result<DayReading[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('readings_day', {
    p_location_id: locationId,
    p_date: date,
  });
  if (error) return failure(error);
  return ok(
    (data ?? []).map((r) => ({
      reading_id: r.reading_id,
      reading_type_id: r.reading_type_id,
      reading_type_name: r.reading_type_name,
      value: Number(r.value),
      unit: r.unit,
      min_value: r.min_value === null ? null : Number(r.min_value),
      max_value: r.max_value === null ? null : Number(r.max_value),
      out_of_range: r.out_of_range,
      action_note: r.action_note,
      taken_at: r.taken_at,
      taken_by_name: r.taken_by_name,
      corrects_reading_id: r.corrects_reading_id,
      corrected: r.corrected,
      events_capped: r.events_capped,
    })),
  );
}

/**
 * The missed readings and missed checklists of one location's local day, with who was on duty
 * (readings admin for readings, checklists admin for checklists). Admin screen only.
 */
export async function missedLogsDay(
  locationId: string,
  date: string,
): Promise<Result<MissedLog[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('missed_logs_day', {
    p_location_id: locationId,
    p_date: date,
  });
  if (error) return failure(error);
  return ok(
    (data ?? [])
      .filter((r) => r.kind === 'reading' || r.kind === 'checklist')
      .map((r) => ({
        kind: r.kind as 'reading' | 'checklist',
        item_id: r.item_id,
        subject_id: r.subject_id,
        subject_name: r.subject_name,
        due_at: r.due_at,
        covered: r.covered,
        flagged: r.flagged,
        on_duty_names: r.on_duty_names ?? null,
      })),
  );
}
