// Services of outside schedule imports. Reads go through the caller's session client, so RLS
// decides what is visible (sources, rules and runs: facility_schedule admins only). Every change
// is a database RPC; no table write exists for tenants. A feed link, a key and a secret are
// credentials: they go to `set_import_source_secret` and are never read back (the tables hold
// only `secret_masked`), never logged and never returned from here. The sync itself is
// `sync-admin.ts` (a person) and `sync.ts` (the cron).
import { createClient } from '@/lib/supabase/server';
import type { Tables } from '@/lib/supabase/database.types';
import { fail, failure, ok, type DbErrorLike, type Result } from '@/lib/db-errors';
import { fetchAllRows } from '@/lib/paging';

import { scrubSecrets } from './logic';
import {
  confirmRemovalSchema,
  daysmartSecretSchema,
  feedSecretSchema,
  fileFormatOf,
  kindRuleSaveSchema,
  placeRuleSaveSchema,
  ruleDeleteSchema,
  sourceSaveSchema,
  sourceStatusSchema,
  syncNowSchema,
  testFeedSchema,
  uploadFileSchema,
  MAX_UPLOAD_BYTES,
} from './schemas';
import { fetchFeedText } from './sync';
import { syncAsPerson } from './sync-admin';
import { previewFeed, type PreviewResult, type SyncOutcome } from './sync-core';
import { BOOKING_KINDS, type KindRule, type PlaceRule } from './types';

export type SourceRow = Pick<
  Tables<'schedule_import_sources'>,
  | 'id'
  | 'location_id'
  | 'name'
  | 'provider'
  | 'status'
  | 'default_space_id'
  | 'default_kind'
  | 'window_past_days'
  | 'window_future_days'
  | 'daysmart_company'
  | 'secret_masked'
  | 'secret_updated_at'
  | 'last_attempt_at'
  | 'last_synced_at'
  | 'last_status'
  | 'last_error'
  | 'consecutive_failures'
>;
export type PlaceRuleRow = Pick<
  Tables<'schedule_import_place_rules'>,
  'id' | 'source_id' | 'match_type' | 'pattern' | 'space_id' | 'priority'
>;
export type KindRuleRow = Pick<
  Tables<'schedule_import_kind_rules'>,
  'id' | 'source_id' | 'match_type' | 'pattern' | 'kind' | 'priority'
>;
export type RunRow = Pick<
  Tables<'schedule_import_runs'>,
  | 'id'
  | 'source_id'
  | 'trigger'
  | 'status'
  | 'started_at'
  | 'finished_at'
  | 'events_seen'
  | 'inserted'
  | 'updated'
  | 'removed'
  | 'skipped'
  | 'clashes'
  | 'refused_removals'
  | 'unmatched_places'
  | 'warnings'
  | 'error'
>;
export type ImportStatusRow = {
  source_id: string;
  name: string;
  provider: string;
  status: string;
  last_synced_at: string | null;
  last_status: string | null;
  stale: boolean;
};

// Never the lock or the waiver columns; the secret is not in public at all.
const SOURCE_COLUMNS =
  'id, location_id, name, provider, status, default_space_id, default_kind, window_past_days, window_future_days, daysmart_company, secret_masked, secret_updated_at, last_attempt_at, last_synced_at, last_status, last_error, consecutive_failures';
const PLACE_RULE_COLUMNS = 'id, source_id, match_type, pattern, space_id, priority';
const KIND_RULE_COLUMNS = 'id, source_id, match_type, pattern, kind, priority';
const RUN_COLUMNS =
  'id, source_id, trigger, status, started_at, finished_at, events_seen, inserted, updated, removed, skipped, clashes, refused_removals, unmatched_places, warnings, error';

/** The last runs shown per source. */
export const RUNS_SHOWN = 10;

function done<T>(error: DbErrorLike | null, data: T): Result<T> {
  return error ? failure(error) : ok(data);
}

const FIRST_PROBLEM = (e: { issues: { message: string }[] }) =>
  e.issues[0]?.message ?? 'Check the values and try again.';

// ---- reads (RLS: facility_schedule admins) ----

