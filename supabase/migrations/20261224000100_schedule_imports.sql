-- Lane 10: outside schedule imports (ADR-0008, docs/plans/schedule-imports.md "Design"; module
-- `facility_schedule`, domain `schedule-imports`). Another system's schedule (a calendar feed, an
-- uploaded file, DaySmart) is read by the app and written here as ordinary bookings marked as
-- imported. Built with the Phase 4 and 5 review lessons from the start:
--   * every write is a SECURITY DEFINER RPC (search_path '', in-body checks); tenants get SELECT
--     policies only (facility_schedule admins) and service_role gets nothing on the tables here;
--   * a feed link or an API key is a credential: it lives in private.schedule_import_secrets, which
--     no API role can reach, is read only by import_run_secret (service role, only while that run
--     is running), never audited, never returned to a tenant, never in an event or a log. Tenants
--     see secret_masked only;
--   * imported bookings are bookings (source 'imported'): they take holds (ADR-0006), make booking
--     tasks, follow workflow rules and coverage checks like any booking. A clash is flagged
--     (import_clash, no active holds), never refused;
--   * the write lock (trigger bookings_00_import_lock): an imported row is written only by the apply
--     and archive functions here (transaction-local setting rec.import_apply = 'on'); a native
--     booking cannot be made on, or moved onto, a space a source imports into (the space itself,
--     its parent or one of its children);
--   * the sync never removes bookings on an incomplete read, never removes what it could not read,
--     and refuses an empty read or a mass removal unless an admin confirmed it (a one-time waiver);
--   * a second apply of the same events writes nothing at all;
--   * one sync per source at a time (the source lock, 10 minutes) and one apply per location at a
--     time (an advisory lock);
--   * per-person write limits (PT429); a failure episode alerts once;
--   * events carry ids and times only, never a title, a link, a place name or an error text;
--   * every loop is bounded; every level check goes through has_permission, so a module switched off
--     at a location refuses there.
--
--   schedule_import_sources        per location: where a schedule comes from (ical_feed / file /
--                                  daysmart), its default space and kind, its window, its last result,
--                                  the one-time removal waiver and the sync lock
--   private.schedule_import_secrets the feed link, or the DaySmart key and secret, of a source
--   schedule_import_place_rules    the other system's place name -> a space of the location
--   schedule_import_kind_rules     an event title -> a booking kind
--   schedule_import_runs           one row per sync: trigger, status, counts, unmatched place names,
--                                  warnings, a plain error
--   bookings (changed)             source native / imported, import_source_id, import_uid,
--                                  import_occurrence_start, import_place, import_clash;
--                                  created_by_person_id is null for imported rows
--
-- Levels (no new module key): everything here needs facility_schedule admin at the source's
-- location; imported bookings are read by facility_schedule viewers like any booking, and
-- import_schedule_status (the stale banner) by viewers too.
--
-- Events (schema_version 1):
--   booking.confirmed / booking.rescheduled / booking.cancelled   as for native bookings, with
--                        imported: true, only for bookings that end in the future
--   schedule_import.failed   the first failure (or refusal) of an episode of a source: source_id,
--                        location_id, run_id, status. Not a workflow trigger. Tells the
--                        facility_schedule admins of the location while the source still fails.

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261221000300_timesheets_and_kiosk (the latest version), every earlier row kept, schedule_import_admin added.
create or replace function private.write_limits()
returns table (action text, max_hits integer, window_seconds integer)
language sql
immutable
set search_path = ''
as $$
  values
    ('task_create',     60,   600),   -- create_task: 60 per 10 minutes
    ('task_comment',    60,   600),   -- add_task_comment: 60 per 10 minutes
    ('task_transition', 120,  600),   -- start/complete/reopen/assign/cancel: 120 per 10 minutes
    ('message_send',    30,   600),   -- send_message: 30 per 10 minutes
    ('notice_publish',  20,   3600),  -- publish_notice: 20 per hour
    ('notice_critical', 5,    86400), -- publish_notice of a critical notice: 5 per day (on top of the above)
    ('push_save',       10,   3600),  -- save_push_subscription: 10 per hour
    -- Phase 3 (20261113000100)
    ('staffing_config', 120,  600),   -- positions, qualifications, person qualifications, templates: 120 per 10 minutes
    ('shift_edit',      300,  600),   -- create_schedule/create/update/assign/cancel shift, apply template: 300 per 10 minutes
    ('schedule_publish', 20,  3600),  -- publish_schedule: 20 per hour
    ('shift_exchange',  30,   600),   -- request/respond/cancel swap, drop, claim: 30 per 10 minutes
    ('shift_decide',    120,  600),   -- decide_shift_swap, decide_shift_claim: 120 per 10 minutes
    ('availability_edit', 60, 600),   -- add/remove availability: 60 per 10 minutes
    ('time_off_request', 20,  3600),  -- request_time_off, cancel_time_off: 20 per hour
    ('time_off_decide', 120,  600),   -- decide_time_off: 120 per 10 minutes
    -- Phase 4a (20261208000100)
    ('module_switch',   30,   600),   -- set_location_module: 30 per 10 minutes
    ('form_edit',       120,  600),   -- save_form_template, save_form_draft, archive_form_template: 120 per 10 minutes
    ('form_publish',    30,   3600),  -- publish_form_draft: 30 per hour
    ('checklist_config', 120, 600),   -- save / archive checklist assignments: 120 per 10 minutes
    ('checklist_submit', 120, 600),   -- submit_checklist_run: 120 per 10 minutes
    -- Phase 4a review fixes (20261208000200)
    ('checklist_adhoc', 30,   600),   -- submit_checklist_run on the spot: 30 per 10 minutes (on top of checklist_submit)
    -- Phase 4b (20261209000100)
    ('incident_config', 120,  600),   -- save / reorder / archive incident choices: 120 per 10 minutes
    ('incident_submit', 20,   600),   -- submit_incident, submit_accident: 20 per 10 minutes
    ('accident_submit', 10,   600),   -- submit_accident: 10 per 10 minutes (on top of incident_submit)
    ('incident_review', 120,  600),   -- transition_incident: 120 per 10 minutes
    ('incident_note',   60,   600),   -- add_incident_note: 60 per 10 minutes
    -- Phase 4b review fixes (20261209000200): below the location event caps (M2)
    ('incident_hourly', 6,    3600),  -- submit_incident: 6 per hour (on top of incident_submit)
    ('accident_hourly', 3,    3600),  -- submit_accident: 3 per hour (on top of incident_submit and accident_submit)
    -- Phase 4c (20261210000100)
    ('daily_log_config', 120, 600),   -- save / archive daily log categories: 120 per 10 minutes
    ('daily_log_post',  60,   600),   -- post_daily_log_entry: 60 per 10 minutes
    ('handoff_post',    6,    3600),  -- post_daily_log_entry of a handoff: 6 per hour (below the location cap of 20)
    ('handoff_read',    300,  600),   -- mark_handoff_read (first read only): 300 per 10 minutes
    ('headcount_config', 120, 600),   -- save / archive counting points: 120 per 10 minutes
    ('headcount_record', 60,  600),   -- record_headcount: 60 per 10 minutes
    ('starter_apply',   10,   3600),  -- apply_starter_checklists: 10 per hour
    -- Phase 5a (20261211000100)
    ('booking_edit',    120,  600),   -- create_booking, update_booking, cancel_booking: 120 per 10 minutes
    ('booking_series',  10,   3600),  -- create_booking_series, cancel_booking_series: 10 per hour
    ('facility_config', 120,  600),   -- save / archive booking task templates and coverage rules: 120 per 10 minutes
    -- Phase 5a review fixes (20261211000200, L5): booked occurrences, not calls
    ('booking_volume',  1000, 3600),  -- bookings written by create_booking (1) and create_booking_series (each one): 1,000 per hour
    -- Phase 5b (20261212000100)
    ('equipment_config', 120, 600),   -- asset categories, save_asset, set_asset_status, archive_asset: 120 per 10 minutes
    ('maintenance_report', 10, 3600), -- report_maintenance_problem: 10 per hour (below the location cap of 30)
    ('maintenance_triage', 120, 600), -- decline / accept requests, create / update / cancel work orders: 120 per 10 minutes
    ('work_order_update', 60, 600),   -- add_work_order_update: 60 per 10 minutes
    ('maintenance_config', 120, 600), -- save / archive maintenance plans: 120 per 10 minutes
    -- Phase 5c (20261213000100)
    ('time_clock_punch', 20,  3600),  -- clock_in, clock_out, kiosk_clock_in, kiosk_clock_out (a replay is free): 20 per hour
    ('time_clock_fix',  120,  600),   -- admin_fix_punch, admin_add_punch: 120 per 10 minutes
    -- Slice 4d (20261214000100)
    ('photo_add',       30,   600),   -- begin_incident_photo, begin_work_order_photo (a replay is free): 30 per 10 minutes
    ('photo_remove',    30,   600),   -- remove_incident_photo, remove_work_order_photo: 30 per 10 minutes
    ('report_export',   30,   600),   -- record_incident_export (a PDF): 30 per 10 minutes
    -- Function review fixes (20261221000200)
    ('profile_edit',    30,   600),   -- update_own_profile: 30 per 10 minutes
    ('person_create',   60,   600),   -- create_person_with_assignment: 60 per 10 minutes
    -- Slice 5e (20261221000300)
    ('time_clock_settings', 30, 600), -- set_time_clock_settings, set_time_clock_location_settings: 30 per 10 minutes
    ('timesheet_review', 600, 600),   -- confirm, approve, approve_timesheets (once a call), reopen: 600 per 10 minutes
    ('time_clock_pin',  10,   3600),  -- set_my_time_clock_pin: 10 per hour
    ('time_clock_kiosk_admin', 30, 3600), -- create / revoke / unlock a kiosk, clear_time_clock_pin: 30 per hour
    -- Lane 10 (20261224000100)
    ('schedule_import_admin', 120, 600) -- every schedule import RPC of a person (sources, links, rules, waivers, start_import_run): 120 per 10 minutes
$$;

-- At most this many non-archived sources per location.
create function private.max_import_sources_per_location()
returns integer language sql immutable set search_path = '' as $$ select 10 $$;
-- At most this many place rules, and this many kind rules, per source.
create function private.max_import_rules_per_source()
returns integer language sql immutable set search_path = '' as $$ select 200 $$;
-- At most this many events in one apply (the rest are skipped and the read counts as incomplete).
create function private.max_import_events()
returns integer language sql immutable set search_path = '' as $$ select 5000 $$;
-- A source with no successful sync for this long is stale (feed and DaySmart sources).
create function private.import_stale_after()
returns interval language sql immutable set search_path = '' as $$ select interval '6 hours' $$;
-- The sync lock lasts this long.
create function private.import_lock_minutes()
returns integer language sql immutable set search_path = '' as $$ select 10 $$;

revoke all on function
  private.max_import_sources_per_location(),
  private.max_import_rules_per_source(),
  private.max_import_events(),
  private.import_stale_after(),
  private.import_lock_minutes()
