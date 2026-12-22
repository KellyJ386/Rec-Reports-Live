-- Phase 11: readings logs and the missed-log watch (module `readings`, domain `readings`;
-- docs/ROADMAP.md Phase 11). Admin-defined readings with safe ranges (pool chemistry, food
-- temperatures), an alert when a reading is out of range, a required "what was done" note, and a
-- warning when a scheduled reading or a checklist is missed, naming who was on duty (admin screen
-- only). Gate: an out-of-range reading alerts once; a missed log is flagged once.
--
-- Built with the Phase 4 and 5 review lessons from the start:
--   * every write is a SECURITY DEFINER RPC (search_path '', in-body checks); tenants get SELECT
--     policies only and service_role gets no SELECT on any table here (the worker calls the
--     functions at the end of this file);
--   * a reading takes server time (now()), or an earlier time the person gives (at most 4 hours
--     back, never later than now); each reading takes a required client submission id: the same
--     person sending it again gets the first reading back and nothing is written;
--   * readings are append-only: a wrong reading is corrected by a new one (corrects_reading_id),
--     like the daily log;
--   * per-person write limits (PT429); the events are capped per location per clock hour, with the
--     per-person pattern of headcounts (20261210000200 L1);
--   * events carry ids and times only, never a value, a note or a name; the "what was done" note is
--     free text: redacted in the audit log, never in an event, a notification or a log;
--   * expected times (a schedule) are fixed local times, or every N minutes between a first and a last
--     time, on chosen weekdays; a time when the place is closed (a closure of the location, the space
--     or its parent, or outside the space's opening hours where it has some) is not expected;
--   * who was on duty is recorded by the sweep (person ids, from the published shifts at the
--     location covering the slot) and shown by name only on the admin screen (missed_logs_day);
--   * every loop and every read is bounded; every level check goes through has_permission /
--     person_effective_level, so a module switched off at a location refuses there, and the sweep
--     ignores what was due before the module was (switched back) on there.
--
--   reading_types            per location (optionally one space): name, unit, safe range (min and/or
--                            max), decimals, an optional schedule of expected times (fixed times of
--                            day, or every N minutes between two times, on chosen weekdays) with a
--                            grace window. draft / active; archived_at. Starters arrive as drafts.
--   readings                 append-only: the value (rounded to the type's decimals), the range it
--                            was checked against (copied), out_of_range, the note (required when out
--                            of range), taken_at, who, the submission id, corrects_reading_id,
--                            events_capped.
--   reading_missed_slots     the sweep's memory: one row per (reading type, expected time) flagged as
--                            missed, with who was on duty and the event (null when a cap held it back).
--   checklist_missed_alerts  the sweep's memory for missed checklist runs (the checklist sweep marks a
--                            run missed but tells nobody; 20261208000200): one row per run, with who
--                            was on duty at its due time and the event.
--   private.missed_log_sweep_state  per location and module (readings, checklists): when the sweep
--                            first visited it with the module on.
--
-- Module (new key `readings`; defaults staff edit / manager admin / admin admin):
--   readings  view: the reading types and readings at the location; edit: record a reading;
--             admin: reading types and starters, the day's readings with names, missed slots with
--             who was on duty, the admin home counts, the alerts.
--
-- Events (schema_version 1; ids and times only; none is a workflow trigger):
--   reading.out_of_range  record_reading, once per reading, when out of range and taken at most 2
--                         hours ago: reading_id, reading_type_id, location_id, anchor_at (taken_at).
--                         At most 20 per location per clock hour; 2 per person per hour, except the
--                         first of a reading type each hour (location cap only). Over a cap:
--                         events_capped, no event.
--   reading.missed        flag_missed_readings, once per (type, slot): missed_slot_id,
--                         reading_type_id, location_id, slot_at, anchor_at. 30 per location per hour.
--   checklist.missed      flag_missed_readings, once per missed run: run_id, location_id, due_at,
--                         anchor_at. 30 per location per hour.

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261214000100, every earlier row kept, Phase 11 rows added.
-- HOT SPOT: every migration replaces this wholesale. This copy carries all 62 rows of 20261224900100
-- (the records re-wire) and the four of 20261225000200 (booking requests), then the "Phase 11
-- (20261225000300)" block: 68 rows.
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
    -- Slice 7c (20261222000300)
    ('document_edit',   60,   600),   -- create_document (a replay is free), update_document, archive_document: 60 per 10 minutes
    ('document_upload', 30,   600),   -- begin_document_version (a replay is free): 30 per 10 minutes
    -- Billing (20261223000100)
    ('billing_config',  120,  600),   -- settings, customers, rate cards, booking and series customers, prices, contracts: 120 per 10 minutes
    ('invoice_edit',    300,  600),   -- make, edit and delete draft invoices and their lines, contract invoice now (a replay is free): 300 per 10 minutes
    ('invoice_issue',   60,   600),   -- issue_invoice, void_invoice: 60 per 10 minutes
    ('payment_record',  60,   600),   -- record_payment, reverse_payment (a replay is free): 60 per 10 minutes
    -- Lane 10 (20261224000100)
    ('schedule_import_admin', 120, 600), -- every schedule import RPC of a person (sources, links, rules, waivers, start_import_run): 120 per 10 minutes
    -- Phase 8 booking requests and waitlist (20261225000200)
    ('booking_request', 20,   3600),  -- request_booking (a replay is free): 20 per hour (below the location cap of 30)
    ('booking_request_decide', 120, 600),   -- approve_booking_request, decline_booking_request: 120 per 10 minutes
    ('booking_request_withdraw', 30, 3600), -- withdraw_booking_request: 30 per hour
    ('booking_waitlist', 30,  3600),  -- join_booking_waitlist (a replay is free), leave_booking_waitlist: 30 per hour
    -- Phase 11 (20261225000300)
    ('readings_config', 120,  600),   -- save / status / archive reading types, apply starters: 120 per 10 minutes
    ('reading_record',  60,   600)    -- record_reading (a replay is free): 60 per 10 minutes
$$;

-- Reading types per location (not archived).
create function private.max_reading_types_per_location()
returns integer language sql immutable set search_path = '' as $$ select 100 $$;
-- A reading may be dated at most this far back (and never later than now).
create function private.reading_back_window()
returns interval language sql immutable set search_path = '' as $$ select interval '4 hours' $$;
-- Only a reading taken at most this long ago raises an out-of-range alert (a late entry is not an alert).
create function private.reading_alert_window()
returns interval language sql immutable set search_path = '' as $$ select interval '2 hours' $$;
-- reading.out_of_range: at most this many per location per clock hour, and per person per hour.
create function private.max_out_of_range_per_location_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 20 $$;
create function private.max_out_of_range_per_person_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 2 $$;
-- reading.missed and checklist.missed: at most this many per location per clock hour (each type its own count).
create function private.max_missed_log_events_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 30 $$;
-- The sweep looks back this far (older slots and runs are never reported).
create function private.missed_log_lookback()
returns interval language sql immutable set search_path = '' as $$ select interval '24 hours' $$;
-- At most this many people recorded as on duty for one missed slot or run.
create function private.max_on_duty_people()
returns integer language sql immutable set search_path = '' as $$ select 50 $$;
-- At most this many rows from readings_day and missed_logs_day.
create function private.max_readings_rows()
returns integer language sql immutable set search_path = '' as $$ select 5000 $$;
-- Starter reading types (docs/DATA_MODEL.md "Phase 11 schema" gives the ranges and their sources).
create function private.starter_reading_keys()
returns text[] language sql immutable set search_path = ''
as $$ select array['pool_free_chlorine', 'pool_combined_chlorine', 'pool_ph', 'pool_total_alkalinity',
                   'pool_water_temperature', 'food_cooler', 'food_freezer', 'food_hot_holding'] $$;
-- ISO weekdays (1 Monday .. 7 Sunday): 1 to 7 distinct days, or null.
create function private.valid_iso_days(p_days integer[])
returns boolean language sql immutable set search_path = ''
as $$
  select p_days is null
      or (cardinality(p_days) between 1 and 7
          and array_position(p_days, null) is null
          and p_days <@ array[1, 2, 3, 4, 5, 6, 7]
          and cardinality(p_days) = (select count(distinct d) from unnest(p_days) d))
$$;

revoke all on function
  private.max_reading_types_per_location(),
  private.reading_back_window(),
  private.reading_alert_window(),
  private.max_out_of_range_per_location_per_hour(),
  private.max_out_of_range_per_person_per_hour(),
  private.max_missed_log_events_per_hour(),
  private.missed_log_lookback(),
  private.max_on_duty_people(),
  private.max_readings_rows(),
  private.starter_reading_keys(),
  private.valid_iso_days(integer[])
from public, anon, authenticated;

-- ===========================================================================
-- The module and its seeded defaults
-- ===========================================================================
insert into public.modules (key, name, sort_order) values ('readings', 'Readings', 175);

-- System roles: super_admin and admin admin (as for every module), manager admin, staff edit.
insert into public.role_default_permissions (role_id, module_key, level)
select r.id, 'readings', v.level::public.permission_level
from public.roles r
join (values ('super_admin', 'admin'), ('admin', 'admin'), ('manager', 'admin'), ('staff', 'edit')) v (role_key, level)
  on v.role_key = r.key
where r.organization_id is null;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- reading_types --------------------------------------------------------------------------
create table public.reading_types (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  space_id uuid,                            -- optional: the space it is taken at (immutable)
  name text not null check (char_length(name) between 1 and 100 and name = btrim(name)),
  unit text check (unit is null or (char_length(unit) between 1 and 20 and unit = btrim(unit))),
  min_value numeric check (min_value is null or (min_value > -1000000 and min_value < 1000000)),
  max_value numeric check (max_value is null or (max_value > -1000000 and max_value < 1000000)),
  decimals integer not null default 1 check (decimals between 0 and 3),
  schedule_kind text not null default 'none' check (schedule_kind in ('none', 'times', 'every')),
  times time[],                             -- 'times': 1 to 24 distinct local times of day
  every_minutes integer check (every_minutes is null or every_minutes between 15 and 720),
  window_start time,                        -- 'every': the first expected time of the day
  window_end time,                          -- 'every': no expected time after this
  days_of_week integer[],                   -- ISO 1 (Monday) .. 7 (Sunday); required with a schedule
  grace_minutes integer not null default 30 check (grace_minutes between 5 and 240),
  status text not null default 'active' check (status in ('draft', 'active')),
  starter_key text,
  scheduled_since timestamptz,              -- the sweep reports no slot before this (set on activation and schedule changes)
  created_by_person_id uuid,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  constraint reading_types_range check (min_value is null or max_value is null or min_value <= max_value),
  constraint reading_types_times check (private.valid_count_times(times)),
  constraint reading_types_days check (private.valid_iso_days(days_of_week)),
  constraint reading_types_schedule check (
    (schedule_kind = 'none' and times is null and every_minutes is null and window_start is null and window_end is null
       and days_of_week is null)
    or (schedule_kind = 'times' and times is not null and every_minutes is null and window_start is null
        and window_end is null and days_of_week is not null)
    or (schedule_kind = 'every' and times is null and every_minutes is not null and window_start is not null
        and window_end is not null and window_start < window_end and days_of_week is not null)),
  constraint reading_types_starter_key check (starter_key is null or starter_key = any (private.starter_reading_keys())),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create unique index reading_types_active_name_key on public.reading_types (location_id, lower(name))
  where archived_at is null;
create unique index reading_types_starter_key_idx on public.reading_types (location_id, starter_key)
  where starter_key is not null;
create index reading_types_location_idx on public.reading_types (organization_id, location_id);
create index reading_types_space_idx on public.reading_types (space_id, organization_id, location_id)
  where space_id is not null;
create index reading_types_created_by_idx on public.reading_types (created_by_person_id, organization_id)
  where created_by_person_id is not null;

-- readings -------------------------------------------------------------------------------
-- Append-only. A wrong reading is corrected by a new one (corrects_reading_id).
create table public.readings (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  reading_type_id uuid not null,
  value numeric not null check (value > -1000000 and value < 1000000),
  unit text check (unit is null or char_length(unit) between 1 and 20),   -- the type's unit then
  min_value numeric,                        -- the type's safe range then
  max_value numeric,
  out_of_range boolean not null,
  action_note text check (action_note is null or (char_length(action_note) between 1 and 500 and action_note = btrim(action_note))),
  taken_at timestamptz not null,
  taken_by_person_id uuid not null,
  client_submission_id uuid not null,
  corrects_reading_id uuid,                 -- an earlier reading of the same type it corrects (the original stays)
  events_capped boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (taken_by_person_id, client_submission_id),
  constraint readings_out_of_range check (
    out_of_range = ((min_value is not null and value < min_value) or (max_value is not null and value > max_value))),
  constraint readings_note_when_out check (not out_of_range or action_note is not null),
  constraint readings_capped_only_out check (not events_capped or out_of_range),
  constraint readings_taken_at_window check (
    taken_at <= created_at + interval '1 minute' and taken_at >= created_at - interval '4 hours'),
  constraint readings_not_self check (corrects_reading_id is null or corrects_reading_id <> id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (reading_type_id, organization_id, location_id)
    references public.reading_types (id, organization_id, location_id),
  foreign key (corrects_reading_id, organization_id, location_id)
    references public.readings (id, organization_id, location_id),
  foreign key (taken_by_person_id, organization_id) references public.people (id, organization_id)
);
create index readings_location_idx on public.readings (organization_id, location_id, taken_at);
create index readings_type_idx on public.readings (reading_type_id, organization_id, location_id, taken_at);
create index readings_taken_by_idx on public.readings (taken_by_person_id, organization_id);
create index readings_corrects_idx on public.readings (corrects_reading_id, organization_id, location_id)
  where corrects_reading_id is not null;

-- reading_missed_slots -------------------------------------------------------------------
-- The sweep's memory: reading.missed once per (type, expected time).
create table public.reading_missed_slots (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  reading_type_id uuid not null,
  slot_at timestamptz not null,
  on_duty_person_ids uuid[] not null default '{}' check (cardinality(on_duty_person_ids) <= 50),
  event_id uuid,                            -- the reading.missed event (null: held back by the hourly cap; not a reference)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (reading_type_id, slot_at),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (reading_type_id, organization_id, location_id)
    references public.reading_types (id, organization_id, location_id)
);
create index reading_missed_slots_type_idx on public.reading_missed_slots (reading_type_id, organization_id, location_id);
create index reading_missed_slots_location_idx on public.reading_missed_slots (organization_id, location_id, slot_at);

-- checklist_missed_alerts ----------------------------------------------------------------
-- The sweep's memory: checklist.missed once per missed run.
create table public.checklist_missed_alerts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  run_id uuid not null,
  due_at timestamptz not null,
  on_duty_person_ids uuid[] not null default '{}' check (cardinality(on_duty_person_ids) <= 50),
  event_id uuid,                            -- the checklist.missed event (null: held back by the hourly cap; not a reference)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (run_id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (run_id, organization_id, location_id) references public.checklist_runs (id, organization_id, location_id)
);
create index checklist_missed_alerts_run_idx on public.checklist_missed_alerts (run_id, organization_id, location_id);
create index checklist_missed_alerts_location_idx on public.checklist_missed_alerts (organization_id, location_id, due_at);

-- The sweep finds missed runs by when they were marked missed.
create index checklist_runs_missed_idx on public.checklist_runs (missed_at) where status = 'missed';

-- private.missed_log_sweep_state ---------------------------------------------------------
-- One row per location and module ('readings', 'checklists'), written by flag_missed_readings the
-- first time it runs while the module is on there. Only the definer functions read or write it.
create table private.missed_log_sweep_state (
  location_id uuid not null,
  module_key text not null check (module_key in ('readings', 'checklists')),
  organization_id uuid not null,
  started_at timestamptz not null default now() check (isfinite(started_at)),
  primary key (location_id, module_key),
  foreign key (location_id, organization_id) references public.locations (id, organization_id) on delete cascade
);
alter table private.missed_log_sweep_state enable row level security;
revoke all on table private.missed_log_sweep_state from public, anon, authenticated, service_role;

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
      and c.relname in ('reading_types', 'readings', 'reading_missed_slots', 'checklist_missed_alerts')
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
-- Triggers: timestamps, immutable columns, append-only rows, audit
-- ===========================================================================
create trigger reading_types_timestamps before insert or update on public.reading_types
  for each row execute function private.tg_set_timestamps();
create trigger reading_types_immutable before update on public.reading_types
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'space_id', 'starter_key', 'created_by_person_id');
create trigger readings_timestamps before insert on public.readings
  for each row execute function private.tg_set_timestamps();
create trigger readings_immutable before update on public.readings
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id');
-- Readings are written once, inside record_reading. UPDATE, DELETE and TRUNCATE raise for every
-- role, the owner included; a DELETE passes only as the cascade of deleting the organization.
create trigger readings_append_only before update or delete on public.readings
  for each row execute function private.tg_append_only('public.organizations', 'organization_id');
create trigger readings_append_only_truncate before truncate on public.readings
  for each statement execute function private.tg_append_only();
create trigger reading_missed_slots_timestamps before insert or update on public.reading_missed_slots
  for each row execute function private.tg_set_timestamps();
create trigger reading_missed_slots_immutable before update on public.reading_missed_slots
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'reading_type_id', 'slot_at', 'on_duty_person_ids');
create trigger checklist_missed_alerts_timestamps before insert or update on public.checklist_missed_alerts
  for each row execute function private.tg_set_timestamps();
create trigger checklist_missed_alerts_immutable before update on public.checklist_missed_alerts
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'run_id', 'due_at', 'on_duty_person_ids');