/** The non-archived sources of a location (archived ones only when asked), by name. */
export async function listSources(
  orgId: string,
  locationId: string,
  includeArchived = false,
): Promise<Result<SourceRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<SourceRow>((from, to) => {
    let q = supabase
      .from('schedule_import_sources')
      .select(SOURCE_COLUMNS)
      .eq('organization_id', orgId)
      .eq('location_id', locationId);
    if (!includeArchived) q = q.neq('status', 'archived');
    return q.order('name').order('id').range(from, to);
  });
}

export async function getSource(orgId: string, id: string): Promise<Result<SourceRow | null>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('schedule_import_sources')
    .select(SOURCE_COLUMNS)
    .eq('organization_id', orgId)
    .eq('id', id)
    .maybeSingle();
  return done(error, (data as SourceRow | null) ?? null);
}

export async function listPlaceRules(
  orgId: string,
  sourceId: string,
): Promise<Result<PlaceRuleRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<PlaceRuleRow>((from, to) =>
    supabase
      .from('schedule_import_place_rules')
      .select(PLACE_RULE_COLUMNS)
      .eq('organization_id', orgId)
      .eq('source_id', sourceId)
      .order('priority', { ascending: false })
      .order('pattern')
      .order('id')
      .range(from, to),
  );
}

export async function listKindRules(
  orgId: string,
  sourceId: string,
): Promise<Result<KindRuleRow[]>> {
  const supabase = await createClient();
  return fetchAllRows<KindRuleRow>((from, to) =>
    supabase
      .from('schedule_import_kind_rules')
      .select(KIND_RULE_COLUMNS)
      .eq('organization_id', orgId)
      .eq('source_id', sourceId)
      .order('priority', { ascending: false })
      .order('pattern')
      .order('id')
      .range(from, to),
  );
}

/** The latest runs of a source, newest first (at most `limit`, default 10). */
export async function listRuns(
  orgId: string,
  sourceId: string,
  limit = RUNS_SHOWN,
): Promise<Result<RunRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('schedule_import_runs')
    .select(RUN_COLUMNS)
    .eq('organization_id', orgId)
    .eq('source_id', sourceId)
    .order('started_at', { ascending: false })
    .order('id')
    .limit(Math.max(1, Math.min(limit, 50)));
  return done(error, (data ?? []) as RunRow[]);
}

/** `import_schedule_status`: for facility_schedule viewers, the banner's data. */
export async function importScheduleStatus(locationId: string): Promise<Result<ImportStatusRow[]>> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('import_schedule_status', {
    p_location_id: locationId,
  });
  return done(error, (data ?? []) as ImportStatusRow[]);
}

/** The place names the last runs could not match, newest run first, each name once (suggestions). */
export function placeSuggestions(runs: readonly RunRow[]): { name: string; count: number }[] {
  const seen = new Map<string, number>();
  for (const run of runs) {
    const list = Array.isArray(run.unmatched_places) ? run.unmatched_places : [];
    for (const item of list) {
      if (typeof item !== 'object' || item === null || Array.isArray(item)) continue;
      const name = (item as Record<string, unknown>).name;
      const count = (item as Record<string, unknown>).count;
      if (typeof name !== 'string' || name.trim() === '' || seen.has(name)) continue;
      seen.set(name, typeof count === 'number' ? count : 0);
    }
  }
  return [...seen].map(([name, count]) => ({ name, count })).slice(0, 50);
}

// ---- sources ----

/** save_import_source. Without a source id: adds one. */
export async function saveSource(input: unknown): Promise<Result<string>> {
  const parsed = sourceSaveSchema.safeParse(input);
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const v = parsed.data;
  const company = (v.daysmart_company ?? '').trim();
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_import_source', {
    p_source_id: v.source_id ?? null,
    p_location_id: v.location_id,
    p_name: v.name.trim(),
    p_provider: v.provider,
    p_default_space_id: v.default_space_id ?? null,
    p_default_kind: v.default_kind,
    p_window_past_days: v.window_past_days,
    p_window_future_days: v.window_future_days,
    p_daysmart_company: company === '' ? null : company,
  });
  return done(error, data as string);
}

/** set_import_source_secret for a feed: the link (webcal:// is turned into https:// first). */
export async function setFeedLink(input: unknown): Promise<Result<null>> {
  const parsed = feedSecretSchema.safeParse(input);
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_import_source_secret', {
    p_source_id: parsed.data.source_id,
    p_feed_url: parsed.data.feed_url,
  });
  return done(error, null);
}