from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- schedule_import_sources --------------------------------------------------------
create table public.schedule_import_sources (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  name text not null check (char_length(name) between 1 and 100 and name = btrim(name)),
  provider text not null check (provider in ('ical_feed', 'file', 'daysmart')),
  status text not null default 'active' check (status in ('active', 'paused', 'archived')),
  archived_at timestamptz,
  default_space_id uuid,
  default_kind text not null default 'other' check (default_kind = any (private.booking_kinds())),
  window_past_days integer not null default 7 check (window_past_days between 0 and 31),
  window_future_days integer not null default 180 check (window_future_days between 1 and 400),
  daysmart_company text check (daysmart_company is null
                               or (char_length(daysmart_company) between 1 and 100 and daysmart_company = btrim(daysmart_company))),
  secret_masked text check (secret_masked is null or char_length(secret_masked) between 1 and 120),
  secret_updated_at timestamptz,
  last_attempt_at timestamptz,
  last_synced_at timestamptz,               -- the last successful sync
  last_status text check (last_status is null or last_status in ('ok', 'failed', 'refused')),
  last_error text check (last_error is null or char_length(last_error) between 1 and 300),
  consecutive_failures integer not null default 0 check (consecutive_failures between 0 and 1000000),
  alerted_at timestamptz,                   -- the start of the failure episode that was announced
  removal_waiver_max integer check (removal_waiver_max is null or removal_waiver_max between 1 and 5000),
  removal_waiver_person_id uuid,
  removal_waiver_expires_at timestamptz,
  lock_run_id uuid,                         -- the run holding the sync lock (not a reference)
  lock_expires_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  constraint schedule_import_sources_archived check ((status = 'archived') = (archived_at is not null)),
  constraint schedule_import_sources_daysmart check (provider = 'daysmart' or daysmart_company is null),
  constraint schedule_import_sources_file_secret check (provider <> 'file' or (secret_masked is null and secret_updated_at is null)),
  constraint schedule_import_sources_waiver check (
    (removal_waiver_max is null) = (removal_waiver_person_id is null)
    and (removal_waiver_max is null) = (removal_waiver_expires_at is null)),
  constraint schedule_import_sources_lock check ((lock_run_id is null) = (lock_expires_at is null)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (default_space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (removal_waiver_person_id, organization_id) references public.people (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create unique index schedule_import_sources_name_key
  on public.schedule_import_sources (location_id, lower(name)) where archived_at is null;
create index schedule_import_sources_location_idx on public.schedule_import_sources (organization_id, location_id);
create index schedule_import_sources_default_space_idx
  on public.schedule_import_sources (default_space_id, organization_id, location_id) where default_space_id is not null;
create index schedule_import_sources_waiver_person_idx
  on public.schedule_import_sources (removal_waiver_person_id, organization_id) where removal_waiver_person_id is not null;
create index schedule_import_sources_created_by_idx
  on public.schedule_import_sources (created_by_person_id, organization_id) where created_by_person_id is not null;

-- private.schedule_import_secrets ---------------------------------------------------
-- No API role reaches this table (not even service_role): only the SECURITY DEFINER functions
-- set_import_source_secret (write) and import_run_secret (read, while a run is running). Never audited.
create table private.schedule_import_secrets (
  source_id uuid primary key,
  organization_id uuid not null,
  provider text not null check (provider in ('ical_feed', 'daysmart')),
  feed_url text check (feed_url is null or char_length(feed_url) between 9 and 2000),
  api_key text check (api_key is null or char_length(api_key) between 1 and 500),
  api_secret text check (api_secret is null or char_length(api_secret) between 1 and 500),
  updated_at timestamptz not null default now(),
  constraint schedule_import_secrets_shape check (
    (provider = 'ical_feed' and feed_url is not null and api_key is null and api_secret is null)
    or (provider = 'daysmart' and feed_url is null and api_key is not null and api_secret is not null)),
  foreign key (source_id, organization_id) references public.schedule_import_sources (id, organization_id) on delete cascade
);
alter table private.schedule_import_secrets enable row level security;
revoke all on table private.schedule_import_secrets from public, anon, authenticated, service_role;

-- schedule_import_place_rules -------------------------------------------------------
create table public.schedule_import_place_rules (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  source_id uuid not null,
  match_type text not null check (match_type in ('exact', 'prefix', 'contains')),
  pattern text not null check (char_length(pattern) between 1 and 200 and pattern = btrim(pattern)),
  space_id uuid not null,
  priority integer not null default 100 check (priority between 0 and 1000),
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (source_id, organization_id, location_id)
    references public.schedule_import_sources (id, organization_id, location_id) on delete cascade,
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create unique index schedule_import_place_rules_key
  on public.schedule_import_place_rules (source_id, match_type, lower(pattern));
create index schedule_import_place_rules_location_idx on public.schedule_import_place_rules (organization_id, location_id);
create index schedule_import_place_rules_source_idx
  on public.schedule_import_place_rules (source_id, organization_id, location_id);
create index schedule_import_place_rules_space_idx
  on public.schedule_import_place_rules (space_id, organization_id, location_id);
create index schedule_import_place_rules_created_by_idx
  on public.schedule_import_place_rules (created_by_person_id, organization_id) where created_by_person_id is not null;

-- schedule_import_kind_rules --------------------------------------------------------
create table public.schedule_import_kind_rules (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  source_id uuid not null,
  match_type text not null check (match_type in ('exact', 'prefix', 'contains')),
  pattern text not null check (char_length(pattern) between 1 and 200 and pattern = btrim(pattern)),
  kind text not null check (kind = any (private.booking_kinds())),
  priority integer not null default 100 check (priority between 0 and 1000),
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (source_id, organization_id, location_id)
    references public.schedule_import_sources (id, organization_id, location_id) on delete cascade,
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create unique index schedule_import_kind_rules_key
  on public.schedule_import_kind_rules (source_id, match_type, lower(pattern));
create index schedule_import_kind_rules_location_idx on public.schedule_import_kind_rules (organization_id, location_id);
create index schedule_import_kind_rules_source_idx
  on public.schedule_import_kind_rules (source_id, organization_id, location_id);
create index schedule_import_kind_rules_created_by_idx
  on public.schedule_import_kind_rules (created_by_person_id, organization_id) where created_by_person_id is not null;

-- schedule_import_runs --------------------------------------------------------------
-- warnings: at most 20, each 1 to 200 characters.
create function private.valid_import_warnings(p_warnings text[])
returns boolean language sql immutable set search_path = ''
as $$
  select p_warnings is not null and cardinality(p_warnings) <= 20
     and not exists (select 1 from unnest(p_warnings) w where w is null or char_length(w) not between 1 and 200)
$$;
-- unmatched_places: an array of at most 50 {name (1 to 200), count (>= 1)} objects.
create function private.valid_import_unmatched(p jsonb)
returns boolean language sql immutable set search_path = ''
as $$
  select p is not null and jsonb_typeof(p) = 'array' and jsonb_array_length(p) <= 50
     and not exists (
       select 1 from jsonb_array_elements(p) e
       where jsonb_typeof(e) <> 'object'
          or (select count(*) from jsonb_object_keys(e)) <> 2
          or jsonb_typeof(e -> 'name') is distinct from 'string'
          or char_length(e ->> 'name') not between 1 and 200
          or jsonb_typeof(e -> 'count') is distinct from 'number'
          or (e ->> 'count') !~ '^[1-9][0-9]{0,8}$')
$$;
revoke all on function private.valid_import_warnings(text[]), private.valid_import_unmatched(jsonb)
from public, anon, authenticated;

create table public.schedule_import_runs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  source_id uuid not null,
  trigger text not null check (trigger in ('cron', 'manual', 'file')),
  started_by_person_id uuid,                -- null for cron
  status text not null default 'running' check (status in ('running', 'ok', 'failed', 'refused')),
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  events_seen integer not null default 0 check (events_seen >= 0),
  inserted integer not null default 0 check (inserted >= 0),
  updated integer not null default 0 check (updated >= 0),
  removed integer not null default 0 check (removed >= 0),
  skipped integer not null default 0 check (skipped >= 0),
  clashes integer not null default 0 check (clashes >= 0),
  refused_removals integer check (refused_removals is null or refused_removals >= 1),  -- what a refused sync would have removed
  unmatched_places jsonb not null default '[]'::jsonb check (private.valid_import_unmatched(unmatched_places)),
  warnings text[] not null default '{}' check (private.valid_import_warnings(warnings)),
  error text check (error is null or char_length(error) between 1 and 300),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  constraint schedule_import_runs_finished check ((status = 'running') = (finished_at is null)),
  constraint schedule_import_runs_person check ((trigger = 'cron') = (started_by_person_id is null)),
  constraint schedule_import_runs_refused check (refused_removals is null or status = 'refused'),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (source_id, organization_id, location_id)
    references public.schedule_import_sources (id, organization_id, location_id) on delete cascade,
  foreign key (started_by_person_id, organization_id) references public.people (id, organization_id)
);
create index schedule_import_runs_location_idx on public.schedule_import_runs (organization_id, location_id);
create index schedule_import_runs_source_idx
  on public.schedule_import_runs (source_id, organization_id, location_id, started_at desc);
create index schedule_import_runs_started_by_idx
  on public.schedule_import_runs (started_by_person_id, organization_id) where started_by_person_id is not null;

-- bookings (changed) ----------------------------------------------------------------
alter table public.bookings
  add column source text not null default 'native' check (source in ('native', 'imported')),
  add column import_source_id uuid,
  add column import_uid text check (import_uid is null or char_length(import_uid) between 1 and 500),
  add column import_occurrence_start timestamptz,
  add column import_place text check (import_place is null or char_length(import_place) between 1 and 200),
  add column import_clash boolean not null default false;
alter table public.bookings alter column created_by_person_id drop not null;
alter table public.bookings drop constraint bookings_one_off_or_series;
alter table public.bookings
  add constraint bookings_one_off_or_series
    check (source <> 'native' or ((series_id is null) = (client_submission_id is not null))),
  add constraint bookings_source_shape check (
    (source = 'native' and created_by_person_id is not null and import_source_id is null and import_uid is null
     and import_occurrence_start is null and import_place is null and not import_clash)
    or (source = 'imported' and created_by_person_id is null and series_id is null and client_submission_id is null
        and contact_name is null and contact_note is null and not hours_override
        and import_source_id is not null and import_uid is not null and import_occurrence_start is not null)),
  add constraint bookings_import_key unique (import_source_id, import_uid, import_occurrence_start),
  add constraint finite_import_occurrence_start check (import_occurrence_start is null or isfinite(import_occurrence_start)),
  add foreign key (import_source_id, organization_id, location_id)
    references public.schedule_import_sources (id, organization_id, location_id);
create index bookings_import_source_idx on public.bookings (import_source_id, organization_id, location_id, start_at)
  where import_source_id is not null;

-- A row is native or imported for life, and keeps its import key.
drop trigger bookings_immutable on public.bookings;
create trigger bookings_immutable before update on public.bookings
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'series_id', 'kind',
                                                            'created_by_person_id', 'client_submission_id', 'source',
                                                            'import_source_id', 'import_uid', 'import_occurrence_start');

-- Readers of bookings see the new columns (contact columns stay hidden, 20261211000200 L1).
grant select (source, import_source_id, import_uid, import_occurrence_start, import_place, import_clash)
  on table public.bookings to authenticated;

-- No timestamp or date column accepts +/-infinity (000600 rule).
do $$
declare
  r record;
begin
  for r in
    select c.relname, a.attname
    from pg_catalog.pg_attribute a
    join pg_catalog.pg_class c on c.oid = a.attrelid
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
      and c.relname in ('schedule_import_sources', 'schedule_import_place_rules', 'schedule_import_kind_rules',
                        'schedule_import_runs')
      and a.attnum > 0 and not a.attisdropped
      and a.atttypid in ('timestamptz'::regtype, 'timestamp'::regtype, 'date'::regtype)
    order by c.relname, a.attnum
  loop
    execute format('alter table public.%I add constraint %I check (%I is null or isfinite(%I))',
                   r.relname, left('finite_' || r.attname, 63), r.attname, r.attname);
  end loop;
end;
$$;

-- ===========================================================================
-- Triggers: timestamps, immutable columns, audit
-- ===========================================================================
create trigger schedule_import_sources_timestamps before insert or update on public.schedule_import_sources
  for each row execute function private.tg_set_timestamps();
create trigger schedule_import_sources_immutable before update on public.schedule_import_sources
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'provider',
                                                            'created_by_person_id');
create trigger schedule_import_place_rules_timestamps before insert or update on public.schedule_import_place_rules
  for each row execute function private.tg_set_timestamps();
create trigger schedule_import_place_rules_immutable before update on public.schedule_import_place_rules
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'source_id',
                                                            'created_by_person_id');
create trigger schedule_import_kind_rules_timestamps before insert or update on public.schedule_import_kind_rules
  for each row execute function private.tg_set_timestamps();
create trigger schedule_import_kind_rules_immutable before update on public.schedule_import_kind_rules
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'source_id',
                                                            'created_by_person_id');
create trigger schedule_import_runs_timestamps before insert or update on public.schedule_import_runs
  for each row execute function private.tg_set_timestamps();
create trigger schedule_import_runs_immutable before update on public.schedule_import_runs
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'source_id', 'trigger',
                                                            'started_by_person_id', 'started_at');