-- Audit. The "what was done" note is free text: redacted.
do $$
begin
  perform private.enable_audit('public.reading_types');
  perform private.enable_audit('public.readings', 'id', array['action_note']);
  perform private.enable_audit('public.reading_missed_slots');
  perform private.enable_audit('public.checklist_missed_alerts');
end;
$$;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.reading_types enable row level security;
alter table public.readings enable row level security;
alter table public.reading_missed_slots enable row level security;
alter table public.checklist_missed_alerts enable row level security;

-- The reading types and readings of a location: readings >= view there.
-- Viewers see the types in use; the module's admins also see drafts.
create policy reading_types_select on public.reading_types for select to authenticated
  using ((status = 'active' and public.has_permission(organization_id, location_id, 'readings', 'view'))
         or public.has_permission(organization_id, location_id, 'readings', 'admin'));
create policy readings_select on public.readings for select to authenticated
  using (public.has_permission(organization_id, location_id, 'readings', 'view'));
-- The sweep's memory (who was on duty): the module's admins at the location.
create policy reading_missed_slots_select on public.reading_missed_slots for select to authenticated
  using (public.has_permission(organization_id, location_id, 'readings', 'admin'));
create policy checklist_missed_alerts_select on public.checklist_missed_alerts for select to authenticated
  using (public.has_permission(organization_id, location_id, 'checklists', 'admin'));