/** set_import_source_secret for DaySmart: the key and the secret. */
export async function setDaysmartKeys(input: unknown): Promise<Result<null>> {
  const parsed = daysmartSecretSchema.safeParse(input);
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_import_source_secret', {
    p_source_id: parsed.data.source_id,
    p_api_key: parsed.data.api_key,
    p_api_secret: parsed.data.api_secret,
  });
  return done(error, null);
}

/** set_import_source_status: pause, resume or archive (archiving removes the future imported bookings). */
export async function setSourceStatus(input: unknown): Promise<Result<null>> {
  const parsed = sourceStatusSchema.safeParse(input);
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const supabase = await createClient();
  const { error } = await supabase.rpc('set_import_source_status', {
    p_source_id: parsed.data.source_id,
    p_status: parsed.data.status,
  });
  return done(error, null);
}

/** confirm_import_removal: a one-time waiver (15 minutes) for the count the admin saw. */
export async function confirmRemoval(input: unknown): Promise<Result<null>> {
  const parsed = confirmRemovalSchema.safeParse(input);
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const supabase = await createClient();
  const { error } = await supabase.rpc('confirm_import_removal', {
    p_source_id: parsed.data.source_id,
    p_max_removals: parsed.data.max_removals,
  });
  return done(error, null);
}

// ---- rules ----

export async function savePlaceRule(input: unknown): Promise<Result<string>> {
  const parsed = placeRuleSaveSchema.safeParse(input);
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const v = parsed.data;
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_import_place_rule', {
    p_rule_id: v.rule_id ?? null,
    p_source_id: v.source_id,
    p_match_type: v.match_type,
    p_pattern: v.pattern.trim(),
    p_space_id: v.space_id,
    p_priority: v.priority,
  });
  return done(error, data as string);
}

export async function deletePlaceRule(input: unknown): Promise<Result<null>> {
  const parsed = ruleDeleteSchema.safeParse(input);
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const supabase = await createClient();
  const { error } = await supabase.rpc('delete_import_place_rule', {
    p_rule_id: parsed.data.rule_id,
  });
  return done(error, null);
}

export async function saveKindRule(input: unknown): Promise<Result<string>> {
  const parsed = kindRuleSaveSchema.safeParse(input);
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const v = parsed.data;
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_import_kind_rule', {
    p_rule_id: v.rule_id ?? null,
    p_source_id: v.source_id,
    p_match_type: v.match_type,
    p_pattern: v.pattern.trim(),
    p_kind: v.kind,
    p_priority: v.priority,
  });
  return done(error, data as string);
}

export async function deleteKindRule(input: unknown): Promise<Result<null>> {
  const parsed = ruleDeleteSchema.safeParse(input);
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const supabase = await createClient();
  const { error } = await supabase.rpc('delete_import_kind_rule', {
    p_rule_id: parsed.data.rule_id,
  });
  return done(error, null);
}

// ---- sync, test and upload ----

/** What an admin sees after a sync: the plain message, and the refusal to confirm if there was one. */
export type SyncSummary = {
  kind: 'ok' | 'refused' | 'error' | 'not_started';
  message: string;
  /** For a mass-removal or empty-feed refusal: how many bookings it would have removed. */
  wouldRemove?: number;
};

function summarize(o: SyncOutcome): SyncSummary {
  switch (o.status) {
    case 'ok':
      return {
        kind: 'ok',
        message: o.warnings.length > 0 ? `${o.message} See the warnings below.` : o.message,
      };
    case 'refused':
      return {
        kind: 'refused',
        message: o.message,
        ...(o.wouldRemove !== undefined ? { wouldRemove: o.wouldRemove } : {}),
      };
    case 'error':
      return { kind: 'error', message: o.message };
    default:
      return { kind: 'not_started', message: o.message };
  }
}

/**
 * "Sync now" for a feed or DaySmart source. The person's own session starts the run (it checks
 * facility_schedule admin and the 2-minute limit as them); the service role finishes it.
 */