-- Audit. The secrets table is never audited. A run's warnings may quote the other system's event
-- titles: redacted.
do $$
begin
  perform private.enable_audit('public.schedule_import_sources');
  perform private.enable_audit('public.schedule_import_place_rules');
  perform private.enable_audit('public.schedule_import_kind_rules');
  perform private.enable_audit('public.schedule_import_runs', 'id', array['warnings']);
end;
$$;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.schedule_import_sources enable row level security;
alter table public.schedule_import_place_rules enable row level security;
alter table public.schedule_import_kind_rules enable row level security;
alter table public.schedule_import_runs enable row level security;

create policy schedule_import_sources_select on public.schedule_import_sources for select to authenticated
  using (public.has_permission(organization_id, location_id, 'facility_schedule', 'admin'));
create policy schedule_import_place_rules_select on public.schedule_import_place_rules for select to authenticated
  using (public.has_permission(organization_id, location_id, 'facility_schedule', 'admin'));
create policy schedule_import_kind_rules_select on public.schedule_import_kind_rules for select to authenticated
  using (public.has_permission(organization_id, location_id, 'facility_schedule', 'admin'));
create policy schedule_import_runs_select on public.schedule_import_runs for select to authenticated
  using (public.has_permission(organization_id, location_id, 'facility_schedule', 'admin'));

revoke all on table public.schedule_import_sources, public.schedule_import_place_rules, public.schedule_import_kind_rules,
  public.schedule_import_runs
from public, anon, authenticated, service_role;
-- Reads only, for signed-in people (admins, by the policies). service_role reads none of these
-- tables; the sync and the worker call the SECURITY DEFINER functions below.
grant select on table public.schedule_import_sources, public.schedule_import_place_rules, public.schedule_import_kind_rules,
  public.schedule_import_runs
to authenticated;

-- ===========================================================================
-- Helpers
-- ===========================================================================