revoke all on table public.reading_types, public.readings, public.reading_missed_slots, public.checklist_missed_alerts
from public, anon, authenticated, service_role;
-- Reads only, for signed-in people. service_role reads none of these tables; the worker calls the
-- SECURITY DEFINER functions below. Every write is an RPC.
grant select on table public.reading_types, public.reading_missed_slots, public.checklist_missed_alerts
to authenticated;
-- Every column but "what was done": free text that may name people, so it is read only through
-- readings_day (readings admins). Never select * on readings.
grant select (id, organization_id, location_id, reading_type_id, value, unit, min_value, max_value, out_of_range,
              taken_at, taken_by_person_id, client_submission_id, corrects_reading_id, events_capped, created_at,
              updated_at)
on table public.readings to authenticated;

-- ===========================================================================
-- Helpers
-- ===========================================================================

-- The caller's person for a location's organization, with readings >= p_level there; 42501
-- otherwise (also for a platform admin with no person there).
create function private.readings_me(p_l public.locations, p_level public.permission_level)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_l.id is null or public.has_permission(p_l.organization_id, p_l.id, 'readings', p_level) is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(p_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return v_me;
end;
$$;

-- The expected times of a reading type in [p_from, p_to): for each local date (the location's time
-- zone p_tz) on one of its weekdays, each of its times ('times'), or window_start, then every
-- every_minutes up to window_end ('every'). A local time that does not exist on a clock-change day
-- moves forward an hour, and one that happens twice is read once, as the later (standard time)
-- instant (Postgres's own rule for timestamp AT TIME ZONE); the same instant is listed once.
-- Nothing for 'none'. At most 96 per day, bounded by the caller's range.
create function private.reading_type_slots(p_t public.reading_types, p_tz text, p_from timestamptz, p_to timestamptz)
returns setof timestamptz
language sql
stable
set search_path = ''
as $$
  select distinct x.at
  from (
    select (d.d::date + s.tm) at time zone p_tz as at
    from generate_series(((p_from at time zone p_tz)::date - 1)::timestamp,
                         ((p_to at time zone p_tz)::date + 1)::timestamp, interval '1 day') d (d)
    cross join lateral (
      select unnest(p_t.times) as tm where p_t.schedule_kind = 'times'
      union all
      select p_t.window_start + make_interval(mins => p_t.every_minutes * g)
      from generate_series(0, (extract(epoch from (p_t.window_end - p_t.window_start))::integer / 60) / p_t.every_minutes) g
      where p_t.schedule_kind = 'every'
    ) s
    where p_t.schedule_kind <> 'none' and extract(isodow from d.d)::integer = any (p_t.days_of_week)
  ) x
  where x.at >= p_from and x.at < p_to
  order by x.at
$$;

-- Is a slot of a reading type covered: a reading of the type taken within grace_minutes of it (either side)?
create function private.reading_slot_covered(p_type_id uuid, p_organization_id uuid, p_slot_at timestamptz, p_grace integer)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.readings r
                 where r.reading_type_id = p_type_id and r.organization_id = p_organization_id
                   and r.taken_at >= p_slot_at - make_interval(mins => p_grace)
                   and r.taken_at <= p_slot_at + make_interval(mins => p_grace))
$$;

-- Is a reading type's place open at an instant? Not when a closure covers it (the whole location, the
-- type's space or its parent space). When the type has a space and that space (or else its parent)
-- has opening hours, the instant must fall inside that local day's hours. A type with no space, or a
-- space with no hours, is open whenever no closure covers it.
create function private.reading_slot_open(p_t public.reading_types, p_tz text, p_at timestamptz)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  with sp as (
    select s.id, s.parent_space_id from public.spaces s
    where s.id = p_t.space_id and s.organization_id = p_t.organization_id
  ), hs as (
    select case
      when exists (select 1 from public.space_hours h, sp where h.space_id = sp.id) then (select id from sp)
      when exists (select 1 from public.space_hours h, sp where h.space_id = sp.parent_space_id) then (select parent_space_id from sp)
    end as id
  )
  select not exists (
           select 1 from public.space_closures c
           where c.organization_id = p_t.organization_id and c.location_id = p_t.location_id
             and c.starts_at <= p_at and c.ends_at > p_at
             and (c.space_id is null or c.space_id = p_t.space_id
                  or c.space_id = (select parent_space_id from sp)))
     and ((select id from hs) is null
          or exists (select 1 from public.space_hours h
                     where h.space_id = (select id from hs)
                       and h.day_of_week = extract(isodow from (p_at at time zone p_tz))::integer
                       and (h.effective_from is null or h.effective_from <= (p_at at time zone p_tz)::date)
                       and (h.effective_to is null or h.effective_to >= (p_at at time zone p_tz)::date)
                       and h.opens_at <= (p_at at time zone p_tz)::time
                       and (h.closes_at = time '24:00' or (p_at at time zone p_tz)::time < h.closes_at)))
$$;

-- Who was on duty at a location at an instant: the assignees of scheduled shifts of a published
-- schedule there that cover it (starts_at <= p_at < ends_at), by person id, at most 50.
create function private.on_duty_person_ids(p_organization_id uuid, p_location_id uuid, p_at timestamptz)
returns uuid[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(array(
    select distinct s.assigned_person_id
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    where s.organization_id = p_organization_id and s.location_id = p_location_id
      and s.status = 'scheduled' and s.assigned_person_id is not null and sc.status = 'published'
      and s.starts_at <= p_at and s.ends_at > p_at
    order by 1
    limit private.max_on_duty_people()), '{}'::uuid[])
$$;

-- The watch reports nothing due before this at a location for a module: when it first visited the
-- location with the module on, or when the module was last switched back on there, whichever is
-- later. Null (nothing is reported) before the first visit.
create function private.missed_log_since(p_location_id uuid, p_module_key text)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select greatest(st.started_at,
                  (select lm.updated_at from public.location_modules lm
                   where lm.location_id = p_location_id and lm.module_key = p_module_key and lm.enabled))
  from private.missed_log_sweep_state st
  where st.location_id = p_location_id and st.module_key = p_module_key
$$;

-- The reading an earlier record_reading by p_person with p_client_submission_id made, when it was
-- for the same reading type. Null when there is none. Raises when the id was used for another one.
create function private.reading_replay(p_person_id uuid, p_client_submission_id uuid, p_reading_type_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.readings%rowtype;
begin
  if p_person_id is null or p_client_submission_id is null then
    return null;
  end if;
  select * into v_prev from public.readings r
  where r.taken_by_person_id = p_person_id and r.client_submission_id = p_client_submission_id;
  if not found then
    return null;
  end if;
  if v_prev.reading_type_id = p_reading_type_id then
    return v_prev.id;
  end if;
  raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
end;
$$;

-- A person's name as the admin screens show it.
create function private.reading_person_name(p_organization_id uuid, p_person_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select btrim(coalesce(nullif(btrim(pe.preferred_name), ''), pe.first_name) || ' ' || pe.last_name)
  from public.people pe where pe.id = p_person_id and pe.organization_id = p_organization_id
$$;

-- The starter reading types (drafts; an admin changes and turns them on). Ranges and sources:
-- docs/DATA_MODEL.md "Phase 11 schema".
create function private.starter_reading_type(p_key text)
returns table (name text, unit text, min_value numeric, max_value numeric, decimals integer, schedule_kind text,
               times time[], every_minutes integer, window_start time, window_end time, days_of_week integer[],
               grace_minutes integer)
language sql
immutable
set search_path = ''
as $$
  select v.name, v.unit, v.min_value, v.max_value, v.decimals, v.schedule_kind, v.times, v.every_minutes,
         v.window_start, v.window_end, array[1, 2, 3, 4, 5, 6, 7], 30
  from (values
    ('pool_free_chlorine',     'Pool free chlorine',     'ppm', 1.0,  10.0,  1, 'every', null::time[], 240, time '08:00', time '20:00'),
    ('pool_combined_chlorine', 'Pool combined chlorine', 'ppm', null, 0.4,   1, 'times', array[time '08:00'], null, null, null),
    ('pool_ph',                'Pool pH',                null,  7.0,  7.8,   1, 'every', null::time[], 240, time '08:00', time '20:00'),
    ('pool_total_alkalinity',  'Pool total alkalinity',  'ppm', 60,   180,   0, 'times', array[time '08:00'], null, null, null),
    ('pool_water_temperature', 'Pool water temperature', '°F',  null, 104,   0, 'times', array[time '08:00', time '16:00'], null, null, null),
    ('food_cooler',            'Walk-in cooler',         '°F',  null, 41,    0, 'times', array[time '08:00', time '14:00', time '20:00'], null, null, null),
    ('food_freezer',           'Freezer',                '°F',  null, 0,     0, 'times', array[time '08:00', time '14:00', time '20:00'], null, null, null),
    ('food_hot_holding',       'Hot holding',            '°F',  135,  null,  0, 'times', array[time '11:00', time '13:00', time '17:00'], null, null, null)
  ) v (key, name, unit, min_value, max_value, decimals, schedule_kind, times, every_minutes, window_start, window_end)
  where v.key = p_key
$$;

-- Check the fields of a reading type (raises 22023 in plain words).
create function private.check_reading_type(
  p_name text, p_unit text, p_min_value numeric, p_max_value numeric, p_decimals integer, p_schedule_kind text,
  p_times time[], p_every_minutes integer, p_window_start time, p_window_end time, p_days integer[], p_grace_minutes integer)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if p_name is null or char_length(btrim(p_name)) not between 1 and 100 then
    raise exception 'a name needs 1 to 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_unit is not null and char_length(btrim(p_unit)) > 20 then
    raise exception 'a unit has at most 20 characters' using errcode = 'invalid_parameter_value';
  end if;
  if (p_min_value is not null and not (p_min_value > -1000000 and p_min_value < 1000000))
     or (p_max_value is not null and not (p_max_value > -1000000 and p_max_value < 1000000)) then
    raise exception 'a safe value is between -999999 and 999999' using errcode = 'invalid_parameter_value';
  end if;
  if p_min_value is not null and p_max_value is not null and p_min_value > p_max_value then
    raise exception 'the lowest safe value is above the highest' using errcode = 'invalid_parameter_value';
  end if;
  if p_decimals is null or p_decimals not between 0 and 3 then
    raise exception 'decimals are 0 to 3' using errcode = 'invalid_parameter_value';
  end if;
  if p_grace_minutes is null or p_grace_minutes not between 5 and 240 then
    raise exception 'the grace time is 5 to 240 minutes' using errcode = 'invalid_parameter_value';
  end if;
  if p_schedule_kind is null or p_schedule_kind not in ('none', 'times', 'every') then
    raise exception 'choose when readings are due' using errcode = 'invalid_parameter_value';
  end if;
  if p_schedule_kind = 'none' then
    if p_times is not null or p_every_minutes is not null or p_window_start is not null or p_window_end is not null
       or p_days is not null then
      raise exception 'a reading with no schedule has no times or days' using errcode = 'invalid_parameter_value';
    end if;
    return;
  end if;
  if p_days is null or not private.valid_iso_days(p_days) then
    raise exception 'choose 1 to 7 different days' using errcode = 'invalid_parameter_value';
  end if;
  if p_schedule_kind = 'times' then
    if p_times is null or not private.valid_count_times(p_times) then
      raise exception 'times are 1 to 24 different times of day' using errcode = 'invalid_parameter_value';
    end if;
    if p_every_minutes is not null or p_window_start is not null or p_window_end is not null then
      raise exception 'fixed times have no repeat' using errcode = 'invalid_parameter_value';
    end if;
  else
    if p_times is not null then
      raise exception 'a repeat has no fixed times' using errcode = 'invalid_parameter_value';
    end if;
    if p_every_minutes is null or p_every_minutes not between 15 and 720 then
      raise exception 'repeat every 15 to 720 minutes' using errcode = 'invalid_parameter_value';
    end if;
    if p_window_start is null or p_window_end is null or p_window_start >= p_window_end then
      raise exception 'the first time must be before the last' using errcode = 'invalid_parameter_value';
    end if;
  end if;
end;
$$;

revoke all on function
  private.readings_me(public.locations, public.permission_level),
  private.reading_type_slots(public.reading_types, text, timestamptz, timestamptz),
  private.reading_slot_covered(uuid, uuid, timestamptz, integer),
  private.reading_slot_open(public.reading_types, text, timestamptz),
  private.on_duty_person_ids(uuid, uuid, timestamptz),
  private.missed_log_since(uuid, text),
  private.reading_replay(uuid, uuid, uuid),
  private.reading_person_name(uuid, uuid),
  private.starter_reading_type(text),
  private.check_reading_type(text, text, numeric, numeric, integer, text, time[], integer, time, time, integer[], integer)
from public, anon, authenticated;

-- ===========================================================================
-- Reading types (readings admin at the location)
-- ===========================================================================

-- Create (p_reading_type_id null: active at once) or change a reading type at a location.
-- readings admin at the location. p_space_id: a space of that location (optional; never changes:
-- 'the space of a reading cannot change'). Name: unique among the location's types that are not
-- archived ('a reading with that name already exists'); at most 100 per location. Schedule: 'none';
-- 'times' with p_times (1 to 24 local times) and p_days (ISO weekdays); 'every' with p_every_minutes
-- (15 to 720), p_window_start < p_window_end and p_days. A schedule change of an active type, and a
-- new type, set scheduled_since to now, so nothing before it is reported missed. Returns the id.
create function public.save_reading_type(
  p_location_id uuid, p_name text, p_unit text, p_min_value numeric, p_max_value numeric, p_decimals integer,
  p_schedule_kind text, p_times time[], p_every_minutes integer, p_window_start time, p_window_end time,
  p_days integer[], p_grace_minutes integer, p_space_id uuid default null, p_reading_type_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_t public.reading_types%rowtype;
  v_me uuid;
  v_name text := btrim(p_name);
  v_unit text := nullif(btrim(p_unit), '');
  v_id uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'readings', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_reading_type_id is not null then
    -- The row's own organization and location are checked before it is locked.
    select * into v_t from public.reading_types t where t.id = p_reading_type_id;
    if not found or v_t.organization_id <> v_l.organization_id or v_t.location_id <> v_l.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('readings_config');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  perform private.check_reading_type(v_name, v_unit, p_min_value, p_max_value, p_decimals, p_schedule_kind, p_times,
                                     p_every_minutes, p_window_start, p_window_end, p_days, p_grace_minutes);
  -- One writer per location at a time, so the name and the limit checks stay right.
  perform pg_advisory_xact_lock(hashtextextended('readings:types:' || v_l.id::text, 0));
  if exists (select 1 from public.reading_types t
             where t.location_id = v_l.id and t.archived_at is null and lower(t.name) = lower(v_name)
               and t.id is distinct from p_reading_type_id) then
    raise exception 'a reading with that name already exists' using errcode = 'invalid_parameter_value';
  end if;

  if p_reading_type_id is null then
    if p_space_id is not null and not exists (
         select 1 from public.spaces s where s.id = p_space_id and s.organization_id = v_l.organization_id
           and s.location_id = v_l.id and s.archived_at is null) then
      raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
    end if;
    if (select count(*) from public.reading_types t where t.location_id = v_l.id and t.archived_at is null)
       >= private.max_reading_types_per_location() then
      raise exception 'a location has at most 100 readings' using errcode = 'invalid_parameter_value';
    end if;
    v_me := public.current_person_id(v_l.organization_id);
    insert into public.reading_types (organization_id, location_id, space_id, name, unit, min_value, max_value, decimals,
                                      schedule_kind, times, every_minutes, window_start, window_end, days_of_week,
                                      grace_minutes, status, scheduled_since, created_by_person_id)
    values (v_l.organization_id, v_l.id, p_space_id, v_name, v_unit, p_min_value, p_max_value, p_decimals,
            p_schedule_kind, p_times, p_every_minutes, p_window_start, p_window_end, p_days, p_grace_minutes, 'active',
            now(), v_me)
    returning id into v_id;
    return v_id;
  end if;

  select * into v_t from public.reading_types t where t.id = p_reading_type_id for update;
  if v_t.archived_at is not null then
    raise exception 'this reading is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is distinct from v_t.space_id then
    raise exception 'the space of a reading cannot change' using errcode = 'invalid_parameter_value';
  end if;
  update public.reading_types t
  set name = v_name, unit = v_unit, min_value = p_min_value, max_value = p_max_value, decimals = p_decimals,
      schedule_kind = p_schedule_kind, times = p_times, every_minutes = p_every_minutes,
      window_start = p_window_start, window_end = p_window_end, days_of_week = p_days, grace_minutes = p_grace_minutes,
      scheduled_since = case
        when (v_t.schedule_kind, v_t.times, v_t.every_minutes, v_t.window_start, v_t.window_end, v_t.days_of_week,
              v_t.grace_minutes)
             is distinct from (p_schedule_kind, p_times, p_every_minutes, p_window_start, p_window_end, p_days,
                               p_grace_minutes)
          then now()
        else v_t.scheduled_since end
  where t.id = v_t.id;
  return v_t.id;
end;
$$;

-- Turn a reading type on ('active': staff see it and the watch starts from now) or back to a draft.
-- readings admin at its location. An archived type cannot change ('this reading is archived').
create function public.set_reading_type_status(p_reading_type_id uuid, p_status text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t public.reading_types%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_t from public.reading_types t where t.id = p_reading_type_id;
  if not found or public.has_permission(v_t.organization_id, v_t.location_id, 'readings', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('readings_config');
  select * into v_t from public.reading_types t where t.id = p_reading_type_id for update;
  if p_status is null or p_status not in ('draft', 'active') then
    raise exception 'choose in use or draft' using errcode = 'invalid_parameter_value';
  end if;
  if v_t.archived_at is not null then
    raise exception 'this reading is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_t.status = p_status then
    return;
  end if;
  update public.reading_types t
  set status = p_status, scheduled_since = case when p_status = 'active' then now() else t.scheduled_since end
  where t.id = v_t.id;
end;
$$;

-- Archive (or restore) a reading type. readings admin at its location. Restoring needs a free name
-- and room under the limit; a restored type's watch starts from now.
create function public.archive_reading_type(p_reading_type_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t public.reading_types%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_t from public.reading_types t where t.id = p_reading_type_id;
  if not found or public.has_permission(v_t.organization_id, v_t.location_id, 'readings', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('readings_config');
  if p_archived is null then
    raise exception 'choose archive or restore' using errcode = 'invalid_parameter_value';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('readings:types:' || v_t.location_id::text, 0));
  select * into v_t from public.reading_types t where t.id = p_reading_type_id for update;
  if (v_t.archived_at is not null) = p_archived then
    return;
  end if;
  if not p_archived then
    if exists (select 1 from public.reading_types t
               where t.location_id = v_t.location_id and t.archived_at is null and lower(t.name) = lower(v_t.name)) then
      raise exception 'a reading with that name already exists' using errcode = 'invalid_parameter_value';
    end if;
    if (select count(*) from public.reading_types t where t.location_id = v_t.location_id and t.archived_at is null)
       >= private.max_reading_types_per_location() then
      raise exception 'a location has at most 100 readings' using errcode = 'invalid_parameter_value';
    end if;
  end if;
  update public.reading_types t
  set archived_at = case when p_archived then now() end,
      scheduled_since = case when p_archived then t.scheduled_since else now() end
  where t.id = v_t.id;
end;
$$;

-- Add starter reading types to a location as drafts (status 'draft': staff do not see them and the
-- watch ignores them until an admin turns them on). readings admin at the location. p_keys: 1 to 8
-- distinct keys of private.starter_reading_keys() ('choose starter readings from the list'). A key
-- already applied at the location is skipped; a name in use gets " (starter)" (then " (starter 2)"
-- and so on, at most 10 tries). Returns the ids of the types made.
create function public.apply_starter_reading_types(p_location_id uuid, p_keys text[])
returns uuid[]
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_key text;
  v_name text;
  v_s record;
  v_id uuid;
  v_ids uuid[] := '{}';
  v_try integer;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'readings', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('readings_config');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_keys is null or cardinality(p_keys) not between 1 and cardinality(private.starter_reading_keys())
     or array_position(p_keys, null) is not null
     or not (p_keys <@ private.starter_reading_keys())
     or cardinality(p_keys) <> (select count(distinct k) from unnest(p_keys) k) then
    raise exception 'choose starter readings from the list' using errcode = 'invalid_parameter_value';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  perform pg_advisory_xact_lock(hashtextextended('readings:types:' || v_l.id::text, 0));
  foreach v_key in array (select array_agg(k order by k) from unnest(p_keys) k) loop
    continue when exists (select 1 from public.reading_types t where t.location_id = v_l.id and t.starter_key = v_key);
    if (select count(*) from public.reading_types t where t.location_id = v_l.id and t.archived_at is null)
       >= private.max_reading_types_per_location() then
      raise exception 'a location has at most 100 readings' using errcode = 'invalid_parameter_value';
    end if;
    select * into v_s from private.starter_reading_type(v_key);
    v_id := null;
    for v_try in 0 .. 9 loop
      v_name := v_s.name
                || case when v_try = 0 then '' when v_try = 1 then ' (starter)' else ' (starter ' || v_try || ')' end;
      continue when exists (select 1 from public.reading_types t
                            where t.location_id = v_l.id and t.archived_at is null and lower(t.name) = lower(v_name));
      insert into public.reading_types (organization_id, location_id, name, unit, min_value, max_value, decimals,
                                        schedule_kind, times, every_minutes, window_start, window_end, days_of_week,
                                        grace_minutes, status, starter_key, created_by_person_id)
      values (v_l.organization_id, v_l.id, v_name, v_s.unit, v_s.min_value, v_s.max_value, v_s.decimals,
              v_s.schedule_kind, v_s.times, v_s.every_minutes, v_s.window_start, v_s.window_end, v_s.days_of_week,
              v_s.grace_minutes, 'draft', v_key, v_me)
      returning id into v_id;
      exit;
    end loop;
    if v_id is null then
      raise exception 'a reading with that name already exists' using errcode = 'invalid_parameter_value';
    end if;
    v_ids := v_ids || v_id;
  end loop;
  return v_ids;
end;
$$;

-- ===========================================================================
-- Recording a reading (readings >= edit at the type's location)
-- ===========================================================================

-- Record a reading of an active reading type. readings >= edit at its location, with a person there.
-- p_value: rounded to the type's decimals, then checked against its safe range (copied onto the
-- reading). Out of range needs p_action_note, what was done (1 to 500 characters: 'say what was
-- done (1 to 500 characters)'); a note is optional otherwise. p_taken_at: when it was taken (default
-- now; never later than now, at most 4 hours back). p_corrects_reading_id: an earlier reading of the
-- same type that this one corrects (the original stays), only from its author or a readings admin at
-- the location. p_client_submission_id: required; the same person sending it again for the same type
-- gets the first reading back (nothing written, no write limit spent). An out-of-range reading taken
-- at most 2 hours ago emits reading.out_of_range (caps in the header); over a cap it saves with
-- events_capped. Returns the reading's id.
create function public.record_reading(
  p_reading_type_id uuid, p_value numeric, p_client_submission_id uuid, p_taken_at timestamptz default null,
  p_action_note text default null, p_corrects_reading_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t public.reading_types%rowtype;
  v_l public.locations%rowtype;
  v_me uuid;
  v_prev uuid;
  v_value numeric;
  v_taken timestamptz := coalesce(p_taken_at, now());
  v_note text := nullif(btrim(p_action_note), '');
  v_c public.readings%rowtype;
  v_out boolean;
  v_alert boolean;
  v_emit boolean := false;
  v_r public.readings%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_t from public.reading_types t where t.id = p_reading_type_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = v_t.location_id;
  v_me := private.readings_me(v_l, 'edit');
  if p_client_submission_id is null then
    raise exception 'a reading needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  v_prev := private.reading_replay(v_me, p_client_submission_id, v_t.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('reading_record');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_t.archived_at is not null then
    raise exception 'this reading is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_t.status <> 'active' then
    raise exception 'this reading is not in use yet' using errcode = 'invalid_parameter_value';
  end if;
  if p_value is null or not (p_value > -1000000 and p_value < 1000000) then
    raise exception 'enter a number' using errcode = 'invalid_parameter_value';
  end if;
  v_value := round(p_value, v_t.decimals);
  if not isfinite(v_taken) then
    raise exception 'invalid time' using errcode = 'invalid_parameter_value';
  end if;
  if v_taken > now() then
    raise exception 'the reading time is in the future' using errcode = 'invalid_parameter_value';
  end if;
  if v_taken < now() - private.reading_back_window() then
    raise exception 'the reading time is more than 4 hours ago' using errcode = 'invalid_parameter_value';
  end if;
  if v_note is not null and char_length(v_note) > 500 then
    raise exception 'a note can have at most 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_corrects_reading_id is not null then
    select * into v_c from public.readings r
    where r.id = p_corrects_reading_id and r.organization_id = v_t.organization_id and r.location_id = v_t.location_id;
    if not found or v_c.reading_type_id <> v_t.id then
      raise exception 'that is not an earlier reading of this kind' using errcode = 'invalid_parameter_value';
    end if;
    if v_c.taken_by_person_id <> v_me
       and public.has_permission(v_t.organization_id, v_t.location_id, 'readings', 'admin') is not true then
      raise exception 'only the person who took it or a readings admin can correct a reading'
        using errcode = 'insufficient_privilege';
    end if;
  end if;
  v_out := (v_t.min_value is not null and v_value < v_t.min_value) or (v_t.max_value is not null and v_value > v_t.max_value);
  if v_out and v_note is null then
    raise exception 'say what was done (1 to 500 characters)' using errcode = 'invalid_parameter_value';
  end if;
  -- A late entry (taken more than 2 hours ago) is never an alert, and neither is a correction of a
  -- reading that was already out of range (it alerted, or a cap held it back, once already).
  v_alert := v_out and v_taken >= now() - private.reading_alert_window()
             and not coalesce(v_c.out_of_range, false);

  begin
    if v_alert then
      -- All counted with the write (a failed write rolls them back).
      if public.consume_rate_limit('readings.out_of_range_first', v_t.id::text, 1, 3600) then
        -- The first alert of the reading type this clock hour: only the location cap applies. It
        -- still uses the sender's allowance.
        perform public.consume_rate_limit('readings.out_of_range_person', v_me::text,
                                          private.max_out_of_range_per_person_per_hour(), 3600);
        v_emit := public.consume_rate_limit('readings.out_of_range', v_t.organization_id::text || ':' || v_t.location_id::text,
                                            private.max_out_of_range_per_location_per_hour(), 3600);
      elsif public.consume_rate_limit('readings.out_of_range_person', v_me::text,
                                      private.max_out_of_range_per_person_per_hour(), 3600) then
        -- The sender's allowance first, so a held-back reading does not use up the location's.
        v_emit := public.consume_rate_limit('readings.out_of_range', v_t.organization_id::text || ':' || v_t.location_id::text,
                                            private.max_out_of_range_per_location_per_hour(), 3600);
      end if;
    end if;
    insert into public.readings (organization_id, location_id, reading_type_id, value, unit, min_value, max_value,
                                 out_of_range, action_note, taken_at, taken_by_person_id, client_submission_id,
                                 corrects_reading_id, events_capped)
    values (v_t.organization_id, v_t.location_id, v_t.id, v_value, v_t.unit, v_t.min_value, v_t.max_value, v_out, v_note,
            v_taken, v_me, p_client_submission_id, p_corrects_reading_id, v_alert and not v_emit)
    returning * into v_r;
  exception when unique_violation then
    v_prev := private.reading_replay(v_me, p_client_submission_id, v_t.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  if v_emit then
    perform private.emit_event(
      v_r.organization_id, v_r.location_id, 'reading.out_of_range', 'readings', v_r.id,
      jsonb_build_object('reading_id', v_r.id, 'reading_type_id', v_r.reading_type_id, 'location_id', v_r.location_id,
                         'anchor_at', v_r.taken_at));
  end if;
  return v_r.id;
end;
$$;

-- ===========================================================================
-- Admin reads
-- ===========================================================================

-- The readings of a location's local day (p_date; a clock-change day is 23 or 25 hours long), newest
-- first, with the reading type's name and who took them. readings admin at the location. At most 5000.
create function public.readings_day(p_location_id uuid, p_date date)
returns table (reading_id uuid, reading_type_id uuid, reading_type_name text, value numeric, unit text,
               min_value numeric, max_value numeric, out_of_range boolean, action_note text, taken_at timestamptz,
               taken_by_person_id uuid, taken_by_name text, corrects_reading_id uuid, corrected boolean,
               events_capped boolean)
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
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'readings', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_date is null or not isfinite(p_date) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  return query
  select r.id, r.reading_type_id, t.name, r.value, r.unit, r.min_value, r.max_value, r.out_of_range, r.action_note,
         r.taken_at, r.taken_by_person_id, private.reading_person_name(r.organization_id, r.taken_by_person_id),
         r.corrects_reading_id,
         exists (select 1 from public.readings c where c.corrects_reading_id = r.id and c.organization_id = r.organization_id),
         r.events_capped
  from public.readings r
  join public.reading_types t on t.id = r.reading_type_id and t.organization_id = r.organization_id
  where r.organization_id = v_l.organization_id and r.location_id = v_l.id
    and r.taken_at >= (p_date::timestamp at time zone v_l.timezone)
    and r.taken_at < ((p_date + 1)::timestamp at time zone v_l.timezone)
  order by r.taken_at desc, r.id
  limit private.max_readings_rows();
end;
$$;

-- The missed logs of a location's local day (p_date) with who was on duty, by name (admin screen
-- only). kind 'reading': the flagged slots of reading_missed_slots (readings admin at the location),
-- with covered = a reading of the type now falls in the slot's grace window (it was entered late).
-- kind 'checklist': the checklist runs due that day that were missed (checklists admin at the
-- location); on duty as recorded by the watch, or, for a run it never flagged, worked out now from the
-- published shifts. Refused (42501) without either admin level. At most 5000 rows, by time.
-- on_duty_names is null (the counts and rows stay) unless the caller also has staff_schedule >= view
-- at the location: who worked when is the schedule's to show, not the readings' or checklists'.
create function public.missed_logs_day(p_location_id uuid, p_date date)
returns table (kind text, item_id uuid, subject_id uuid, subject_name text, due_at timestamptz, covered boolean,
               flagged boolean, on_duty_names text[])
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_readings boolean;
  v_checklists boolean;
  v_names boolean;
  v_from timestamptz;
  v_to timestamptz;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_readings := coalesce(public.has_permission(v_l.organization_id, v_l.id, 'readings', 'admin'), false);
  v_checklists := coalesce(public.has_permission(v_l.organization_id, v_l.id, 'checklists', 'admin'), false);
  if not v_readings and not v_checklists then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_date is null or not isfinite(p_date) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  v_names := coalesce(public.has_permission(v_l.organization_id, v_l.id, 'staff_schedule', 'view'), false);
  v_from := p_date::timestamp at time zone v_l.timezone;
  v_to := (p_date + 1)::timestamp at time zone v_l.timezone;
  return query
  select x.kind, x.item_id, x.subject_id, x.subject_name, x.due_at, x.covered, x.flagged,
         case when v_names then
           coalesce(array(select private.reading_person_name(v_l.organization_id, p.id)
                          from unnest(x.on_duty) p (id) order by 1), '{}'::text[]) end
  from (
    select 'reading'::text as kind, m.id as item_id, m.reading_type_id as subject_id, t.name as subject_name,
           m.slot_at as due_at, private.reading_slot_covered(t.id, t.organization_id, m.slot_at, t.grace_minutes) as covered,
           true as flagged, m.on_duty_person_ids as on_duty
    from public.reading_missed_slots m
    join public.reading_types t on t.id = m.reading_type_id and t.organization_id = m.organization_id
    where v_readings and m.organization_id = v_l.organization_id and m.location_id = v_l.id
      and m.slot_at >= v_from and m.slot_at < v_to
    union all
    select 'checklist'::text, r.id, ft.id, ft.name, r.due_at, false, a.id is not null,
           coalesce(a.on_duty_person_ids, private.on_duty_person_ids(r.organization_id, r.location_id, r.due_at))
    from public.checklist_runs r
    join public.form_template_versions fv on fv.id = r.template_version_id and fv.organization_id = r.organization_id
    join public.form_templates ft on ft.id = fv.template_id and ft.organization_id = r.organization_id
    left join public.checklist_missed_alerts a on a.run_id = r.id and a.organization_id = r.organization_id
    where v_checklists and r.organization_id = v_l.organization_id and r.location_id = v_l.id
      and r.status = 'missed' and r.due_at >= v_from and r.due_at < v_to
  ) x
  order by x.due_at, x.kind, x.subject_name, x.item_id
  limit private.max_readings_rows();
end;
$$;

-- ===========================================================================
-- Admin home: admin_attention gains two readings counts (new columns, so drop and create)
-- ===========================================================================
-- Same as 20261224900100 (the records re-wire: all 21 counts of every lane, every null rule, refusal and
-- column order unchanged), plus, at the end:
--   out_of_range_readings_today  readings = admin: today's (the location's date) readings that were out of range
--                                and have not been corrected by a later reading
--   missed_readings_today        readings = admin: today's flagged missed slots of active (not draft, not
--                                archived) types that no reading covers yet, as worker_reading_recipients
drop function public.admin_attention(uuid);
create function public.admin_attention(p_location_id uuid)
returns table (
  overdue_tasks bigint, uncovered_shifts_48h bigint, missed_checklists_today bigint, open_checklists_now bigint,
  incidents_waiting bigint, accidents_waiting bigint, pending_time_off bigint, pending_swaps_and_claims bigint,
  handoffs_unread_by_me bigint, over_capacity_today bigint, coverage_gaps_48h bigint, open_urgent_requests bigint,
  overdue_work_orders bigint, no_shows_today bigint, open_punches_over_16h bigint,
  audit_destruction_pending bigint, qualifications_expiring_30d bigint, documents_expiring_30d bigint,
  overdue_invoices bigint, unpriced_bookings bigint, import_sources_failing bigint,
  out_of_range_readings_today bigint, missed_readings_today bigint)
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
  v_org_today date;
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
  v_org_today := private.organization_today(v_org);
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
    -- Phase 7 (records lane): audit log deletions waiting for approval (organization-wide; the same
    -- count at every location), qualifications and documents running out in the next 30 days.
    case when public.has_permission(v_org, null, 'audit_log', 'admin') then
      (select count(*) from public.audit_destructions d
       where d.organization_id = v_org and d.status = 'pending') end,
    case when public.has_permission(v_org, v_l.id, 'certifications', 'admin') then
      (select count(*) from public.person_qualifications x
       join public.qualifications q on q.id = x.qualification_id and q.organization_id = x.organization_id
       join public.people p on p.id = x.person_id and p.organization_id = x.organization_id
       where x.organization_id = v_org
         and x.expires_on between v_org_today and v_org_today + 30
         and q.archived_at is null and p.archived_at is null
         and private.person_is_active_member(v_org, x.person_id)
         and exists (select 1 from public.role_assignments ra
                     where ra.organization_id = v_org and ra.person_id = x.person_id and ra.location_id = v_l.id)) end,
    case when public.has_permission(v_org, v_l.id, 'documents', 'admin') then
      (select count(*) from public.documents d
       where d.organization_id = v_org and d.location_id = v_l.id and d.archived_at is null
         and d.expires_on <= private.document_today(v_org, v_l.id) + 30) end,
    -- Billing (20261223000100, as written there): issued invoices past their due day, and confirmed
    -- bookings with a charge but no price and no live invoice line (billing view at the location).
    case when public.has_permission(v_org, v_l.id, 'billing', 'view') then
      (select count(*) from public.invoices i
       where i.organization_id = v_org and i.location_id = v_l.id and i.status in ('issued', 'partially_paid')
         and i.due_on < (v_now at time zone v_l.timezone)::date) end,
    case when public.has_permission(v_org, v_l.id, 'billing', 'view') then
      (select count(*) from public.booking_charges c
       join public.bookings b on b.id = c.booking_id and b.organization_id = c.organization_id
       where c.organization_id = v_org and c.location_id = v_l.id and c.amount_cents is null and b.status = 'confirmed'
         and not exists (select 1 from public.invoice_lines l where l.booking_id = c.booking_id and l.live)) end,
    -- Lane 10 (20261224000100, as written there): sources that failed, were refused or went stale
    -- (facility_schedule admin at the location).
    case when public.has_permission(v_org, v_l.id, 'facility_schedule', 'admin') then
      (select count(*) from public.schedule_import_sources s
       where s.organization_id = v_org and s.location_id = v_l.id and s.status <> 'archived'
         and (s.last_status in ('failed', 'refused') or private.import_source_stale(s.provider, s.last_synced_at))) end,
    -- Phase 11 (20261225000300): readings out of range today and not corrected, missed readings today
    -- that no reading covers yet (readings admin at the location).
    case when public.has_permission(v_org, v_l.id, 'readings', 'admin') then
      (select count(*) from public.readings r
       where r.organization_id = v_org and r.location_id = v_l.id and r.taken_at >= v_day_start
         and r.taken_at < v_day_end and r.out_of_range
         and not exists (select 1 from public.readings c
                         where c.corrects_reading_id = r.id and c.organization_id = r.organization_id
                           and c.location_id = r.location_id)) end,
    case when public.has_permission(v_org, v_l.id, 'readings', 'admin') then
      (select count(*) from public.reading_missed_slots m
       join public.reading_types t on t.id = m.reading_type_id and t.organization_id = m.organization_id
       where m.organization_id = v_org and m.location_id = v_l.id and m.slot_at >= v_day_start and m.slot_at < v_day_end
         and t.status = 'active' and t.archived_at is null
         and not private.reading_slot_covered(t.id, t.organization_id, m.slot_at, t.grace_minutes)) end;
end;
$$;

revoke all on function
  public.save_reading_type(uuid, text, text, numeric, numeric, integer, text, time[], integer, time, time, integer[], integer, uuid, uuid),
  public.set_reading_type_status(uuid, text),
  public.archive_reading_type(uuid, boolean),
  public.apply_starter_reading_types(uuid, text[]),
  public.record_reading(uuid, numeric, uuid, timestamptz, text, uuid),
  public.readings_day(uuid, date),
  public.missed_logs_day(uuid, date),
  public.admin_attention(uuid)
from public, anon, authenticated;
grant execute on function
  public.save_reading_type(uuid, text, text, numeric, numeric, integer, text, time[], integer, time, time, integer[], integer, uuid, uuid),
  public.set_reading_type_status(uuid, text),
  public.archive_reading_type(uuid, boolean),
  public.apply_starter_reading_types(uuid, text[]),
  public.record_reading(uuid, numeric, uuid, timestamptz, text, uuid),
  public.readings_day(uuid, date),
  public.missed_logs_day(uuid, date),
  public.admin_attention(uuid)
to authenticated, service_role;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a sub)
-- ===========================================================================

-- The missed-log watch (/api/cron/readings, every 15 minutes). Idempotent; concurrent runs share the
-- work (unique memory rows). Returns the number of events emitted.
--   first, every active location with readings (checklists) on and no start for that module gets one now;
--   readings: every expected time of an active, scheduled reading type at an active location with
--     readings on, from max(24 hours ago, the watch's start there, the type's scheduled_since) until
--     grace_minutes ago, that no reading of the type covers (taken within grace_minutes either side),
--     gets one reading_missed_slots row (unique per type and time) with who was on duty and, within
--     the location's hourly cap of 30, reading.missed;
--   checklists: every checklist run marked missed in the last 24 hours, due at or after the watch's
--     start for checklists there, at an active location with checklists on, gets one
--     checklist_missed_alerts row (unique per run) with who was on duty at its due time and, within
--     the location's hourly cap of 30, checklist.missed.
-- At most p_limit (1 to 5000) new rows of each per run, oldest first.
create function public.flag_missed_readings(p_limit integer default 500)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t record;
  v_slot timestamptz;
  v_r record;
  v_ms public.reading_missed_slots%rowtype;
  v_ca public.checklist_missed_alerts%rowtype;
  v_from timestamptz;
  v_ev uuid;
  v_rows integer := 0;
  v_n integer := 0;
  v_now timestamptz := now();
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;

  insert into private.missed_log_sweep_state (location_id, module_key, organization_id, started_at)
  select l.id, m.k, l.organization_id, v_now
  from public.locations l cross join (values ('readings'), ('checklists')) m (k)
  where l.archived_at is null and private.module_enabled_at(l.id, m.k)
  on conflict (location_id, module_key) do nothing;

  <<types>>
  for v_t in
    select t.*, l.timezone as tz
    from public.reading_types t
    join public.locations l on l.id = t.location_id and l.organization_id = t.organization_id
    where t.status = 'active' and t.archived_at is null and t.schedule_kind <> 'none'
      and l.archived_at is null
      and private.module_enabled_at(t.location_id, 'readings')
      and private.missed_log_since(t.location_id, 'readings') is not null
    order by t.location_id, t.id
  loop
    exit types when v_rows >= p_limit;
    v_from := greatest(v_now - private.missed_log_lookback(), private.missed_log_since(v_t.location_id, 'readings'),
                       coalesce(v_t.scheduled_since, v_t.created_at));
    for v_slot in
      select s.at
      from private.reading_type_slots(
             (select t from public.reading_types t where t.id = v_t.id), v_t.tz, v_from,
             v_now - make_interval(mins => v_t.grace_minutes)) s (at)
      where not exists (select 1 from public.reading_missed_slots m where m.reading_type_id = v_t.id and m.slot_at = s.at)
        and not private.reading_slot_covered(v_t.id, v_t.organization_id, s.at, v_t.grace_minutes)
        -- Closed then (a closure, or outside the space's opening hours): nothing was due.
        and private.reading_slot_open((select t from public.reading_types t where t.id = v_t.id), v_t.tz, s.at)
      order by s.at
    loop
      exit types when v_rows >= p_limit;
      v_ms := null;
      insert into public.reading_missed_slots (organization_id, location_id, reading_type_id, slot_at, on_duty_person_ids)
      values (v_t.organization_id, v_t.location_id, v_t.id, v_slot,
              private.on_duty_person_ids(v_t.organization_id, v_t.location_id, v_slot))
      on conflict (reading_type_id, slot_at) do nothing
      returning * into v_ms;
      -- A concurrent run recorded it first.
      continue when v_ms.id is null;
      v_rows := v_rows + 1;
      if public.consume_rate_limit('reading.missed', v_t.organization_id::text || ':' || v_t.location_id::text,
                                   private.max_missed_log_events_per_hour(), 3600) then
        v_ev := private.emit_event(
          v_t.organization_id, v_t.location_id, 'reading.missed', 'reading_missed_slots', v_ms.id,
          jsonb_build_object('missed_slot_id', v_ms.id, 'reading_type_id', v_t.id, 'location_id', v_t.location_id,
                             'slot_at', v_slot, 'anchor_at', v_slot));
        update public.reading_missed_slots m set event_id = v_ev where m.id = v_ms.id;
        v_n := v_n + 1;
      end if;
    end loop;
  end loop;

  v_rows := 0;
  for v_r in
    select r.id, r.organization_id, r.location_id, r.due_at
    from public.checklist_runs r
    join public.locations l on l.id = r.location_id and l.organization_id = r.organization_id
    where r.status = 'missed' and r.missed_at > v_now - private.missed_log_lookback()
      and l.archived_at is null
      and r.due_at >= private.missed_log_since(r.location_id, 'checklists')
      and private.module_enabled_at(r.location_id, 'checklists')
      and not exists (select 1 from public.checklist_missed_alerts a where a.run_id = r.id)
    order by r.due_at, r.id
    limit p_limit
  loop
    v_ca := null;
    insert into public.checklist_missed_alerts (organization_id, location_id, run_id, due_at, on_duty_person_ids)
    values (v_r.organization_id, v_r.location_id, v_r.id, v_r.due_at,
            private.on_duty_person_ids(v_r.organization_id, v_r.location_id, v_r.due_at))
    on conflict (run_id) do nothing
    returning * into v_ca;
    continue when v_ca.id is null;
    if public.consume_rate_limit('checklist.missed', v_r.organization_id::text || ':' || v_r.location_id::text,
                                 private.max_missed_log_events_per_hour(), 3600) then
      v_ev := private.emit_event(
        v_r.organization_id, v_r.location_id, 'checklist.missed', 'checklist_runs', v_r.id,
        jsonb_build_object('run_id', v_r.id, 'location_id', v_r.location_id, 'due_at', v_r.due_at,
                           'anchor_at', v_r.due_at));
      update public.checklist_missed_alerts a set event_id = v_ev where a.id = v_ca.id;
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end;
$$;

-- What a reading.out_of_range, reading.missed or checklist.missed event is about (same organization as
-- the event): the location's name and time zone, the reading type's (or the checklist's) name and the
-- time (taken, expected or due). Never a value, a note or a person.
create function public.worker_reading_for_event(p_event_id uuid)
returns table (kind text, organization_id uuid, location_id uuid, location_name text, location_timezone text,
               subject_name text, at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select 'out_of_range'::text, r.organization_id, r.location_id, l.name, l.timezone, t.name, r.taken_at
  from public.outbox_events e
  join public.readings r on r.id = e.entity_id and r.organization_id = e.organization_id
  join public.reading_types t on t.id = r.reading_type_id and t.organization_id = r.organization_id
  join public.locations l on l.id = r.location_id and l.organization_id = r.organization_id
  where e.id = p_event_id and e.type = 'reading.out_of_range' and e.entity_table = 'readings'
  union all
  select 'missed'::text, m.organization_id, m.location_id, l.name, l.timezone, t.name, m.slot_at
  from public.outbox_events e
  join public.reading_missed_slots m on m.id = e.entity_id and m.organization_id = e.organization_id
  join public.reading_types t on t.id = m.reading_type_id and t.organization_id = m.organization_id
  join public.locations l on l.id = m.location_id and l.organization_id = m.organization_id
  where e.id = p_event_id and e.type = 'reading.missed' and e.entity_table = 'reading_missed_slots'
  union all
  select 'checklist_missed'::text, r.organization_id, r.location_id, l.name, l.timezone, ft.name, r.due_at
  from public.outbox_events e
  join public.checklist_runs r on r.id = e.entity_id and r.organization_id = e.organization_id
  join public.form_template_versions fv on fv.id = r.template_version_id and fv.organization_id = r.organization_id
  join public.form_templates ft on ft.id = fv.template_id and ft.organization_id = r.organization_id
  join public.locations l on l.id = r.location_id and l.organization_id = r.organization_id
  where e.id = p_event_id and e.type = 'checklist.missed' and e.entity_table = 'checklist_runs';
end;
$$;

-- Who to tell (one row per person; active, non-archived members with the admin level at the location,
-- so a module turned off there tells nobody):
--   reading.out_of_range  'readings_admin': the readings admins at the location, the person who took
--                         it excluded; nobody for a reading that is not out of range or was held back
--                         (events_capped)
--   reading.missed        'readings_admin': the readings admins at the location while the slot is
--                         still missed (no reading covers it), the type is active and not archived
--   checklist.missed      'checklists_admin': the checklists admins at the location while the run is missed
create function public.worker_reading_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_r public.readings%rowtype;
  v_m public.reading_missed_slots%rowtype;
  v_t public.reading_types%rowtype;
  v_c public.checklist_runs%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found then
    return;
  end if;
  if v_ev.type = 'reading.out_of_range' and v_ev.entity_table = 'readings' then
    select * into v_r from public.readings r where r.id = v_ev.entity_id and r.organization_id = v_ev.organization_id;
    if not found or not v_r.out_of_range or v_r.events_capped then
      return;
    end if;
    return query
    select x, 'readings_admin'::text
    from private.staffing_location_people(v_r.organization_id, v_r.location_id, 'readings', 'admin') x
    where x <> v_r.taken_by_person_id
    order by x;
    return;
  end if;
  if v_ev.type = 'reading.missed' and v_ev.entity_table = 'reading_missed_slots' then
    select * into v_m from public.reading_missed_slots m where m.id = v_ev.entity_id and m.organization_id = v_ev.organization_id;
    if not found then
      return;
    end if;
    select * into v_t from public.reading_types t where t.id = v_m.reading_type_id and t.organization_id = v_m.organization_id;
    if not found or v_t.status <> 'active' or v_t.archived_at is not null
       or private.reading_slot_covered(v_t.id, v_t.organization_id, v_m.slot_at, v_t.grace_minutes) then
      return;
    end if;
    return query
    select x, 'readings_admin'::text
    from private.staffing_location_people(v_m.organization_id, v_m.location_id, 'readings', 'admin') x
    order by x;
    return;
  end if;
  if v_ev.type = 'checklist.missed' and v_ev.entity_table = 'checklist_runs' then
    select * into v_c from public.checklist_runs r where r.id = v_ev.entity_id and r.organization_id = v_ev.organization_id;
    if not found or v_c.status <> 'missed' then
      return;
    end if;
    return query
    select x, 'checklists_admin'::text
    from private.staffing_location_people(v_c.organization_id, v_c.location_id, 'checklists', 'admin') x
    order by x;
  end if;
end;
$$;

revoke all on function
  public.flag_missed_readings(integer),
  public.worker_reading_for_event(uuid),
  public.worker_reading_recipients(uuid)
from public, anon, authenticated;
grant execute on function
  public.flag_missed_readings(integer),
  public.worker_reading_for_event(uuid),
  public.worker_reading_recipients(uuid)
to service_role;

-- ===========================================================================
-- Job schedule (20261207000100, ADR-0007): a fourteenth job for /api/cron/readings
-- HOT SPOT: the same thirteen jobs as 20261224900100 (the records re-wire), then rec-reports-readings
-- every 15 minutes at minute 3 (no other job runs at minutes 3, 18, 33 or 48).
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
    jsonb_build_object('name', 'rec-reports-retention',             'schedule', '23 7 * * *',       'path', '/api/cron/retention'),
    jsonb_build_object('name', 'rec-reports-records',               'schedule', '30 10 * * *',      'path', '/api/cron/records'),
    jsonb_build_object('name', 'rec-reports-report-emails',         'schedule', '5 11 * * *',       'path', '/api/cron/report-emails'),
    jsonb_build_object('name', 'rec-reports-billing',               'schedule', '10 7 * * *',       'path', '/api/cron/billing'),
    jsonb_build_object('name', 'rec-reports-schedule-imports',      'schedule', '37 * * * *',      'path', '/api/cron/schedule-imports'),
    -- Phase 11 (20261225000300): the missed-log watch, every 15 minutes at minute 3
    jsonb_build_object('name', 'rec-reports-readings',              'schedule', '3-59/15 * * * *', 'path', '/api/cron/readings')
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