export async function syncNow(input: unknown): Promise<Result<SyncSummary>> {
  const parsed = syncNowSchema.safeParse(input);
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const res = await syncAsPerson(parsed.data.source_id, 'manual');
  return res.ok ? ok(summarize(res.data)) : res;
}

export type UploadInput = { source_id: string; name: string; size: number; text: string };

/** Upload an .ics or .csv for a `file` source: read, mapped and applied like any sync. */
export async function uploadFile(input: UploadInput): Promise<Result<SyncSummary>> {
  const parsed = uploadFileSchema.safeParse({
    source_id: input.source_id,
    name: input.name,
    size: input.size,
  });
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const format = fileFormatOf(parsed.data.name);
  if (!format) return fail('Choose a .ics or .csv file.');
  // The size the browser sent is only a hint; the text actually read is what counts.
  const bytes = new TextEncoder().encode(input.text).length;
  if (bytes === 0) return fail('That file is empty.');
  if (bytes > MAX_UPLOAD_BYTES) return fail('That file is larger than 5 MB.');
  const res = await syncAsPerson(parsed.data.source_id, 'file', {
    file: { format, text: input.text },
  });
  return res.ok ? ok(summarize(res.data)) : res;
}

/** The location facts "Test connection" needs, from the caller (the page already loaded them). */
export type TestLocation = { id: string; timezone: string };

/**
 * "Test connection" for a typed link: reads it through the guarded fetch and shows the first
 * events and the place names found. Saves nothing and starts no run. The admin check comes first,
 * through the person's own session, so a non-admin cannot use the server to fetch a link.
 */
export async function testFeed(
  orgId: string,
  location: TestLocation,
  input: unknown,
): Promise<Result<PreviewResult>> {
  const parsed = testFeedSchema.safeParse(input);
  if (!parsed.success) return fail(FIRST_PROBLEM(parsed.error));
  const v = parsed.data;
  if (v.location_id !== location.id) return fail('That location could not be found.');
  const supabase = await createClient();
  const { data: allowed, error } = await supabase.rpc('has_permission', {
    p_organization_id: orgId,
    p_location_id: location.id,
    p_module_key: 'facility_schedule',
    p_min_level: 'admin',
  });
  if (error) return failure(error);
  if (allowed !== true) return fail('You are not allowed to do that.');

  let placeRules: PlaceRule[] = [];
  let kindRules: KindRule[] = [];
  let defaultSpaceId = v.default_space_id ?? null;
  let defaultKind: (typeof BOOKING_KINDS)[number] = v.default_kind ?? 'other';
  let past = v.window_past_days ?? 7;
  let future = v.window_future_days ?? 180;
  if (v.source_id) {
    const source = await getSource(orgId, v.source_id);
    if (!source.ok) return source;
    if (!source.data || source.data.location_id !== location.id) {
      return fail('That source could not be found.');
    }
    const [place, kind] = await Promise.all([
      listPlaceRules(orgId, v.source_id),
      listKindRules(orgId, v.source_id),
    ]);
    if (!place.ok) return place;
    if (!kind.ok) return kind;
    placeRules = place.data.map((r) => ({
      id: r.id,
      matchType: r.match_type as PlaceRule['matchType'],
      pattern: r.pattern,
      spaceId: r.space_id,
      priority: r.priority,
    }));
    kindRules = kind.data.map((r) => ({
      id: r.id,
      matchType: r.match_type as KindRule['matchType'],
      pattern: r.pattern,
      kind: r.kind as KindRule['kind'],
      priority: r.priority,
    }));
    defaultSpaceId = source.data.default_space_id;
    defaultKind = source.data.default_kind as typeof defaultKind;
    past = source.data.window_past_days;
    future = source.data.window_future_days;
  }

  const preview = await previewFeed(
    v.feed_url,
    {
      timeZone: location.timezone,
      windowPastDays: past,
      windowFutureDays: future,
      defaultSpaceId,
      defaultKind,
      placeRules,
      kindRules,
    },
    {
      fetchFeed: fetchFeedText,
      now: () => new Date(),
      logError: (e) =>
        console.error(
          'schedule import test failed',
          e instanceof Error ? e.name : 'Error',
          scrubSecrets(e instanceof Error ? e.message : '', [v.feed_url]).slice(0, 200),
        ),
    },
  );
  return ok(preview);
}