-- The spaces an import into p_space_id is tied to: the space, its parent and its children (archived
-- children too). A native booking of any of them would share a held space with the import.
create function private.import_related_spaces(p_space_id uuid)
returns uuid[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(array_agg(distinct x order by x), '{}'::uuid[])
  from (
    select s.id as x from public.spaces s where s.id = p_space_id
    union all
    select s.parent_space_id from public.spaces s where s.id = p_space_id and s.parent_space_id is not null
    union all
    select k.id from public.spaces k
    join public.spaces s on s.id = p_space_id and k.parent_space_id = s.id and k.organization_id = s.organization_id) q
$$;

-- Take the per-space locks the booking functions take (facility:space:<id>) on p_spaces, in uuid order.
create function private.lock_spaces(p_spaces uuid[])
returns void
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_id uuid;
begin
  for v_id in select distinct x from unnest(coalesce(p_spaces, '{}'::uuid[])) x where x is not null order by x loop
    perform pg_advisory_xact_lock(hashtextextended('facility:space:' || v_id::text, 0));
  end loop;
end;
$$;

-- The non-archived source (if any) that imports into p_space_id, its parent or one of its children:
-- its default space or one of its place rules' spaces. The first by name.
create function private.import_source_for_space(p_space_id uuid)
returns table (source_id uuid, source_name text)
language sql
stable
security definer
set search_path = ''
as $$
  with sp as (select s.id, s.organization_id, s.location_id from public.spaces s where s.id = p_space_id),
  rel as (select unnest(private.import_related_spaces(p_space_id)) as rid)
  select src.id, src.name
  from public.schedule_import_sources src
  join sp on src.organization_id = sp.organization_id and src.location_id = sp.location_id
  where src.status <> 'archived'
    and (src.default_space_id in (select rid from rel)
         or exists (select 1 from public.schedule_import_place_rules r
                    where r.source_id = src.id and r.organization_id = src.organization_id
                      and r.space_id in (select rid from rel)))
  order by src.name, src.id
  limit 1
$$;

-- Refuse to tie p_space_id to an import while it, its parent or a child has a future confirmed
-- native booking (23514, DETAIL native_bookings_on_space). Takes those spaces' locks first, so a
-- native booking made at the same moment either is counted here or is refused by the write lock.
create function private.check_import_space_free(p_space_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_rel uuid[] := private.import_related_spaces(p_space_id);
  v_n bigint;
  v_name text;
begin
  perform private.lock_spaces(v_rel);
  select count(*) into v_n from public.bookings b
  where b.space_id = any (v_rel) and b.source = 'native' and b.status = 'confirmed' and b.end_at > now();
  if v_n > 0 then
    select s.name into v_name from public.spaces s where s.id = p_space_id;
    raise exception '% has % % made here. Cancel or move them first.', v_name, v_n,
      case when v_n = 1 then 'booking' else 'bookings' end
      using errcode = 'check_violation', detail = 'native_bookings_on_space';
  end if;
end;
$$;

-- The spaces a source imports into (default space and place rule spaces), non-archived ones only.
create function private.import_source_spaces(p_source_id uuid)
returns uuid[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(array_agg(distinct x.id order by x.id), '{}'::uuid[])
  from (
    select s.id from public.schedule_import_sources src
    join public.spaces s on s.id = src.default_space_id and s.organization_id = src.organization_id
    where src.id = p_source_id and s.archived_at is null
    union all
    select s.id from public.schedule_import_place_rules r
    join public.spaces s on s.id = r.space_id and s.organization_id = r.organization_id
    where r.source_id = p_source_id and s.archived_at is null) x
$$;

-- Is a feed or DaySmart source stale (no successful sync in the last 6 hours)? File sources never are.
create function private.import_source_stale(p_provider text, p_last_synced_at timestamptz)
returns boolean
language sql
stable
set search_path = ''
as $$
  select p_provider in ('ical_feed', 'daysmart')
     and (p_last_synced_at is null or p_last_synced_at < now() - private.import_stale_after())
$$;

-- Why a feed link is refused, or null when it is fine. Never quotes the link.
create function private.import_feed_url_problem(p_url text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_authority text;
begin
  if p_url is null or p_url = '' then
    return 'add the calendar link';
  end if;
  if char_length(p_url) > 2000 then
    return 'the link is at most 2,000 characters';
  end if;
  if p_url ~ '[[:space:][:cntrl:]]' then
    return 'the link cannot contain spaces';
  end if;
  if p_url !~* '^https://' then
    return 'the link must start with https://';
  end if;
  v_authority := substring(p_url from '^[Hh][Tt][Tt][Pp][Ss]://([^/?#]*)');
  if v_authority is null or v_authority = '' then
    return 'the link has no address';
  end if;
  if position('@' in v_authority) > 0 then
    return 'the link cannot hold a user name or password';
  end if;
  return null;
end;
$$;

-- What a tenant sees of a feed link: https://<host>/…<last 4 characters>.
create function private.mask_feed_url(p_url text)
returns text
language sql
immutable
set search_path = ''
as $$
  select 'https://' || left(lower(substring(p_url from '^[Hh][Tt][Tt][Pp][Ss]://([^/?#]*)')), 60) || '/…' || right(p_url, 4)
$$;

-- An error text fit to store and show: no link (any scheme://... becomes [link]), control
-- characters and runs of spaces become one space, trimmed, at most 300 characters; empty becomes
-- "The sync failed."
create function private.import_plain_error(p_error text)
returns text
language sql
immutable
set search_path = ''
as $$
  select coalesce(nullif(btrim(left(btrim(regexp_replace(regexp_replace(coalesce(p_error, ''),
                                                        '[A-Za-z][A-Za-z0-9+.-]*://[^[:space:][:cntrl:]]*', '[link]', 'g'),
                                         '[[:space:][:cntrl:]]+', ' ', 'g')), 300)), ''),
                  'The sync failed.')
$$;

-- A text as a timestamptz, or null when it is not one (or not finite).
create function private.try_timestamptz(p text)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  v timestamptz;
begin
  if p is null or char_length(p) > 64 then
    return null;
  end if;
  v := p::timestamptz;
  return case when isfinite(v) then v end;
exception when others then
  return null;
end;
$$;

-- The answer of a finished (or running) run, as apply_import_run returns it.
create function private.import_run_result(p_run public.schedule_import_runs)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'status', p_run.status, 'run_id', p_run.id, 'events_seen', p_run.events_seen, 'inserted', p_run.inserted,
    'updated', p_run.updated, 'removed', p_run.removed, 'skipped', p_run.skipped, 'clashes', p_run.clashes,
    'refused_removals', p_run.refused_removals, 'error', p_run.error)
$$;

-- A failed or refused run: the source's last status and error, one more failure in a row, the lock
-- released (if this run held it). The first failure of an episode (alerted_at null) emits
-- schedule_import.failed (ids only) and sets alerted_at, so an episode alerts once.
create function private.import_record_failure(p_source_id uuid, p_run_id uuid, p_status text, p_error text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
begin
  update public.schedule_import_sources s
  set last_status = p_status, last_error = p_error,
      consecutive_failures = least(s.consecutive_failures + 1, 1000000),
      lock_run_id = case when s.lock_run_id = p_run_id then null else s.lock_run_id end,
      lock_expires_at = case when s.lock_run_id = p_run_id then null else s.lock_expires_at end
  where s.id = p_source_id
  returning * into v_s;
  if v_s.id is null or v_s.alerted_at is not null or v_s.status = 'archived' then
    return;
  end if;
  perform private.emit_event(
    v_s.organization_id, v_s.location_id, 'schedule_import.failed', 'schedule_import_sources', v_s.id,
    jsonb_build_object('source_id', v_s.id, 'location_id', v_s.location_id, 'run_id', p_run_id, 'status', p_status));
  update public.schedule_import_sources s set alerted_at = now() where s.id = v_s.id;
end;
$$;

-- Holds of an imported booking (ADR-0006), without ever raising: takes the space's lock, and when
-- something else already holds any of its spaces then, places nothing and returns false (a clash).
-- Otherwise writes the holds and returns true. Imports of one location run one at a time and native
-- bookings never touch a space an import uses (the write lock), so nothing can slip in between.
create function private.place_import_holds(p_b public.bookings)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_spaces uuid[];
  v_range tstzrange;
begin
  perform pg_advisory_xact_lock(hashtextextended('facility:space:' || p_b.space_id::text, 0));
  v_spaces := private.booking_hold_spaces(p_b.space_id);
  v_range := tstzrange(p_b.start_at - make_interval(mins => p_b.setup_minutes),
                       p_b.end_at + make_interval(mins => p_b.cleanup_minutes), '[)');
  if exists (select 1 from public.booking_space_holds h
             where h.active and h.space_id = any (v_spaces) and h.held_range && v_range and h.booking_id <> p_b.id) then
    return false;
  end if;
  insert into public.booking_space_holds (organization_id, location_id, booking_id, space_id, held_range, active)
  select p_b.organization_id, p_b.location_id, p_b.id, x, v_range, true from unnest(v_spaces) x;
  return true;
end;
$$;

-- Run p_sql-free work with the write lock open: set rec.import_apply on (transaction-local) and
-- return the value it had, so the caller can put it back.
create function private.open_import_lock()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_prev text := current_setting('rec.import_apply', true);
begin
  perform set_config('rec.import_apply', 'on', true);
  return coalesce(v_prev, '');
end;
$$;
create function private.close_import_lock(p_prev text)
returns void
language sql
volatile
set search_path = ''
as $$ select set_config('rec.import_apply', case when p_prev = 'on' then 'on' else 'off' end, true) $$;

-- Cancel one imported booking (the write lock must be open): status, holds inactive, and
-- booking.cancelled (imported: true) when it ends in the future. p_me: who cancelled (null for a sync).
create function private.cancel_imported_booking(p_b public.bookings, p_me uuid)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_b public.bookings%rowtype;
begin
  update public.bookings b set status = 'cancelled', cancelled_at = now(), cancelled_by_person_id = p_me
  where b.id = p_b.id and b.status = 'confirmed'
  returning * into v_b;
  if v_b.id is null then
    return false;
  end if;
  update public.booking_space_holds h set active = false where h.booking_id = v_b.id and h.active;
  if v_b.end_at > now() then
    perform private.emit_booking_event('booking.cancelled', v_b, jsonb_build_object('imported', true));
  end if;
  return true;
end;
$$;

revoke all on function
  private.import_related_spaces(uuid),
  private.lock_spaces(uuid[]),
  private.import_source_for_space(uuid),
  private.check_import_space_free(uuid),
  private.import_source_spaces(uuid),
  private.import_source_stale(text, timestamptz),
  private.import_feed_url_problem(text),
  private.mask_feed_url(text),
  private.import_plain_error(text),
  private.try_timestamptz(text),
  private.import_run_result(public.schedule_import_runs),
  private.import_record_failure(uuid, uuid, text, text),
  private.place_import_holds(public.bookings),
  private.open_import_lock(),
  private.close_import_lock(text),
  private.cancel_imported_booking(public.bookings, uuid)
from public, anon, authenticated;

-- ===========================================================================
-- The write lock on bookings
-- ===========================================================================
-- BEFORE INSERT OR UPDATE on bookings, before every other trigger (the name sorts first):
--   * a row that is or was imported is written only while rec.import_apply is 'on' (set only by
--     apply_import_run and set_import_source_status here). Anything else, update_booking,
--     cancel_booking, a direct write by any role, is refused: 42501, DETAIL imported_booking;
--   * a native insert, or a native update that changes the space or the time, is refused when the
--     space, its parent or one of its children is a space a non-archived source of the location
--     imports into: "<space> gets its schedule from <source>. Book it there." 42501, DETAIL
--     imported_space. The space locks are taken first (as the booking functions do), so a rule saved
--     at the same moment either is seen here or sees this booking.
create function private.tg_bookings_import_lock()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_src record;
  v_name text;
begin
  if new.source = 'imported' or (tg_op = 'UPDATE' and old.source = 'imported') then
    if current_setting('rec.import_apply', true) is distinct from 'on' then
      raise exception 'This booking comes from an outside schedule. Change it there.'
        using errcode = 'insufficient_privilege', detail = 'imported_booking';
    end if;
    return new;
  end if;
  if tg_op = 'UPDATE' and (new.space_id, new.start_at, new.end_at) is not distinct from (old.space_id, old.start_at, old.end_at) then
    return new;
  end if;
  if tg_op = 'UPDATE' then
    perform private.lock_spaces(array[old.space_id, new.space_id]);
  else
    perform private.lock_spaces(array[new.space_id]);
  end if;
  select * into v_src from private.import_source_for_space(new.space_id);
  if v_src.source_id is not null then
    select s.name into v_name from public.spaces s where s.id = new.space_id;
    raise exception '% gets its schedule from %. Book it there.', v_name, v_src.source_name
      using errcode = 'insufficient_privilege', detail = 'imported_space';
  end if;
  return new;
end;
$$;
revoke all on function private.tg_bookings_import_lock() from public, anon, authenticated;

create trigger bookings_00_import_lock before insert or update on public.bookings
  for each row execute function private.tg_bookings_import_lock();

-- ===========================================================================
-- Sources: facility_schedule admin at the location
-- ===========================================================================

-- Create (p_source_id null) or change a source. p_provider ical_feed / file / daysmart, fixed at
-- creation (activenet is reserved: refused for now). p_default_space_id: null or an active space of
-- the location; p_default_kind: a booking kind (null = other); p_window_past_days 0 to 31 (null =
-- 7); p_window_future_days 1 to 400 (null = 180); p_daysmart_company: DaySmart only, 1 to 100.
-- Names are unique among the location's non-archived sources (case ignored); at most 10 non-archived
-- per location. A new or changed default space is refused while it (or its parent or a child) has
-- future native bookings (23514 native_bookings_on_space). An archived source cannot change.
create function public.save_import_source(
  p_source_id uuid, p_location_id uuid, p_name text, p_provider text, p_default_space_id uuid default null,
  p_default_kind text default null, p_window_past_days integer default null, p_window_future_days integer default null,
  p_daysmart_company text default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_s public.schedule_import_sources%rowtype;
  v_name text := btrim(p_name);
  v_kind text := coalesce(p_default_kind, 'other');
  v_past integer := coalesce(p_window_past_days, 7);
  v_future integer := coalesce(p_window_future_days, 180);
  v_company text := nullif(btrim(p_daysmart_company), '');
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_source_id is not null then
    select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
    -- A source of another location (or organization) is refused like an unknown id.
    if not found or v_s.organization_id <> v_l.organization_id or v_s.location_id <> v_l.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_name is null or char_length(v_name) not between 1 and 100 then
    raise exception 'a name needs 1 to 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_provider = 'activenet' then
    raise exception 'ACTIVE Net is not available yet' using errcode = 'invalid_parameter_value';
  end if;
  if p_provider is null or p_provider not in ('ical_feed', 'file', 'daysmart') then
    raise exception 'choose where the schedule comes from' using errcode = 'invalid_parameter_value';
  end if;
  if not (v_kind = any (private.booking_kinds())) then
    raise exception 'choose a kind of booking' using errcode = 'invalid_parameter_value';
  end if;
  if v_past not between 0 and 31 then
    raise exception 'look back 0 to 31 days' using errcode = 'invalid_parameter_value';
  end if;
  if v_future not between 1 and 400 then
    raise exception 'look ahead 1 to 400 days' using errcode = 'invalid_parameter_value';
  end if;
  if v_company is not null and p_provider <> 'daysmart' then
    raise exception 'a DaySmart company is only for DaySmart sources' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_company) > 100 then
    raise exception 'a DaySmart company has at most 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_default_space_id is not null and not exists (
       select 1 from public.spaces s
       where s.id = p_default_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('schedule_imports:sources:' || v_l.id::text, 0));
  if p_source_id is not null then
    select * into v_s from public.schedule_import_sources s where s.id = p_source_id for update;
    if v_s.status = 'archived' then
      raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
    end if;
    if p_provider <> v_s.provider then
      raise exception 'the kind of source cannot change' using errcode = 'invalid_parameter_value';
    end if;
    if p_default_space_id is not null and p_default_space_id is distinct from v_s.default_space_id then
      perform private.check_import_space_free(p_default_space_id);
    end if;
    begin
      update public.schedule_import_sources s
      set name = v_name, default_space_id = p_default_space_id, default_kind = v_kind, window_past_days = v_past,
          window_future_days = v_future, daysmart_company = v_company
      where s.id = v_s.id
        and (s.name, s.default_space_id, s.default_kind, s.window_past_days, s.window_future_days, s.daysmart_company)
            is distinct from (v_name, p_default_space_id, v_kind, v_past, v_future, v_company);
    exception when unique_violation then
      raise exception 'a source with that name already exists here' using errcode = 'invalid_parameter_value';
    end;
    return v_s.id;
  end if;

  if (select count(*) from public.schedule_import_sources s where s.location_id = v_l.id and s.archived_at is null)
     >= private.max_import_sources_per_location() then
    raise exception 'a location has at most 10 schedule sources' using errcode = 'check_violation',
      detail = 'too_many_import_sources';
  end if;
  if p_default_space_id is not null then
    perform private.check_import_space_free(p_default_space_id);
  end if;
  begin
    insert into public.schedule_import_sources (organization_id, location_id, name, provider, default_space_id, default_kind,
                                                window_past_days, window_future_days, daysmart_company, created_by_person_id)
    values (v_l.organization_id, v_l.id, v_name, p_provider, p_default_space_id, v_kind, v_past, v_future, v_company,
            public.current_person_id(v_l.organization_id))
    returning * into v_s;
  exception when unique_violation then
    raise exception 'a source with that name already exists here' using errcode = 'invalid_parameter_value';
  end;
  return v_s.id;
end;
$$;

-- Store a source's link (ical_feed: p_feed_url, https:// only, at most 2,000 characters, no spaces or
-- control characters, no user name or password; the app turns webcal:// into https:// first) or its
-- DaySmart key and secret (daysmart: p_api_key and p_api_secret). File sources have none. The value
-- goes to private.schedule_import_secrets only; the source keeps secret_masked and secret_updated_at.
-- Refusals never quote the value.
create function public.set_import_source_secret(
  p_source_id uuid, p_feed_url text default null, p_api_key text default null, p_api_secret text default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
  v_problem text;
  v_key text := btrim(p_api_key);
  v_secret text := btrim(p_api_secret);
  v_masked text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id for update;
  if v_s.status = 'archived' then
    raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_s.provider = 'file' then
    raise exception 'a file source has no link or key' using errcode = 'invalid_parameter_value';
  end if;
  if v_s.provider = 'ical_feed' then
    if p_api_key is not null or p_api_secret is not null then
      raise exception 'a calendar feed takes a link only' using errcode = 'invalid_parameter_value';
    end if;
    v_problem := private.import_feed_url_problem(p_feed_url);
    if v_problem is not null then
      raise exception '%', v_problem using errcode = 'invalid_parameter_value';
    end if;
    v_masked := private.mask_feed_url(p_feed_url);
    insert into private.schedule_import_secrets as x (source_id, organization_id, provider, feed_url, api_key, api_secret)
    values (v_s.id, v_s.organization_id, 'ical_feed', p_feed_url, null, null)
    on conflict (source_id) do update set feed_url = excluded.feed_url, api_key = null, api_secret = null, updated_at = now();
  else
    if p_feed_url is not null then
      raise exception 'DaySmart takes a key and a secret, not a link' using errcode = 'invalid_parameter_value';
    end if;
    if v_key is null or v_secret is null or char_length(v_key) not between 1 and 500
       or char_length(v_secret) not between 1 and 500
       or v_key ~ '[[:space:][:cntrl:]]' or v_secret ~ '[[:space:][:cntrl:]]' then
      raise exception 'enter the DaySmart key and secret' using errcode = 'invalid_parameter_value';
    end if;
    v_masked := 'DaySmart key …' || right(v_key, 2);
    insert into private.schedule_import_secrets as x (source_id, organization_id, provider, feed_url, api_key, api_secret)
    values (v_s.id, v_s.organization_id, 'daysmart', null, v_key, v_secret)
    on conflict (source_id) do update set feed_url = null, api_key = excluded.api_key, api_secret = excluded.api_secret,
                                          updated_at = now();
  end if;
  update public.schedule_import_sources s set secret_masked = v_masked, secret_updated_at = now() where s.id = v_s.id;
end;
$$;

-- Pause, resume, archive or restore a source (p_status active / paused / archived).
--   archived: the source's future imported bookings are cancelled (booking.cancelled, imported: true),
--     its lock and waiver are cleared, and its spaces are free for native bookings again.
--   from archived: counts against the 10 and the name rule again, and is refused while one of its
--     spaces has future native bookings (23514 native_bookings_on_space).
--   paused: kept as it is (its spaces stay locked); no sync runs.
create function public.set_import_source_status(p_source_id uuid, p_status text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
  v_b public.bookings%rowtype;
  v_me uuid;
  v_prev text;
  v_sp uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  if p_status is null or p_status not in ('active', 'paused', 'archived') then
    raise exception 'choose active, paused or archived' using errcode = 'invalid_parameter_value';
  end if;
  v_me := public.current_person_id(v_s.organization_id);
  perform pg_advisory_xact_lock(hashtextextended('schedule_imports:sources:' || v_s.location_id::text, 0));
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id for update;
  if v_s.status = p_status then
    return;
  end if;

  if p_status = 'archived' then
    -- The same lock an apply holds, so an apply of this location is not halfway through.
    perform pg_advisory_xact_lock(hashtextextended('schedule_imports:apply:' || v_s.location_id::text, 0));
    update public.schedule_import_sources s
    set status = 'archived', archived_at = now(), lock_run_id = null, lock_expires_at = null,
        removal_waiver_max = null, removal_waiver_person_id = null, removal_waiver_expires_at = null
    where s.id = v_s.id;
    v_prev := private.open_import_lock();
    -- A source's imported rows inside its window are at most 5,000 per sync; the limit bounds the loop.
    for v_b in
      select * from public.bookings b
      where b.import_source_id = v_s.id and b.organization_id = v_s.organization_id and b.status = 'confirmed'
        and b.end_at > now()
      order by b.start_at, b.id
      limit 100000
      for update
    loop
      perform private.cancel_imported_booking(v_b, v_me);
    end loop;
    perform private.close_import_lock(v_prev);
    return;
  end if;

  if v_s.status = 'archived' then
    if (select count(*) from public.schedule_import_sources s where s.location_id = v_s.location_id and s.archived_at is null)
       >= private.max_import_sources_per_location() then
      raise exception 'a location has at most 10 schedule sources' using errcode = 'check_violation',
        detail = 'too_many_import_sources';
    end if;
    -- At most 201 spaces (the default space and 200 place rules).
    foreach v_sp in array private.import_source_spaces(v_s.id) loop
      perform private.check_import_space_free(v_sp);
    end loop;
  end if;
  begin
    update public.schedule_import_sources s set status = p_status, archived_at = null where s.id = v_s.id;
  exception when unique_violation then
    raise exception 'a source with that name already exists here' using errcode = 'invalid_parameter_value';
  end;
end;
$$;

-- ===========================================================================
-- Place and kind rules: facility_schedule admin at the source's location
-- ===========================================================================

-- Create (p_rule_id null) or change a place rule of a source: the other system's place name matched
-- exactly, by its start (prefix) or anywhere (contains), case ignored, trimmed (no regex), maps to
-- p_space_id (an active space of the source's location). p_priority 0 to 1000 (null = 100; highest
-- first). At most 200 per source; one rule per (match type, pattern). A new or changed space is
-- refused while it (or its parent or a child) has future native bookings.
create function public.save_import_place_rule(
  p_rule_id uuid, p_source_id uuid, p_match_type text, p_pattern text, p_space_id uuid, p_priority integer default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
  v_r public.schedule_import_place_rules%rowtype;
  v_pattern text := btrim(p_pattern);
  v_priority integer := coalesce(p_priority, 100);
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_rule_id is not null then
    select * into v_r from public.schedule_import_place_rules r where r.id = p_rule_id;
    if not found or v_r.source_id <> v_s.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  if v_s.status = 'archived' then
    raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_match_type is null or p_match_type not in ('exact', 'prefix', 'contains') then
    raise exception 'choose is, starts with or contains' using errcode = 'invalid_parameter_value';
  end if;
  if v_pattern is null or char_length(v_pattern) not between 1 and 200 then
    raise exception 'a pattern needs 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if v_priority not between 0 and 1000 then
    raise exception 'the priority is 0 to 1000' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is null or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_s.organization_id and s.location_id = v_s.location_id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('schedule_imports:rules:' || v_s.id::text, 0));
  if p_rule_id is null or p_space_id is distinct from v_r.space_id then
    perform private.check_import_space_free(p_space_id);
  end if;
  if p_rule_id is not null then
    begin
      update public.schedule_import_place_rules r
      set match_type = p_match_type, pattern = v_pattern, space_id = p_space_id, priority = v_priority
      where r.id = v_r.id
        and (r.match_type, r.pattern, r.space_id, r.priority) is distinct from (p_match_type, v_pattern, p_space_id, v_priority);
    exception when unique_violation then
      raise exception 'a rule like that already exists' using errcode = 'invalid_parameter_value';
    end;
    return v_r.id;
  end if;
  if (select count(*) from public.schedule_import_place_rules r where r.source_id = v_s.id)
     >= private.max_import_rules_per_source() then
    raise exception 'a source holds at most 200 place rules' using errcode = 'check_violation',
      detail = 'too_many_import_rules';
  end if;
  begin
    insert into public.schedule_import_place_rules (organization_id, location_id, source_id, match_type, pattern, space_id,
                                                    priority, created_by_person_id)
    values (v_s.organization_id, v_s.location_id, v_s.id, p_match_type, v_pattern, p_space_id, v_priority,
            public.current_person_id(v_s.organization_id))
    returning * into v_r;
  exception when unique_violation then
    raise exception 'a rule like that already exists' using errcode = 'invalid_parameter_value';
  end;
  return v_r.id;
end;
$$;

-- Delete a place rule. Bookings already imported into its space stay until the next sync.
create function public.delete_import_place_rule(p_rule_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.schedule_import_place_rules%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.schedule_import_place_rules r where r.id = p_rule_id;
  if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  delete from public.schedule_import_place_rules r where r.id = v_r.id;
end;
$$;

-- Create (p_rule_id null) or change a kind rule: an event title matched as above maps to p_kind (a
-- booking kind). Same limits. A booking keeps the kind it was first imported with.
create function public.save_import_kind_rule(
  p_rule_id uuid, p_source_id uuid, p_match_type text, p_pattern text, p_kind text, p_priority integer default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
  v_r public.schedule_import_kind_rules%rowtype;
  v_pattern text := btrim(p_pattern);
  v_priority integer := coalesce(p_priority, 100);
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_rule_id is not null then
    select * into v_r from public.schedule_import_kind_rules r where r.id = p_rule_id;
    if not found or v_r.source_id <> v_s.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  if v_s.status = 'archived' then
    raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_match_type is null or p_match_type not in ('exact', 'prefix', 'contains') then
    raise exception 'choose is, starts with or contains' using errcode = 'invalid_parameter_value';
  end if;
  if v_pattern is null or char_length(v_pattern) not between 1 and 200 then
    raise exception 'a pattern needs 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if v_priority not between 0 and 1000 then
    raise exception 'the priority is 0 to 1000' using errcode = 'invalid_parameter_value';
  end if;
  if p_kind is null or not (p_kind = any (private.booking_kinds())) then
    raise exception 'choose a kind of booking' using errcode = 'invalid_parameter_value';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('schedule_imports:rules:' || v_s.id::text, 0));
  if p_rule_id is not null then
    begin
      update public.schedule_import_kind_rules r
      set match_type = p_match_type, pattern = v_pattern, kind = p_kind, priority = v_priority
      where r.id = v_r.id
        and (r.match_type, r.pattern, r.kind, r.priority) is distinct from (p_match_type, v_pattern, p_kind, v_priority);
    exception when unique_violation then
      raise exception 'a rule like that already exists' using errcode = 'invalid_parameter_value';
    end;
    return v_r.id;
  end if;
  if (select count(*) from public.schedule_import_kind_rules r where r.source_id = v_s.id)
     >= private.max_import_rules_per_source() then
    raise exception 'a source holds at most 200 kind rules' using errcode = 'check_violation',
      detail = 'too_many_import_rules';
  end if;
  begin
    insert into public.schedule_import_kind_rules (organization_id, location_id, source_id, match_type, pattern, kind,
                                                   priority, created_by_person_id)
    values (v_s.organization_id, v_s.location_id, v_s.id, p_match_type, v_pattern, p_kind, v_priority,
            public.current_person_id(v_s.organization_id))
    returning * into v_r;
  exception when unique_violation then
    raise exception 'a rule like that already exists' using errcode = 'invalid_parameter_value';
  end;
  return v_r.id;
end;
$$;

create function public.delete_import_kind_rule(p_rule_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.schedule_import_kind_rules%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.schedule_import_kind_rules r where r.id = p_rule_id;
  if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  delete from public.schedule_import_kind_rules r where r.id = v_r.id;
end;
$$;

-- A one-time waiver for a refused removal: the next sync of the source within 15 minutes may remove
-- up to p_max_removals (1 to 5,000) bookings (an empty read or a mass removal). Recorded on the
-- source with who and until when (audited); used up by the sync that uses it.
create function public.confirm_import_removal(p_source_id uuid, p_max_removals integer)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.schedule_import_sources%rowtype;
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_s.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('schedule_import_admin');
  if p_max_removals is null or p_max_removals not between 1 and 5000 then
    raise exception 'choose how many bookings may be removed (1 to 5,000)' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = p_source_id for update;
  if v_s.status = 'archived' then
    raise exception 'this source is archived' using errcode = 'invalid_parameter_value';
  end if;
  update public.schedule_import_sources s
  set removal_waiver_max = p_max_removals, removal_waiver_person_id = v_me, removal_waiver_expires_at = now() + interval '15 minutes'
  where s.id = v_s.id;
end;
$$;

-- ===========================================================================
-- Starting a sync: a person (manual, file) or the service role (cron)
-- ===========================================================================

-- Start a sync of a source and take its lock for 10 minutes.
--   A signed-in caller: p_trigger 'manual' (a feed or DaySmart source) or 'file' (a file source),
--     facility_schedule admin at the source's location with a person there (42501 otherwise, also for
--     an unknown source); counts against schedule_import_admin; at most one manual or file run per
--     source per 2 minutes.
--   The service role (no user): p_trigger 'cron' only.
-- Returns jsonb:
--   {status: 'started', run_id, config: {source_id, location_id, provider, timezone, window_past_days,
--     window_future_days, default_space_id, default_kind, daysmart_company, place_rules: [{match_type,
--     pattern, space_id, priority}], kind_rules: [{match_type, pattern, kind, priority}]}} (no secret)
--   {status: 'locked', retry_after_seconds}      another sync of the source is running
--   {status: 'rate_limited', retry_after_seconds} a manual or file run started in the last 2 minutes
--   {status: 'inactive'}                          paused, archived, its location archived, or a cron
--                                                 run of a file source
--   {status: 'no_secret'}                         a feed or DaySmart source with no link or key yet
--   {status: 'not_found'}                         (service role only) no such source
-- A lock left by a run that never finished (expired) fails that run first ("The last sync stopped
-- before it finished."). Runs of the source older than 90 days are deleted.
create function public.start_import_run(p_source_id uuid, p_trigger text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_s public.schedule_import_sources%rowtype;
  v_l public.locations%rowtype;
  v_me uuid;
  v_run public.schedule_import_runs%rowtype;
  v_last timestamptz;
  v_err text;
begin
  if p_trigger is null or p_trigger not in ('cron', 'manual', 'file') then
    raise exception 'choose how the sync was started' using errcode = 'invalid_parameter_value';
  end if;
  if v_uid is null then
    if p_trigger <> 'cron' then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
    if not found then
      return jsonb_build_object('status', 'not_found');
    end if;
  else
    if p_trigger = 'cron' then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    select * into v_s from public.schedule_import_sources s where s.id = p_source_id;
    if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') is not true then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    v_me := public.current_person_id(v_s.organization_id);
    if v_me is null or v_me not in (select private.my_person_ids()) then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    perform private.enforce_write_limit('schedule_import_admin');
    if p_trigger = 'file' and v_s.provider <> 'file' then
      raise exception 'this source reads a link, not a file' using errcode = 'invalid_parameter_value';
    end if;
    if p_trigger = 'manual' and v_s.provider = 'file' then
      raise exception 'upload a file for this source' using errcode = 'invalid_parameter_value';
    end if;
  end if;

  select * into v_s from public.schedule_import_sources s where s.id = p_source_id for update;
  select * into v_l from public.locations l where l.id = v_s.location_id and l.organization_id = v_s.organization_id;
  if v_s.status <> 'active' or v_l.archived_at is not null or (p_trigger = 'cron' and v_s.provider = 'file') then
    return jsonb_build_object('status', 'inactive');
  end if;
  if v_s.provider <> 'file' and not exists (select 1 from private.schedule_import_secrets x where x.source_id = v_s.id) then
    return jsonb_build_object('status', 'no_secret');
  end if;
  if v_s.lock_run_id is not null and v_s.lock_expires_at > now() then
    return jsonb_build_object('status', 'locked',
                              'retry_after_seconds', greatest(1, ceil(extract(epoch from v_s.lock_expires_at - now())))::integer);
  end if;
  if p_trigger in ('manual', 'file') then
    select max(r.started_at) into v_last from public.schedule_import_runs r
    where r.source_id = v_s.id and r.organization_id = v_s.organization_id and r.trigger in ('manual', 'file')
      and r.started_at > now() - interval '2 minutes';
    if v_last is not null then
      return jsonb_build_object('status', 'rate_limited',
                                'retry_after_seconds',
                                greatest(1, ceil(extract(epoch from v_last + interval '2 minutes' - now())))::integer);
    end if;
  end if;
  if v_s.lock_run_id is not null then
    -- The lock expired: the run that held it never finished.
    v_err := 'The last sync stopped before it finished.';
    update public.schedule_import_runs r set status = 'failed', finished_at = now(), error = v_err
    where r.id = v_s.lock_run_id and r.status = 'running';
    perform private.import_record_failure(v_s.id, v_s.lock_run_id, 'failed', v_err);
  end if;
  -- Old runs go (at most 1,000 at a time; the hourly sync keeps up).
  delete from public.schedule_import_runs r
  where r.id in (select x.id from public.schedule_import_runs x
                 where x.source_id = v_s.id and x.organization_id = v_s.organization_id
                   and x.started_at < now() - interval '90 days' and x.status <> 'running'
                 order by x.started_at limit 1000);

  insert into public.schedule_import_runs (organization_id, location_id, source_id, trigger, started_by_person_id)
  values (v_s.organization_id, v_s.location_id, v_s.id, p_trigger, v_me)
  returning * into v_run;
  update public.schedule_import_sources s
  set lock_run_id = v_run.id, lock_expires_at = now() + make_interval(mins => private.import_lock_minutes()),
      last_attempt_at = now()
  where s.id = v_s.id
  returning * into v_s;

  return jsonb_build_object(
    'status', 'started', 'run_id', v_run.id,
    'config', jsonb_build_object(
      'source_id', v_s.id, 'location_id', v_s.location_id, 'provider', v_s.provider, 'timezone', v_l.timezone,
      'window_past_days', v_s.window_past_days, 'window_future_days', v_s.window_future_days,
      'default_space_id', v_s.default_space_id, 'default_kind', v_s.default_kind,
      'daysmart_company', v_s.daysmart_company,
      'place_rules', coalesce((select jsonb_agg(jsonb_build_object('match_type', r.match_type, 'pattern', r.pattern,
                                                                   'space_id', r.space_id, 'priority', r.priority)
                                                order by r.priority desc, r.match_type, r.pattern)
                               from public.schedule_import_place_rules r
                               join public.spaces sp on sp.id = r.space_id and sp.organization_id = r.organization_id
                               where r.source_id = v_s.id and sp.archived_at is null), '[]'::jsonb),
      'kind_rules', coalesce((select jsonb_agg(jsonb_build_object('match_type', r.match_type, 'pattern', r.pattern,
                                                                  'kind', r.kind, 'priority', r.priority)
                                               order by r.priority desc, r.match_type, r.pattern)
                              from public.schedule_import_kind_rules r where r.source_id = v_s.id), '[]'::jsonb)));
end;
$$;

-- ===========================================================================
-- The sync (service role only; each refuses a JWT with a sub)
-- ===========================================================================

-- The source's link ({feed_url}) or DaySmart key ({api_key, api_secret}), only while p_run_id is
-- running and holds the source's lock. Otherwise 55000. Never logged, never stored elsewhere.
create function public.import_run_secret(p_run_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_run public.schedule_import_runs%rowtype;
  v_x private.schedule_import_secrets%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_run from public.schedule_import_runs r where r.id = p_run_id;
  if not found or v_run.status <> 'running' or not exists (
       select 1 from public.schedule_import_sources s
       where s.id = v_run.source_id and s.lock_run_id = v_run.id and s.lock_expires_at > now() and s.status = 'active') then
    raise exception 'this import run is not running' using errcode = 'object_not_in_prerequisite_state';
  end if;
  select * into v_x from private.schedule_import_secrets x where x.source_id = v_run.source_id;
  if not found then
    raise exception 'this source has no link or key' using errcode = 'object_not_in_prerequisite_state';
  end if;
  if v_x.provider = 'ical_feed' then
    return jsonb_build_object('feed_url', v_x.feed_url);
  end if;
  return jsonb_build_object('api_key', v_x.api_key, 'api_secret', v_x.api_secret);
end;
$$;

-- Apply what the app read for a running run, in this one transaction, holding the location's apply
-- lock. p_events: a jsonb array of at most 5,000 objects
--   {uid, occurrence_start, start_at, end_at, title, place, space_id, kind}
-- (times as ISO 8601 text; the app has already mapped the place to space_id and the title to kind).
-- An event that fails a check (uid 1 to 500 characters; times; end after start, at most 24 hours;
-- start inside [p_window_start, p_window_end); space_id the default space or a place rule space of
-- this source; kind a booking kind or null = the source's default; the same key twice) is skipped and
-- counted, never raised. A title is trimmed and cut to 200 characters (empty = "Imported booking"); a
-- place is cut to 200 (empty = none). Events past the 5,000th are skipped and the read counts as
-- incomplete.
--   new key: an imported confirmed booking; same key with the same space, times, title and place:
--   nothing is written; changed: updated (the kind stays as first imported); a key an earlier sync
--   removed that comes back: confirmed again. Holds as for any booking; a clash keeps the booking
--   with import_clash and no active holds (and is tried again by the next sync).
--   Removals, only when p_complete: bookings of this source starting inside the window and in the
--   future that this run did not see and whose uid is not in p_unreadable_uids are cancelled. A
--   complete read with no usable event that would cancel any booking, or one that would cancel more
--   than half and more than 20 of the source's upcoming bookings, is refused (status refused, nothing
--   written) unless the source's waiver (confirm_import_removal, still valid) covers that many; the
--   waiver is then used up.
--   Events (imported: true) only for bookings that end in the future.
-- p_skipped: events the app could not use (counted with this function's own); p_unmatched_places:
-- [{name, count}] (the first 50 valid kept); p_warnings: the first 20, each cut to 200 characters.
-- Returns {status ('ok' | 'refused' | 'failed'), run_id, events_seen, inserted, updated, removed,
-- skipped, clashes, refused_removals, error}. A run that already finished returns its stored answer.
create function public.apply_import_run(
  p_run_id uuid, p_events jsonb, p_window_start timestamptz, p_window_end timestamptz, p_complete boolean,
  p_unreadable_uids text[] default '{}', p_skipped integer default 0, p_unmatched_places jsonb default '[]'::jsonb,
  p_warnings text[] default '{}')
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_run public.schedule_import_runs%rowtype;
  v_s public.schedule_import_sources%rowtype;
  v_now timestamptz := now();
  v_spaces uuid[];
  v_kinds text[] := private.booking_kinds();
  v_complete boolean := coalesce(p_complete, false);
  v_unreadable text[] := coalesce(p_unreadable_uids, '{}');
  v_total integer;
  v_skipped integer;
  v_ins integer := 0;
  v_upd integer := 0;
  v_rem integer := 0;
  v_clashes integer := 0;
  v_accepted integer := 0;
  v_seen uuid[] := '{}';
  v_e jsonb;
  v_uid text;
  v_occ timestamptz;
  v_start timestamptz;
  v_end timestamptz;
  v_title text;
  v_place text;
  v_space uuid;
  v_kind text;
  v_old public.bookings%rowtype;
  v_b public.bookings%rowtype;
  v_moved boolean;
  v_revived boolean;
  v_placed boolean;
  v_ev uuid;
  v_upcoming bigint;
  v_cand uuid[];
  v_cand_n integer;
  v_waiver_used boolean := false;
  v_refusal text;
  v_prev text;
  v_unmatched jsonb;
  v_warnings text[];
begin
  perform private.assert_service_caller();
  select * into v_run from public.schedule_import_runs r where r.id = p_run_id for update;
  if not found then
    raise exception 'unknown import run' using errcode = 'invalid_parameter_value';
  end if;
  if v_run.status <> 'running' then
    return private.import_run_result(v_run);
  end if;
  select * into v_s from public.schedule_import_sources s where s.id = v_run.source_id for update;
  if v_s.lock_run_id is distinct from v_run.id then
    raise exception 'this import run no longer holds the lock' using errcode = 'object_not_in_prerequisite_state';
  end if;
  if p_window_start is null or p_window_end is null or not isfinite(p_window_start) or not isfinite(p_window_end)
     or p_window_end <= p_window_start or p_window_end - p_window_start > interval '440 days' then
    raise exception 'invalid window' using errcode = 'invalid_parameter_value';
  end if;
  if p_events is null or jsonb_typeof(p_events) <> 'array' then
    raise exception 'events must be a list' using errcode = 'invalid_parameter_value';
  end if;

  -- What the app sent alongside, kept within the table's limits.
  v_unmatched := coalesce((
    select jsonb_agg(jsonb_build_object('name', left(btrim(e ->> 'name'), 200), 'count', (e ->> 'count')::integer) order by i)
    from (select e, i from jsonb_array_elements(case when jsonb_typeof(p_unmatched_places) = 'array' then p_unmatched_places
                                                    else '[]'::jsonb end) with ordinality x (e, i)
          where jsonb_typeof(e) = 'object' and jsonb_typeof(e -> 'name') = 'string' and btrim(e ->> 'name') <> ''
            and jsonb_typeof(e -> 'count') = 'number' and (e ->> 'count') ~ '^[1-9][0-9]{0,8}$'
          order by i limit 50) q), '[]'::jsonb);
  v_warnings := coalesce((
    select array_agg(w order by i) from (
      select left(btrim(regexp_replace(w, '[[:cntrl:]]+', ' ', 'g')), 200) as w, i
      from unnest(coalesce(p_warnings, '{}')) with ordinality x (w, i)
      where w is not null and btrim(regexp_replace(w, '[[:cntrl:]]+', ' ', 'g')) <> ''
      order by i limit 20) q
    where w <> ''), '{}');
  v_total := jsonb_array_length(p_events);
  v_skipped := least(greatest(coalesce(p_skipped, 0), 0), 1000000);
  if v_total > private.max_import_events() then
    v_complete := false;
    v_skipped := v_skipped + (v_total - private.max_import_events());
    if cardinality(v_warnings) < 20 then
      v_warnings := v_warnings || 'Only the first 5,000 events were read.'::text;
    end if;
  end if;
  if cardinality(v_unreadable) > 5000 then
    v_complete := false;
  end if;

  if v_s.status <> 'active' then
    -- Paused or archived while it ran: nothing is applied, and it is not a failure of the source.
    update public.schedule_import_runs r
    set status = 'failed', finished_at = v_now, events_seen = v_total, skipped = v_skipped,
        error = 'The source was paused or archived during the sync.', warnings = v_warnings, unmatched_places = v_unmatched
    where r.id = v_run.id
    returning * into v_run;
    update public.schedule_import_sources s set lock_run_id = null, lock_expires_at = null
    where s.id = v_s.id and s.lock_run_id = v_run.id;
    return private.import_run_result(v_run);
  end if;

  -- One apply per location at a time.
  perform pg_advisory_xact_lock(hashtextextended('schedule_imports:apply:' || v_s.location_id::text, 0));
  v_spaces := private.import_source_spaces(v_s.id);
  select count(*) into v_upcoming from public.bookings b
  where b.import_source_id = v_s.id and b.organization_id = v_s.organization_id and b.status = 'confirmed'
    and b.start_at > v_now;

  v_prev := private.open_import_lock();
  begin
    -- At most 5,000 events.
    for v_e in
      select x.e from jsonb_array_elements(p_events) with ordinality x (e, i)
      where x.i <= private.max_import_events() order by x.i
    loop
      if jsonb_typeof(v_e) <> 'object' then
        v_skipped := v_skipped + 1;
        continue;
      end if;
      v_uid := case when jsonb_typeof(v_e -> 'uid') = 'string' then v_e ->> 'uid' end;
      v_occ := private.try_timestamptz(case when jsonb_typeof(v_e -> 'occurrence_start') = 'string' then v_e ->> 'occurrence_start' end);
      v_start := private.try_timestamptz(case when jsonb_typeof(v_e -> 'start_at') = 'string' then v_e ->> 'start_at' end);
      v_end := private.try_timestamptz(case when jsonb_typeof(v_e -> 'end_at') = 'string' then v_e ->> 'end_at' end);
      v_title := case when jsonb_typeof(v_e -> 'title') = 'string' then v_e ->> 'title' end;
      v_place := case when jsonb_typeof(v_e -> 'place') = 'string' then v_e ->> 'place' end;
      v_space := case when jsonb_typeof(v_e -> 'space_id') = 'string'
                           and (v_e ->> 'space_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                      then (v_e ->> 'space_id')::uuid end;
      v_kind := case when jsonb_typeof(v_e -> 'kind') = 'string' then v_e ->> 'kind'
                     when coalesce(jsonb_typeof(v_e -> 'kind'), 'null') = 'null' then v_s.default_kind end;
      v_title := btrim(left(btrim(regexp_replace(coalesce(v_title, ''), '[[:cntrl:]]+', ' ', 'g')), 200));
      if v_title = '' then
        v_title := 'Imported booking';
      end if;
      v_place := nullif(btrim(left(btrim(regexp_replace(coalesce(v_place, ''), '[[:cntrl:]]+', ' ', 'g')), 200)), '');
      if v_uid is null or char_length(v_uid) not between 1 and 500
         or v_occ is null or v_start is null or v_end is null
         or v_end <= v_start or v_end - v_start > interval '24 hours'
         or v_start < p_window_start or v_start >= p_window_end
         or v_space is null or not (v_space = any (v_spaces))
         or v_kind is null or not (v_kind = any (v_kinds)) then
        v_skipped := v_skipped + 1;
        continue;
      end if;

      select * into v_old from public.bookings b
      where b.import_source_id = v_s.id and b.import_uid = v_uid and b.import_occurrence_start = v_occ
      for update;
      if found and v_old.id = any (v_seen) then
        -- The same key twice in one read.
        v_skipped := v_skipped + 1;
        continue;
      end if;
      v_accepted := v_accepted + 1;

      if not found then
        insert into public.bookings (organization_id, location_id, space_id, title, kind, start_at, end_at, status,
                                     source, import_source_id, import_uid, import_occurrence_start, import_place)
        values (v_s.organization_id, v_s.location_id, v_space, v_title, v_kind, v_start, v_end, 'confirmed',
                'imported', v_s.id, v_uid, v_occ, v_place)
        returning * into v_b;
        v_seen := v_seen || v_b.id;
        v_placed := private.place_import_holds(v_b);
        if not v_placed then
          update public.bookings b set import_clash = true where b.id = v_b.id returning * into v_b;
          v_clashes := v_clashes + 1;
        end if;
        if v_b.end_at > v_now then
          v_ev := private.emit_booking_event('booking.confirmed', v_b, jsonb_build_object('imported', true));
          update public.bookings b set confirmed_event_id = v_ev where b.id = v_b.id;
        end if;
        v_ins := v_ins + 1;
        continue;
      end if;

      v_seen := v_seen || v_old.id;
      if v_old.status = 'confirmed'
         and (v_old.space_id, v_old.start_at, v_old.end_at, v_old.title, v_old.import_place)
             is not distinct from (v_space, v_start, v_end, v_title, v_place) then
        -- Nothing changed: nothing is written, unless a clash has cleared since.
        if v_old.import_clash then
          if private.place_import_holds(v_old) then
            update public.bookings b set import_clash = false where b.id = v_old.id;
            v_upd := v_upd + 1;
          else
            v_clashes := v_clashes + 1;
          end if;
        end if;
        continue;
      end if;

      v_moved := (v_old.space_id, v_old.start_at, v_old.end_at) is distinct from (v_space, v_start, v_end);
      v_revived := v_old.status = 'cancelled';
      update public.bookings b
      set space_id = v_space, start_at = v_start, end_at = v_end, title = v_title, import_place = v_place,
          status = 'confirmed', cancelled_at = null, cancelled_by_person_id = null
      where b.id = v_old.id
      returning * into v_b;
      if v_moved or v_revived or v_old.import_clash then
        -- As update_booking: both spaces' locks in uuid order, then the holds again.
        perform private.lock_spaces(array[v_old.space_id, v_b.space_id]);
        delete from public.booking_space_holds h where h.booking_id = v_b.id;
        v_placed := private.place_import_holds(v_b);
        if v_placed is distinct from not v_b.import_clash then
          update public.bookings b set import_clash = not v_placed where b.id = v_b.id returning * into v_b;
        end if;
        if not v_placed then
          v_clashes := v_clashes + 1;
        end if;
      end if;
      if v_b.end_at > v_now then
        if v_revived or v_b.confirmed_event_id is null then
          v_ev := private.emit_booking_event('booking.confirmed', v_b, jsonb_build_object('imported', true));
          update public.bookings b set confirmed_event_id = v_ev where b.id = v_b.id;
        elsif v_moved then
          perform private.emit_booking_event('booking.rescheduled', v_b,
            jsonb_build_object('previous_space_id', v_old.space_id, 'previous_start_at', v_old.start_at,
                               'previous_end_at', v_old.end_at, 'imported', true));
        end if;
      end if;
      v_upd := v_upd + 1;
    end loop;

    -- Removals: only after a complete read.
    if v_complete then
      select coalesce(array_agg(b.id order by b.start_at, b.id), '{}') into v_cand
      from public.bookings b
      where b.import_source_id = v_s.id and b.organization_id = v_s.organization_id and b.status = 'confirmed'
        and b.start_at >= p_window_start and b.start_at < p_window_end and b.start_at > v_now
        and b.id <> all (v_seen) and b.import_uid <> all (v_unreadable);
      v_cand_n := cardinality(v_cand);
      if v_cand_n > 0 and (v_accepted = 0 or (v_cand_n > 20 and v_cand_n * 2 > v_upcoming)) then
        if v_s.removal_waiver_max >= v_cand_n and v_s.removal_waiver_expires_at > v_now then
          v_waiver_used := true;
        else
          v_refusal := case
            when v_accepted = 0 then
              format('The schedule came back empty, so its %s upcoming %s were kept. If they really are gone, confirm the removal.',
                     v_cand_n, case when v_cand_n = 1 then 'booking' else 'bookings' end)
            else
              format('This sync would remove %s of %s upcoming bookings, so nothing was changed. If that is right, confirm the removal.',
                     v_cand_n, v_upcoming) end;
          raise exception 'removal refused' using errcode = 'RR002';
        end if;
      end if;
      for v_b in select * from public.bookings b where b.id = any (v_cand) order by b.start_at, b.id for update loop
        if private.cancel_imported_booking(v_b, null) then
          v_rem := v_rem + 1;
        end if;
      end loop;
    end if;
  exception when sqlstate 'RR002' then
    -- Everything written in this block (bookings, holds, events) is rolled back.
    v_ins := 0;
    v_upd := 0;
    v_rem := 0;
    v_clashes := 0;
  end;
  perform private.close_import_lock(v_prev);

  if v_refusal is not null then
    update public.schedule_import_runs r
    set status = 'refused', finished_at = now(), events_seen = v_total, skipped = v_skipped, inserted = 0, updated = 0,
        removed = 0, clashes = 0, refused_removals = v_cand_n, error = v_refusal, warnings = v_warnings,
        unmatched_places = v_unmatched
    where r.id = v_run.id
    returning * into v_run;
    perform private.import_record_failure(v_s.id, v_run.id, 'refused', v_refusal);
    return private.import_run_result(v_run);
  end if;

  update public.schedule_import_runs r
  set status = 'ok', finished_at = now(), events_seen = v_total, inserted = v_ins, updated = v_upd, removed = v_rem,
      skipped = v_skipped, clashes = v_clashes, warnings = v_warnings, unmatched_places = v_unmatched
  where r.id = v_run.id
  returning * into v_run;
  update public.schedule_import_sources s
  set last_synced_at = now(), last_status = 'ok', last_error = null, consecutive_failures = 0, alerted_at = null,
      lock_run_id = null, lock_expires_at = null,
      removal_waiver_max = case when v_waiver_used then null else s.removal_waiver_max end,
      removal_waiver_person_id = case when v_waiver_used then null else s.removal_waiver_person_id end,
      removal_waiver_expires_at = case when v_waiver_used then null else s.removal_waiver_expires_at end
  where s.id = v_s.id;
  return private.import_run_result(v_run);
end;
$$;

-- A run that could not be read or applied: the run is failed with p_error (made plain: no link, at
-- most 300 characters), the source records the failure (alerting once per episode) and its lock is
-- released. A run that already finished is left as it is.
create function public.fail_import_run(p_run_id uuid, p_error text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_run public.schedule_import_runs%rowtype;
  v_err text := private.import_plain_error(p_error);
begin
  perform private.assert_service_caller();
  select * into v_run from public.schedule_import_runs r where r.id = p_run_id for update;
  if not found then
    raise exception 'unknown import run' using errcode = 'invalid_parameter_value';
  end if;
  if v_run.status <> 'running' then
    return;
  end if;
  perform 1 from public.schedule_import_sources s where s.id = v_run.source_id for update;
  update public.schedule_import_runs r set status = 'failed', finished_at = now(), error = v_err where r.id = v_run.id;
  perform private.import_record_failure(v_run.source_id, v_run.id, 'failed', v_err);
end;
$$;

-- The sources the hourly job should sync now (at most p_limit, 1 to 100): active feed and DaySmart
-- sources with a link or key, at a location that is not archived and has facility_schedule on, not
-- locked, not tried in the last 55 minutes (after 5 failures in a row: not in the last 6 hours).
-- Longest waiting first.
create function public.import_sources_due(p_limit integer default 20)
returns setof uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  return query
  select s.id
  from public.schedule_import_sources s
  join public.locations l on l.id = s.location_id and l.organization_id = s.organization_id
  where s.status = 'active' and s.provider in ('ical_feed', 'daysmart') and l.archived_at is null
    and exists (select 1 from private.schedule_import_secrets x where x.source_id = s.id)
    and (s.lock_run_id is null or s.lock_expires_at <= now())
    and (s.last_attempt_at is null
         or s.last_attempt_at <= now() - case when s.consecutive_failures >= 5 then interval '6 hours'
                                              else interval '55 minutes' end)
    and private.module_enabled_at(s.location_id, 'facility_schedule')
  order by s.last_attempt_at nulls first, s.id
  limit p_limit;
end;
$$;

-- ===========================================================================
-- The banner: import_schedule_status (facility_schedule viewers)
-- ===========================================================================

-- Per non-archived source of a location: its name, kind of source, status, last successful sync,
-- last status and whether it is stale (a feed or DaySmart source with no success in the last 6
-- hours). Never the link, the error or a count. facility_schedule >= view at the location.
create function public.import_schedule_status(p_location_id uuid)
returns table (source_id uuid, name text, provider text, status text, last_synced_at timestamptz, last_status text,
               stale boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'view') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return query
  select s.id, s.name, s.provider, s.status, s.last_synced_at, s.last_status,
         private.import_source_stale(s.provider, s.last_synced_at)
  from public.schedule_import_sources s
  where s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.status <> 'archived'
  order by s.name, s.id;
end;
$$;

revoke all on function
  public.save_import_source(uuid, uuid, text, text, uuid, text, integer, integer, text),
  public.set_import_source_secret(uuid, text, text, text),
  public.set_import_source_status(uuid, text),
  public.save_import_place_rule(uuid, uuid, text, text, uuid, integer),
  public.delete_import_place_rule(uuid),
  public.save_import_kind_rule(uuid, uuid, text, text, text, integer),
  public.delete_import_kind_rule(uuid),
  public.confirm_import_removal(uuid, integer),
  public.start_import_run(uuid, text),
  public.import_schedule_status(uuid)
from public, anon, authenticated;
grant execute on function
  public.save_import_source(uuid, uuid, text, text, uuid, text, integer, integer, text),
  public.set_import_source_secret(uuid, text, text, text),
  public.set_import_source_status(uuid, text),
  public.save_import_place_rule(uuid, uuid, text, text, uuid, integer),
  public.delete_import_place_rule(uuid),
  public.save_import_kind_rule(uuid, uuid, text, text, text, integer),
  public.delete_import_kind_rule(uuid),
  public.confirm_import_removal(uuid, integer),
  public.start_import_run(uuid, text),
  public.import_schedule_status(uuid)
to authenticated, service_role;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a sub)
-- ===========================================================================

-- What a schedule_import.failed event is about (same organization as the event): the location's
-- name and the source's name, for the title "Schedule import needs attention (<location>)". Never
-- the link, the error or a count.
create function public.worker_import_alert_for_event(p_event_id uuid)
returns table (source_id uuid, organization_id uuid, location_id uuid, location_name text, source_name text,
               last_status text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select s.id, s.organization_id, s.location_id, l.name, s.name, s.last_status
  from public.outbox_events e
  join public.schedule_import_sources s on s.id = e.entity_id and s.organization_id = e.organization_id
  join public.locations l on l.id = s.location_id and l.organization_id = s.organization_id
  where e.id = p_event_id and e.type = 'schedule_import.failed' and e.entity_table = 'schedule_import_sources';
end;
$$;

-- Who to tell about a schedule_import.failed event (one row per person, reason 'facility_admin'): the
-- facility_schedule admins of the location (active, non-archived members), while the source is not
-- archived and still failing (its last status failed or refused).
create function public.worker_import_alert_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_s public.schedule_import_sources%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.type <> 'schedule_import.failed' or v_ev.entity_table <> 'schedule_import_sources' then
    return;
  end if;
  select * into v_s from public.schedule_import_sources s
  where s.id = v_ev.entity_id and s.organization_id = v_ev.organization_id;
  if not found or v_s.status = 'archived' or v_s.last_status is null or v_s.last_status not in ('failed', 'refused') then
    return;
  end if;
  return query
  select x, 'facility_admin'::text
  from private.staffing_location_people(v_s.organization_id, v_s.location_id, 'facility_schedule', 'admin') x
  order by x;
end;
$$;

revoke all on function
  public.import_run_secret(uuid),
  public.apply_import_run(uuid, jsonb, timestamptz, timestamptz, boolean, text[], integer, jsonb, text[]),
  public.fail_import_run(uuid, text),
  public.import_sources_due(integer),
  public.worker_import_alert_for_event(uuid),
  public.worker_import_alert_recipients(uuid)
from public, anon, authenticated;
grant execute on function
  public.import_run_secret(uuid),
  public.apply_import_run(uuid, jsonb, timestamptz, timestamptz, boolean, text[], integer, jsonb, text[]),
  public.fail_import_run(uuid, text),
  public.import_sources_due(integer),
  public.worker_import_alert_for_event(uuid),
  public.worker_import_alert_recipients(uuid)
to service_role;

-- ===========================================================================
-- Admin home: admin_attention gains import_sources_failing (a new column, so drop and create)
-- ===========================================================================
-- Same as 20261213000100 (every count, null rule, refusal and column order unchanged), plus, at the end:
--   import_sources_failing   facility_schedule = admin: non-archived sources at the location whose last
--                            status is failed or refused, or that are stale
drop function public.admin_attention(uuid);
create function public.admin_attention(p_location_id uuid)
returns table (
  overdue_tasks bigint, uncovered_shifts_48h bigint, missed_checklists_today bigint, open_checklists_now bigint,
  incidents_waiting bigint, accidents_waiting bigint, pending_time_off bigint, pending_swaps_and_claims bigint,
  handoffs_unread_by_me bigint, over_capacity_today bigint, coverage_gaps_48h bigint, open_urgent_requests bigint,
  overdue_work_orders bigint, no_shows_today bigint, open_punches_over_16h bigint, import_sources_failing bigint)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_org uuid;
  v_me uuid;
  v_day_start timestamptz;
  v_day_end timestamptz;
  v_now timestamptz := now();
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'locations_spaces', 'none') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_org := v_l.organization_id;
  v_me := public.current_person_id(v_org);
  if v_me is not null and v_me not in (select private.my_person_ids()) then
    v_me := null;
  end if;
  v_day_start := date_trunc('day', v_now at time zone v_l.timezone) at time zone v_l.timezone;
  v_day_end := (date_trunc('day', v_now at time zone v_l.timezone) + interval '1 day') at time zone v_l.timezone;

  return query select
    case when public.has_permission(v_org, v_l.id, 'tasks', 'admin') then
      (select count(*) from public.tasks t
       where t.organization_id = v_org and t.location_id = v_l.id and t.status in ('open', 'in_progress')
         and t.due_at < v_now) end,
    case when public.has_permission(v_org, v_l.id, 'staff_schedule', 'edit') then
      (select count(*) from public.shifts s
       join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
       where s.organization_id = v_org and s.location_id = v_l.id and s.starts_at > v_now
         and s.starts_at <= v_now + interval '48 hours' and s.assigned_person_id is null
         and s.status = 'scheduled' and sc.status = 'published') end,
    case when public.has_permission(v_org, v_l.id, 'checklists', 'admin') then
      (select count(*) from public.checklist_runs r
       where r.organization_id = v_org and r.location_id = v_l.id and r.due_at >= v_day_start and r.due_at < v_day_end
         and r.status = 'missed') end,
    case when public.has_permission(v_org, v_l.id, 'checklists', 'admin') then
      (select count(*) from public.checklist_runs r
       where r.organization_id = v_org and r.location_id = v_l.id
         and r.due_at >= v_now - make_interval(mins => private.checklist_late_minutes())
         and r.due_at <= v_now + interval '1440 minutes'
         and r.opens_at <= v_now and r.status = 'open') end,
    case when public.has_permission(v_org, v_l.id, 'incidents', 'admin') then
      (select count(*) from public.incidents i
       where i.organization_id = v_org and i.location_id = v_l.id and i.kind = 'incident' and i.status = 'submitted') end,
    case when public.has_permission(v_org, v_l.id, 'accidents', 'admin') then
      (select count(*) from public.incidents i
       where i.organization_id = v_org and i.location_id = v_l.id and i.kind = 'accident' and i.status = 'submitted') end,
    case when public.has_permission(v_org, v_l.id, 'availability_time_off', 'admin') then
      (select count(*) from public.time_off_requests r
       where r.organization_id = v_org and r.status = 'pending' and r.person_id is distinct from v_me
         and exists (select 1 from public.role_assignments ra
                     where ra.organization_id = v_org and ra.person_id = r.person_id and ra.location_id = v_l.id)) end,
    case when public.has_permission(v_org, v_l.id, 'shift_swaps', 'admin') then
      (select count(*) from public.shift_swaps w
       where w.location_id = v_l.id and w.organization_id = v_org and w.status in ('requested', 'accepted')
         and ((w.kind = 'drop' and w.status = 'requested') or (w.kind = 'swap' and w.status = 'accepted')))
      + (select count(*) from public.shift_claims c
         where c.location_id = v_l.id and c.organization_id = v_org and c.status = 'requested') end,
    case when v_me is not null and public.has_permission(v_org, v_l.id, 'daily_log', 'view') then
      (select count(*) from public.daily_log_entries e
       where e.organization_id = v_org and e.location_id = v_l.id and e.is_handoff
         and e.created_at > v_now - interval '24 hours' and e.author_person_id <> v_me
         and not exists (select 1 from public.daily_log_reads r where r.entry_id = e.id and r.person_id = v_me)) end,
    case when public.has_permission(v_org, v_l.id, 'headcounts', 'view') then
      (select count(*) from public.headcounts h
       where h.organization_id = v_org and h.location_id = v_l.id and h.counted_at >= v_day_start
         and h.counted_at < v_day_end and h.over_capacity) end,
    case when public.has_permission(v_org, v_l.id, 'facility_schedule', 'admin') then
      (select count(*) from private.location_coverage_gaps(v_org, v_l.id, v_now, v_now + interval '48 hours') g
       where g.start_at > v_now and g.start_at <= v_now + interval '48 hours') end,
    case when public.has_permission(v_org, v_l.id, 'maintenance', 'admin') then
      (select count(*) from public.maintenance_requests r
       where r.organization_id = v_org and r.location_id = v_l.id and r.status = 'new' and r.urgency = 'urgent') end,
    case when public.has_permission(v_org, v_l.id, 'maintenance', 'admin') then
      (select count(*) from public.work_orders w
       where w.organization_id = v_org and w.location_id = v_l.id and w.status in ('open', 'in_progress', 'on_hold')
         and w.due_on < (v_now at time zone v_l.timezone)::date) end,
    case when public.has_permission(v_org, v_l.id, 'time_clock', 'admin') then
      (select count(*) from private.time_clock_rows(v_org, v_l.id, v_day_start, v_day_end, v_now) r
       where r.no_show) end,
    case when public.has_permission(v_org, v_l.id, 'time_clock', 'admin') then
      (select count(*) from public.time_punches p
       where p.organization_id = v_org and p.location_id = v_l.id and p.clock_out_at is null
         and p.clock_in_at < v_now - make_interval(hours => private.time_clock_missed_out_hours())) end,
    case when public.has_permission(v_org, v_l.id, 'facility_schedule', 'admin') then
      (select count(*) from public.schedule_import_sources s
       where s.organization_id = v_org and s.location_id = v_l.id and s.status <> 'archived'
         and (s.last_status in ('failed', 'refused') or private.import_source_stale(s.provider, s.last_synced_at))) end;
end;
$$;
revoke all on function public.admin_attention(uuid) from public, anon, authenticated;
grant execute on function public.admin_attention(uuid) to authenticated, service_role;

-- ===========================================================================
-- Job schedule (20261207000100, ADR-0007): a ninth job for /api/cron/schedule-imports
-- ===========================================================================
create or replace function private.install_job_schedule()
returns text
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_url text;
  v_secret text;
  v_job record;
  v_jobs constant jsonb := jsonb_build_array(
    jsonb_build_object('name', 'rec-reports-drain-outbox',          'schedule', '*/5 * * * *',  'path', '/api/cron/drain-outbox'),
    jsonb_build_object('name', 'rec-reports-deliver-notifications', 'schedule', '1-59/5 * * * *', 'path', '/api/cron/deliver-notifications'),
    jsonb_build_object('name', 'rec-reports-task-overdue',          'schedule', '2-59/15 * * * *', 'path', '/api/cron/task-overdue'),
    jsonb_build_object('name', 'rec-reports-uncovered-shifts',      'schedule', '7-59/15 * * * *', 'path', '/api/cron/uncovered-shifts'),
    jsonb_build_object('name', 'rec-reports-checklists',            'schedule', '4-59/15 * * * *', 'path', '/api/cron/checklists'),
    jsonb_build_object('name', 'rec-reports-coverage',              'schedule', '9-59/15 * * * *', 'path', '/api/cron/coverage'),
    jsonb_build_object('name', 'rec-reports-maintenance',           'schedule', '11 * * * *',      'path', '/api/cron/maintenance'),
    jsonb_build_object('name', 'rec-reports-time-clock',            'schedule', '13-59/15 * * * *', 'path', '/api/cron/time-clock'),
    jsonb_build_object('name', 'rec-reports-schedule-imports',      'schedule', '37 * * * *',      'path', '/api/cron/schedule-imports')
  );
  v_names text[] := array[]::text[];
begin
  if to_regprocedure('cron.schedule(text,text,text)') is null then
    raise exception 'turn on the pg_cron extension first (Database, Extensions)' using errcode = '55000';
  end if;
  if to_regprocedure('net.http_get(text,jsonb,jsonb,integer)') is null then
    raise exception 'turn on the pg_net extension first (Database, Extensions)' using errcode = '55000';
  end if;
  if to_regclass('vault.decrypted_secrets') is null then
    raise exception 'Supabase Vault is not available in this database' using errcode = '55000';
  end if;

  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_url using 'rec_reports_app_url';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_secret using 'rec_reports_cron_secret';

  if v_url is null or v_url !~ '^https://[A-Za-z0-9.-]+$' then
    raise exception 'store the Vault secret rec_reports_app_url as https://<host>, with no path or trailing slash'
      using errcode = '22023';
  end if;
  if v_secret is null or length(v_secret) < 32 then
    raise exception 'store the Vault secret rec_reports_cron_secret (at least 32 characters, same as CRON_SECRET in Vercel)'
      using errcode = '22023';
  end if;

  for v_job in select j->>'name' as name, j->>'schedule' as schedule, j->>'path' as path
               from jsonb_array_elements(v_jobs) j
  loop
    -- Replace a job of the same name, if any.
    execute 'select cron.unschedule(jobid) from cron.job where jobname = $1' using v_job.name;
    execute 'select cron.schedule($1, $2, $3)'
      using v_job.name, v_job.schedule, format(
        $cmd$select net.http_get(
  url := (select decrypted_secret from vault.decrypted_secrets where name = 'rec_reports_app_url' limit 1) || %L,
  headers := jsonb_build_object('Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name = 'rec_reports_cron_secret' limit 1)),
  timeout_milliseconds := 60000)$cmd$, v_job.path);
    v_names := v_names || v_job.name;
  end loop;

  return format('scheduled %s jobs: %s', cardinality(v_names), array_to_string(v_names, ', '));
end;
$$;

comment on function private.install_job_schedule() is
  'ADR-0007: schedules the /api/cron/* routes with Supabase Cron + pg_net. Run once in the SQL Editor; safe to repeat.';

-- Owner only (postgres, as in the SQL Editor). No API role may run it.
revoke all on function private.install_job_schedule() from public, anon, authenticated, service_role;
