-- Slice 5e: timesheets, the payroll printout, a shared kiosk with PINs, and the location check at
-- clock-in (module `time_clock`, domain `time-clock`; docs/plans/timesheets-and-kiosk.md). Built with
-- the Phase 4 and 5 review lessons from the start:
--   * every write is a SECURITY DEFINER RPC (search_path '', in-body checks); tenants get SELECT
--     policies only and service_role gets no privilege on any table here (no worker reads them);
--   * clock_in / clock_out keep every 5c rule: their bodies moved into private.time_clock_do_in and
--     private.time_clock_do_out, which the phone and the kiosk both call (one place for every rule);
--   * the location check reads the phone's position once, at the tap. Raw coordinates are never
--     stored: only the result (inside / outside / unavailable), the distance and the reported
--     accuracy in whole metres. The kiosk is the real on-site control; a phone can fake a position;
--   * the kiosk has no signed-in user. Its credential is a 256-bit device token; only its sha256 is
--     kept. The kiosk functions are granted to anon only, refuse a JWT with a sub, and look the token
--     up first. A wrong PIN is a RETURNED result (never a raise), so the failure counts are kept;
--   * PINs are bcrypt hashes (pgcrypto, cost 8) in a table no API role can read; a PIN is never
--     logged and the PIN table is not audited (a hand-written audit row says "pin_set" / "pin_cleared");
--   * an approved timesheet cannot change: admin_fix_punch and admin_add_punch refuse a punch whose
--     old or new local date is in one, until an admin reopens it with a reason;
--   * per-person write limits (PT429); events carry ids and dates only (timesheet.approved,
--     timesheet.reopened); free-text reasons are redacted in the audit log;
--   * every loop and every read is bounded; refusals are 22023 in plain words (42501 for access).
--
--   time_clock_settings           one row per organization (no row = the defaults): the pay period
--                                 (weekly / biweekly from an anchor, semimonthly, monthly), the
--                                 workweek start and weekly overtime (minutes, or none).
--   time_clock_location_settings  one row per location (no row = off): the location check (off /
--                                 record / require) with the map point and the circle, and whether
--                                 phones may clock in there.
--   time_punches                  new: source 'kiosk', kiosk_id / clock_out_kiosk_id, clock_in_geo /
--                                 clock_out_geo, distances and accuracies (whole metres).
--   timesheets                    a status row per person, location and pay period (open, confirmed,
--                                 approved) with the totals frozen at approval.
--   timesheet_events              append-only: confirmed, approved, reopened (with a reason),
--                                 unconfirmed (an admin's fix changed a confirmed timesheet).
--   time_clock_pins               a person's kiosk PIN (bcrypt) and its failure counters. RLS on, no
--                                 policy, no grant: read only through the functions below.
--   time_clock_kiosks             a shared device at a location: its name, the sha256 of its token
--                                 (never granted), the failed-PIN counter and lock, revoked_at.
--
-- Pay periods and overtime (computed on read, private helpers):
--   a punch belongs to the period holding the local date of its clock-in at its location. Worked
--   minutes = floor((clock-out - clock-in) in minutes) - break. Overtime is per person, across every
--   location of the organization, per workweek (week_starts_on; local dates by each punch's zone):
--   the person's punches of the week in clock-in order, a running sum; the minutes past
--   weekly_overtime_minutes are overtime on the punch (so the location and the period) where they
--   fall. A workweek that crosses a period boundary is computed whole. Open punches count 0.
--
-- PIN rules (kiosk): 5 wrong in a row lock the person for 15 minutes; 10 wrong in 24 hours delete the
-- PIN (pin_turned_off); 20 wrong on one kiosk in an hour lock the kiosk for an hour (an admin may
-- unlock it). An unknown person, someone not on the kiosk's roster, or someone without a PIN gets
-- wrong_pin after a bcrypt check against a fixed dummy hash (same work, same answer; it counts
-- against the kiosk only).
--
-- Events (schema_version 1; ids and dates only; none is a workflow trigger):
--   timesheet.approved   timesheet_id, location_id, person_id, period_start, period_end
--   timesheet.reopened   timesheet_id, location_id, person_id, period_start, period_end

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261221000200_definer_review_fixes (the latest version), every earlier row kept, slice 5e rows added.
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
    ('time_clock_kiosk_admin', 30, 3600) -- create / revoke / unlock a kiosk, clear_time_clock_pin: 30 per hour
$$;

-- At most this many rows from timesheet_summary, time_clock_pin_people (and per location in payroll_report).
create function private.max_timesheet_rows()
returns integer language sql immutable set search_path = '' as $$ select 2000 $$;
-- At most this many people on a kiosk's roster.
create function private.max_kiosk_roster()
returns integer language sql immutable set search_path = '' as $$ select 1000 $$;
-- The kiosk's PIN rules.
create function private.pin_lock_after()
returns integer language sql immutable set search_path = '' as $$ select 5 $$;         -- wrong in a row
create function private.pin_lock_minutes()
returns integer language sql immutable set search_path = '' as $$ select 15 $$;
create function private.pin_off_after()
returns integer language sql immutable set search_path = '' as $$ select 10 $$;        -- wrong in 24 hours
create function private.kiosk_lock_after()
returns integer language sql immutable set search_path = '' as $$ select 20 $$;        -- wrong PINs on one kiosk in an hour
create function private.kiosk_lock_minutes()
returns integer language sql immutable set search_path = '' as $$ select 60 $$;
-- A fixed bcrypt (cost 8) hash of a value that is not a PIN: a wrong_pin answer for someone with no
-- PIN costs the same work as for someone with one.
create function private.time_clock_dummy_pin_hash()
returns text language sql immutable set search_path = ''
as $$ select '$2a$08$y0eGoXZqeeiqQjOYlw1gLO2muRWTfHriaO92WwcnAezztr5Dwl/zW' $$;
-- The location check: a position less accurate than this (metres) is "unavailable"; at most this much
-- of the accuracy widens the circle; the earth's mean radius (metres).
create function private.geo_max_accuracy_m()
returns integer language sql immutable set search_path = '' as $$ select 1000 $$;
create function private.geo_accuracy_allowance_m()
returns integer language sql immutable set search_path = '' as $$ select 100 $$;
create function private.geo_earth_radius_m()
returns double precision language sql immutable set search_path = '' as $$ select 6371008.8::double precision $$;

revoke all on function
  private.max_timesheet_rows(),
  private.max_kiosk_roster(),
  private.pin_lock_after(),
  private.pin_lock_minutes(),
  private.pin_off_after(),
  private.kiosk_lock_after(),
  private.kiosk_lock_minutes(),
  private.time_clock_dummy_pin_hash(),
  private.geo_max_accuracy_m(),
  private.geo_accuracy_allowance_m(),
  private.geo_earth_radius_m()
from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- time_clock_settings -------------------------------------------------------------------
create table public.time_clock_settings (
  organization_id uuid primary key references public.organizations (id) on delete cascade,
  pay_period_kind text not null default 'biweekly'
    check (pay_period_kind in ('weekly', 'biweekly', 'semimonthly', 'monthly')),
  pay_period_anchor date not null default date '2026-01-04',  -- the first day of any one period (weekly, biweekly)
  week_starts_on integer not null default 0 check (week_starts_on between 0 and 6),  -- 0 = Sunday
  weekly_overtime_minutes integer default 2400
    check (weekly_overtime_minutes is null or weekly_overtime_minutes between 60 and 10080),  -- null: no overtime
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- time_clock_location_settings ----------------------------------------------------------
create table public.time_clock_location_settings (
  location_id uuid primary key,
  organization_id uuid not null references public.organizations (id) on delete cascade,
  geo_mode text not null default 'off' check (geo_mode in ('off', 'record', 'require')),
  latitude numeric(9, 6) check (latitude between -90 and 90),     -- the location's map point (not a person's)
  longitude numeric(9, 6) check (longitude between -180 and 180),
  radius_m integer not null default 150 check (radius_m between 25 and 5000),
  phone_clock_in boolean not null default true,  -- false: clock in at a kiosk only (clock-out from a phone still works)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint time_clock_location_settings_point check ((latitude is null) = (longitude is null)),
  constraint time_clock_location_settings_point_needed check (geo_mode = 'off' or latitude is not null),
  foreign key (location_id, organization_id) references public.locations (id, organization_id)
);
create index time_clock_location_settings_org_idx on public.time_clock_location_settings (organization_id, location_id);

-- time_clock_kiosks -----------------------------------------------------------------------
create table public.time_clock_kiosks (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  name text not null check (char_length(name) between 1 and 100 and name = btrim(name)),
  token_hash bytea not null unique check (octet_length(token_hash) = 32),  -- sha256 of the device token; never granted
  created_by_person_id uuid not null,
  last_used_at timestamptz,
  failed_pins_window_start timestamptz,
  failed_pins_count integer not null default 0 check (failed_pins_count >= 0),
  locked_until timestamptz,
  revoked_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create index time_clock_kiosks_location_idx on public.time_clock_kiosks (organization_id, location_id);
create index time_clock_kiosks_created_by_idx on public.time_clock_kiosks (created_by_person_id, organization_id);

-- time_punches: kiosk and location-check columns ------------------------------------------
alter table public.time_punches drop constraint time_punches_source_check;
alter table public.time_punches add constraint time_punches_source_check check (source in ('app', 'admin_fix', 'kiosk'));
alter table public.time_punches
  add column kiosk_id uuid,                 -- the kiosk of the clock-in (source kiosk)
  add column clock_out_kiosk_id uuid,       -- the kiosk of the clock-out, if any
  add column clock_in_geo text not null default 'not_checked'
    check (clock_in_geo in ('not_checked', 'inside', 'outside', 'unavailable', 'kiosk')),
  add column clock_out_geo text
    check (clock_out_geo in ('not_checked', 'inside', 'outside', 'unavailable', 'kiosk')),
  add column clock_in_distance_m integer check (clock_in_distance_m between 0 and 100000),
  add column clock_in_accuracy_m integer check (clock_in_accuracy_m between 0 and 100000),
  add column clock_out_distance_m integer check (clock_out_distance_m between 0 and 100000),
  add column clock_out_accuracy_m integer check (clock_out_accuracy_m between 0 and 100000);
alter table public.time_punches
  add constraint time_punches_kiosk check (
    source <> 'kiosk' or (client_submission_id is not null and created_by_person_id is null and kiosk_id is not null)),
  add constraint time_punches_kiosk_source check (kiosk_id is null or source = 'kiosk'),
  add constraint time_punches_out_geo check (clock_out_geo is null or clock_out_at is not null),
  add constraint time_punches_out_kiosk check (clock_out_kiosk_id is null or clock_out_at is not null),
  add constraint time_punches_in_distance check (clock_in_distance_m is null or clock_in_geo in ('inside', 'outside')),
  add constraint time_punches_out_distance check (clock_out_distance_m is null or clock_out_geo in ('inside', 'outside')),
  add foreign key (kiosk_id, organization_id, location_id)
    references public.time_clock_kiosks (id, organization_id, location_id),
  add foreign key (clock_out_kiosk_id, organization_id, location_id)
    references public.time_clock_kiosks (id, organization_id, location_id);
create index time_punches_kiosk_idx on public.time_punches (kiosk_id, organization_id, location_id) where kiosk_id is not null;
create index time_punches_out_kiosk_idx on public.time_punches (clock_out_kiosk_id, organization_id, location_id)
  where clock_out_kiosk_id is not null;

-- timesheets ------------------------------------------------------------------------------
create table public.timesheets (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  person_id uuid not null,
  period_start date not null,
  period_end date not null,                 -- inclusive
  status text not null default 'open' check (status in ('open', 'confirmed', 'approved')),
  confirmed_at timestamptz,
  approved_at timestamptz,
  approved_by_person_id uuid,
  -- frozen at approval
  worked_minutes integer check (worked_minutes >= 0),
  break_minutes integer check (break_minutes >= 0),
  regular_minutes integer check (regular_minutes >= 0),
  overtime_minutes integer check (overtime_minutes >= 0),
  punch_count integer check (punch_count >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (person_id, location_id, period_start),
  constraint timesheets_period check (period_end >= period_start and period_end - period_start <= 31),
  constraint timesheets_open check (status <> 'open' or (confirmed_at is null and approved_at is null
    and approved_by_person_id is null and worked_minutes is null and break_minutes is null and regular_minutes is null
    and overtime_minutes is null and punch_count is null)),
  constraint timesheets_confirmed check (status <> 'confirmed' or (confirmed_at is not null and approved_at is null
    and approved_by_person_id is null and worked_minutes is null and punch_count is null)),
  constraint timesheets_approved check (status <> 'approved' or (approved_at is not null and approved_by_person_id is not null
    and worked_minutes is not null and break_minutes is not null and regular_minutes is not null
    and overtime_minutes is not null and punch_count is not null)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (person_id, organization_id) references public.people (id, organization_id),
  foreign key (approved_by_person_id, organization_id) references public.people (id, organization_id),
  -- One person's timesheets at a location never overlap (a pay period change cannot count a day
  -- twice). Built-in daterange only (no custom range type).
  constraint timesheets_no_overlap exclude using gist (
    organization_id with =,
    person_id with =,
    location_id with =,
    daterange(period_start, period_end, '[]') with &&)
);
create index timesheets_location_idx on public.timesheets (organization_id, location_id, period_start);
create index timesheets_person_idx on public.timesheets (person_id, organization_id);
create index timesheets_approved_by_idx on public.timesheets (approved_by_person_id, organization_id)
  where approved_by_person_id is not null;

-- timesheet_events ----------------------------------------------------------------------
-- Append-only. reason: required for reopened (1 to 500 characters), null otherwise.
create table public.timesheet_events (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  timesheet_id uuid not null,
  kind text not null check (kind in ('confirmed', 'approved', 'reopened', 'unconfirmed')),
  reason text check (char_length(reason) between 1 and 500 and reason = btrim(reason)),
  actor_person_id uuid not null,            -- who (for unconfirmed: the admin whose fix changed it)
  at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint timesheet_events_reason check ((kind = 'reopened') = (reason is not null)),
  foreign key (timesheet_id, organization_id, location_id)
    references public.timesheets (id, organization_id, location_id) on delete cascade,
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (actor_person_id, organization_id) references public.people (id, organization_id)
);
create index timesheet_events_timesheet_idx on public.timesheet_events (timesheet_id, organization_id, location_id, at);
create index timesheet_events_location_idx on public.timesheet_events (organization_id, location_id);
create index timesheet_events_actor_idx on public.timesheet_events (actor_person_id, organization_id);

-- time_clock_pins -------------------------------------------------------------------------
-- No API role reads this table (RLS on, no policy, no grant). Not audited: a hand-written audit row
-- records pin_set / pin_cleared without the hash.
create table public.time_clock_pins (
  organization_id uuid not null references public.organizations (id) on delete cascade,
  person_id uuid not null,
  pin_hash text not null check (pin_hash like '$2a$%'),
  failed_count integer not null default 0 check (failed_count >= 0),       -- wrong in a row
  locked_until timestamptz,
  day_failed_count integer not null default 0 check (day_failed_count >= 0),
  day_window_start timestamptz,
  set_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (organization_id, person_id),
  foreign key (person_id, organization_id) references public.people (id, organization_id) on delete cascade
);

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
      and c.relname in ('time_clock_settings', 'time_clock_location_settings', 'time_clock_kiosks', 'timesheets',
                        'timesheet_events', 'time_clock_pins')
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
create trigger time_clock_settings_timestamps before insert or update on public.time_clock_settings
  for each row execute function private.tg_set_timestamps();
create trigger time_clock_settings_immutable before update on public.time_clock_settings
  for each row execute function private.tg_immutable_columns('organization_id');
create trigger time_clock_location_settings_timestamps before insert or update on public.time_clock_location_settings
  for each row execute function private.tg_set_timestamps();
create trigger time_clock_location_settings_immutable before update on public.time_clock_location_settings
  for each row execute function private.tg_immutable_columns('location_id', 'organization_id');
create trigger time_clock_kiosks_timestamps before insert or update on public.time_clock_kiosks
  for each row execute function private.tg_set_timestamps();
create trigger time_clock_kiosks_immutable before update on public.time_clock_kiosks
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'token_hash', 'created_by_person_id');
-- time_punches: the kiosk of a clock-in is immutable too (same trigger, one more column).
drop trigger time_punches_immutable on public.time_punches;
create trigger time_punches_immutable before update on public.time_punches
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'person_id', 'source', 'client_submission_id', 'created_by_person_id',
    'kiosk_id');
create trigger timesheets_timestamps before insert or update on public.timesheets
  for each row execute function private.tg_set_timestamps();
create trigger timesheets_immutable before update on public.timesheets
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'person_id',
                                                             'period_start');
create trigger timesheet_events_timestamps before insert on public.timesheet_events
  for each row execute function private.tg_set_timestamps();
create trigger timesheet_events_immutable before update on public.timesheet_events
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'timesheet_id');
-- History is written once, inside the RPCs. UPDATE, DELETE and TRUNCATE raise for every role, the
-- owner included; a DELETE passes only as the cascade of deleting the timesheet (or its organization).
create trigger timesheet_events_append_only before update or delete on public.timesheet_events
  for each row execute function private.tg_append_only('public.timesheets', 'timesheet_id');
create trigger timesheet_events_append_only_truncate before truncate on public.timesheet_events
  for each statement execute function private.tg_append_only();
create trigger time_clock_pins_timestamps before insert or update on public.time_clock_pins
  for each row execute function private.tg_set_timestamps();
create trigger time_clock_pins_immutable before update on public.time_clock_pins
  for each row execute function private.tg_immutable_columns('organization_id', 'person_id');
-- Not audited, but no TRUNCATE either (the guard every audited table has).
create trigger zz_audit_no_truncate before truncate on public.time_clock_pins
  for each statement execute function private.tg_audit_no_truncate();

-- Audit. The reopen reason is free text and the token hash a credential: redacted. time_clock_pins
-- is not audited (see above).
do $$
begin
  perform private.enable_audit('public.time_clock_settings', 'organization_id');
  perform private.enable_audit('public.time_clock_location_settings', 'location_id');
  perform private.enable_audit('public.time_clock_kiosks', 'id', array['token_hash']);
  perform private.enable_audit('public.timesheets');
  perform private.enable_audit('public.timesheet_events', 'id', array['reason']);
end;
$$;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.time_clock_settings enable row level security;
alter table public.time_clock_location_settings enable row level security;
alter table public.time_clock_kiosks enable row level security;
alter table public.timesheets enable row level security;
alter table public.timesheet_events enable row level security;
alter table public.time_clock_pins enable row level security;

-- The pay period settings: anyone with time_clock >= view somewhere in the organization.
create policy time_clock_settings_select on public.time_clock_settings for select to authenticated
  using (private.has_permission_anywhere(organization_id, 'time_clock', 'view'));
-- A location's check settings (with its map point): time_clock admins there. Staff read the mode
-- through time_clock_location_settings_get (no map point).
create policy time_clock_location_settings_select on public.time_clock_location_settings for select to authenticated
  using (public.has_permission(organization_id, location_id, 'time_clock', 'admin'));
-- Kiosks: time_clock admins at the location (token_hash is not granted to anyone).
create policy time_clock_kiosks_select on public.time_clock_kiosks for select to authenticated
  using (public.has_permission(organization_id, location_id, 'time_clock', 'admin'));
-- Your own timesheets (time_clock >= view at the location); a time_clock admin there reads all.
create policy timesheets_select on public.timesheets for select to authenticated
  using (public.has_permission(organization_id, location_id, 'time_clock', 'admin')
         or (person_id in (select private.my_person_ids())
             and public.has_permission(organization_id, location_id, 'time_clock', 'view')));
create policy timesheet_events_select on public.timesheet_events for select to authenticated
  using (public.has_permission(organization_id, location_id, 'time_clock', 'admin')
         or (public.has_permission(organization_id, location_id, 'time_clock', 'view')
             and exists (select 1 from public.timesheets t
                         where t.id = timesheet_id and t.organization_id = timesheet_events.organization_id
                           and t.person_id in (select private.my_person_ids()))));
-- time_clock_pins: no policy at all (deny by default).

revoke all on table public.time_clock_settings, public.time_clock_location_settings, public.time_clock_kiosks,
  public.timesheets, public.timesheet_events, public.time_clock_pins
from public, anon, authenticated, service_role;
-- Reads only, for signed-in people. service_role holds nothing on these tables. Every write is an RPC.
grant select on table public.time_clock_settings, public.time_clock_location_settings, public.timesheets,
  public.timesheet_events to authenticated;
grant select (id, organization_id, location_id, name, created_by_person_id, last_used_at, failed_pins_window_start,
              failed_pins_count, locked_until, revoked_at, created_at, updated_at)
  on public.time_clock_kiosks to authenticated;

-- ===========================================================================
-- Helpers: settings, pay periods, worked minutes, the location check
-- ===========================================================================

-- The organization's settings row, or the defaults (organization_id set, timestamps null).
create function private.time_clock_settings_for(p_organization_id uuid)
returns public.time_clock_settings
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v public.time_clock_settings%rowtype;
begin
  select * into v from public.time_clock_settings s where s.organization_id = p_organization_id;
  if not found then
    v.organization_id := p_organization_id;
    v.pay_period_kind := 'biweekly';
    v.pay_period_anchor := date '2026-01-04';
    v.week_starts_on := 0;
    v.weekly_overtime_minutes := 2400;
  end if;
  return v;
end;
$$;

-- The pay period of a kind holding p_date: weekly and biweekly count from p_anchor; semimonthly is
-- the 1st to the 15th and the 16th to the month's end; monthly the calendar month.
create function private.pay_period_of(p_kind text, p_anchor date, p_date date)
returns table (starts_on date, ends_on date)
language sql
immutable
set search_path = ''
as $$
  select x.s, x.e from (
    select case p_kind
             when 'weekly' then p_anchor + 7 * floor((p_date - p_anchor)::numeric / 7)::integer
             when 'biweekly' then p_anchor + 14 * floor((p_date - p_anchor)::numeric / 14)::integer
             when 'semimonthly' then date_trunc('month', p_date::timestamp)::date + case when extract(day from p_date) <= 15 then 0 else 15 end
             else date_trunc('month', p_date::timestamp)::date end as s,
           case p_kind
             when 'weekly' then p_anchor + 7 * floor((p_date - p_anchor)::numeric / 7)::integer + 6
             when 'biweekly' then p_anchor + 14 * floor((p_date - p_anchor)::numeric / 14)::integer + 13
             when 'semimonthly' then case when extract(day from p_date) <= 15 then date_trunc('month', p_date::timestamp)::date + 14
                                          else (date_trunc('month', p_date::timestamp) + interval '1 month')::date - 1 end
             else (date_trunc('month', p_date::timestamp) + interval '1 month')::date - 1 end as e
  ) x
$$;

-- The organization's pay period holding p_date.
create function private.time_clock_period(p_organization_id uuid, p_date date)
returns table (starts_on date, ends_on date)
language sql
stable
security definer
set search_path = ''
as $$
  select p.starts_on, p.ends_on
  from private.time_clock_settings_for(p_organization_id) s,
       private.pay_period_of(s.pay_period_kind, s.pay_period_anchor, p_date) p
$$;

-- A usable date: not null, finite, 2000 to 2100.
create function private.time_clock_date_ok(p_date date)
returns boolean
language sql
immutable
set search_path = ''
as $$ select p_date is not null and isfinite(p_date) and p_date between date '2000-01-01' and date '2100-12-31' $$;

-- The end of the pay period that starts on p_period_start; 22023 'that is not the start of a pay
-- period' otherwise.
create function private.timesheet_period_end(p_organization_id uuid, p_period_start date)
returns date
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_s date;
  v_e date;
begin
  if not private.time_clock_date_ok(p_period_start) then
    raise exception 'that is not the start of a pay period' using errcode = 'invalid_parameter_value';
  end if;
  select p.starts_on, p.ends_on into v_s, v_e from private.time_clock_period(p_organization_id, p_period_start) p;
  if v_s is distinct from p_period_start then
    -- Not a start under the current settings: a confirmed or approved timesheet kept from earlier
    -- settings still names its own period (so it can be read and reopened after a settings change).
    select max(t.period_end) into v_e from public.timesheets t
    where t.organization_id = p_organization_id and t.period_start = p_period_start
      and t.status in ('confirmed', 'approved');
    if v_e is null then
      raise exception 'that is not the start of a pay period' using errcode = 'invalid_parameter_value';
    end if;
  end if;
  return v_e;
end;
$$;

-- The first day of the workweek holding p_date (p_week_starts_on: 0 = Sunday).
create function private.time_clock_week_start(p_date date, p_week_starts_on integer)
returns date
language sql
immutable
set search_path = ''
as $$ select p_date - ((extract(dow from p_date)::integer - p_week_starts_on + 7) % 7) $$;

-- Worked minutes of a punch: whole minutes (seconds dropped once) less the break; 0 while open.
create function private.time_clock_worked_minutes(p_in timestamptz, p_out timestamptz, p_break integer)
returns integer
language sql
immutable
set search_path = ''
as $$
  select case when p_out is null then 0
              else floor(extract(epoch from p_out - p_in) / 60)::integer - coalesce(p_break, 0) end
$$;

-- A person's punches whose local date (the punch location's zone, by clock-in) is p_from to p_to, with
-- worked and overtime minutes. Overtime: every punch of the person in the organization in the
-- workweeks that hold p_from..p_to, in clock-in order per workweek, running sum of worked minutes;
-- the minutes past the weekly limit are overtime on the punch where they fall. Callers bound the
-- range (a pay period: at most 31 days); at most 5000 punches are read.
create function private.time_clock_person_punches(p_organization_id uuid, p_person_id uuid, p_from date, p_to date)
returns table (punch_id uuid, location_id uuid, local_date date, clock_in_at timestamptz, clock_out_at timestamptz,
               break_minutes integer, worked_minutes integer, overtime_minutes integer, is_open boolean,
               shift_id uuid, source text, kiosk_id uuid, clock_in_geo text, clock_out_geo text,
               clock_in_distance_m integer, clock_out_distance_m integer, edited boolean, off_site boolean)
language sql
stable
security definer
set search_path = ''
as $$
  with s as (
    select st.week_starts_on as wso, st.weekly_overtime_minutes as ot,
           private.time_clock_week_start(p_from, st.week_starts_on) as ws,
           private.time_clock_week_start(p_to, st.week_starts_on) + 6 as we
    from private.time_clock_settings_for(p_organization_id) st
  ),
  c as (
    select p.*, (p.clock_in_at at time zone l.timezone)::date as d
    from s, public.time_punches p
    join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
    where p.organization_id = p_organization_id and p.person_id = p_person_id
      and p.clock_in_at >= (s.ws::timestamp at time zone 'UTC') - interval '48 hours'
      and p.clock_in_at < ((s.we + 1)::timestamp at time zone 'UTC') + interval '48 hours'
    order by p.clock_in_at, p.id
    limit 5000
  ),
  w as (
    select c.*, private.time_clock_worked_minutes(c.clock_in_at, c.clock_out_at, c.break_minutes) as worked,
           private.time_clock_week_start(c.d, s.wso) as wk
    from c, s
    where c.d between s.ws and s.we
  ),
  r as (
    select w.*, sum(w.worked) over (partition by w.wk order by w.clock_in_at, w.id
                                    rows between unbounded preceding and current row) as cum
    from w
  )
  select r.id, r.location_id, r.d, r.clock_in_at, r.clock_out_at, r.break_minutes, r.worked,
         case when s.ot is null then 0 else greatest(0, least(r.worked, r.cum - s.ot))::integer end,
         r.clock_out_at is null, r.shift_id, r.source, r.kiosk_id, r.clock_in_geo, r.clock_out_geo,
         r.clock_in_distance_m, r.clock_out_distance_m,
         exists (select 1 from public.time_punch_edits e where e.punch_id = r.id and e.organization_id = r.organization_id),
         coalesce(r.clock_in_geo = 'outside' or r.clock_out_geo = 'outside', false)
  from r, s
  where r.d between p_from and p_to
  order by r.clock_in_at, r.id
$$;

-- The location check for a position reported at a tap (§5 of the plan). Never stores or returns the
-- position: the result, the distance (whole metres, at most 100000) and the accuracy (whole metres).
--   no settings row or geo_mode off      not_checked (nothing kept)
--   no position, out of range, accuracy missing or above 1000 m     unavailable
--   distance <= radius + least(accuracy, 100)     inside, else outside
create function private.time_clock_geo(p_location_id uuid, p_latitude double precision, p_longitude double precision,
                                       p_accuracy_m double precision)
returns table (geo text, distance_m integer, accuracy_m integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_s public.time_clock_location_settings%rowtype;
  v_lat double precision;
  v_lng double precision;
  v_d double precision;
begin
  select * into v_s from public.time_clock_location_settings s where s.location_id = p_location_id;
  if not found or v_s.geo_mode = 'off' then
    return query select 'not_checked'::text, null::integer, null::integer;
    return;
  end if;
  -- NaN and +/-Infinity fail these range tests too.
  if p_latitude is null or p_longitude is null or p_accuracy_m is null
     or not (p_latitude between -90 and 90) or not (p_longitude between -180 and 180)
     or not (p_accuracy_m between 0 and private.geo_max_accuracy_m()) then
    return query select 'unavailable'::text, null::integer,
                        case when p_accuracy_m between 0 and 100000 then round(p_accuracy_m)::integer end;
    return;
  end if;
  v_lat := v_s.latitude::double precision;
  v_lng := v_s.longitude::double precision;
  v_d := 2 * private.geo_earth_radius_m() * asin(least(1::double precision, sqrt(
           power(sin(radians(p_latitude - v_lat) / 2), 2)
           + cos(radians(v_lat)) * cos(radians(p_latitude)) * power(sin(radians(p_longitude - v_lng) / 2), 2))));
  return query
  select case when v_d <= v_s.radius_m + least(p_accuracy_m, private.geo_accuracy_allowance_m()::double precision)
              then 'inside' else 'outside' end,
         least(round(v_d), 100000)::integer,
         round(p_accuracy_m)::integer;
end;
$$;

-- The write limit of a punch: the phone's is the caller's (private.enforce_write_limit); the kiosk
-- has no user, so the same time_clock_punch limit is kept per person.
create function private.time_clock_punch_limit(p_person_id uuid, p_source text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_max integer;
  v_window integer;
begin
  if p_source = 'kiosk' then
    select w.max_hits, w.window_seconds into v_max, v_window from private.write_limits() w where w.action = 'time_clock_punch';
    if not public.consume_rate_limit('write.time_clock_punch', 'kiosk-person:' || p_person_id::text, v_max, v_window) then
      raise exception 'slow down' using errcode = 'PT429',
        hint = 'Too many changes in a short time. Wait a few minutes and try again.';
    end if;
  else
    perform private.enforce_write_limit('time_clock_punch');
  end if;
end;
$$;

revoke all on function
  private.time_clock_settings_for(uuid),
  private.pay_period_of(text, date, date),
  private.time_clock_period(uuid, date),
  private.time_clock_date_ok(date),
  private.timesheet_period_end(uuid, date),
  private.time_clock_week_start(date, integer),
  private.time_clock_worked_minutes(timestamptz, timestamptz, integer),
  private.time_clock_person_punches(uuid, uuid, date, date),
  private.time_clock_geo(uuid, double precision, double precision, double precision),
  private.time_clock_punch_limit(uuid, text)
from public, anon, authenticated;

-- ===========================================================================
-- Clock in and out: the shared bodies (phone and kiosk)
-- ===========================================================================

-- Clock p_person_id in at location p_l now. The caller has already checked who may: the phone path
-- through private.time_clock_me (time_clock >= edit, the caller's own person), the kiosk path through
-- the token, the module switch, the roster and the PIN. Every 5c rule of clock_in, in its order:
-- the submission id (required; a replay for the same location gives the first punch back, nothing
-- written, no write limit spent), the write limit, an archived location, the per-person lock, one
-- open punch ('you are already clocked in at <location>'), no overlap, the shift link (p_shift_id,
-- else the nearest current or starting-soon shift). Plus, from 5e:
--   p_source 'app':   phone_clock_in false at the location -> 'clock in at the kiosk here'; the
--                     location check (private.time_clock_geo): with geo_mode require, unavailable ->
--                     'turn on location to clock in here', outside -> 'you need to be at <location> to
--                     clock in'; record stores and never refuses.
--   p_source 'kiosk': kiosk_id, clock_in_geo 'kiosk'; phone_clock_in and the position are ignored.
create function private.time_clock_do_in(
  p_l public.locations, p_person_id uuid, p_shift_id uuid, p_client_submission_id uuid, p_source text,
  p_kiosk_id uuid, p_latitude double precision, p_longitude double precision, p_accuracy_m double precision)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_prev uuid;
  v_shift uuid;
  v_now timestamptz := now();
  v_p public.time_punches%rowtype;
  v_open text;
  v_ls public.time_clock_location_settings%rowtype;
  v_geo text;
  v_dist integer;
  v_acc integer;
begin
  if p_l.id is null or p_person_id is null or p_source is null or p_source not in ('app', 'kiosk')
     or (p_source = 'kiosk') <> (p_kiosk_id is not null) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a punch needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  v_prev := private.clock_in_replay(p_person_id, p_client_submission_id, p_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.time_clock_punch_limit(p_person_id, p_source);
  if p_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_source = 'app' then
    select * into v_ls from public.time_clock_location_settings s where s.location_id = p_l.id;
    if v_ls.location_id is not null and not v_ls.phone_clock_in then
      raise exception 'clock in at the kiosk here' using errcode = 'invalid_parameter_value';
    end if;
    select g.geo, g.distance_m, g.accuracy_m into v_geo, v_dist, v_acc
    from private.time_clock_geo(p_l.id, p_latitude, p_longitude, p_accuracy_m) g;
    if v_ls.geo_mode = 'require' and v_geo = 'unavailable' then
      raise exception 'turn on location to clock in here' using errcode = 'invalid_parameter_value';
    end if;
    if v_ls.geo_mode = 'require' and v_geo = 'outside' then
      raise exception 'you need to be at % to clock in', p_l.name using errcode = 'invalid_parameter_value';
    end if;
  else
    v_geo := 'kiosk';
  end if;

  perform private.lock_time_clock_person(p_person_id);
  -- A concurrent retry with the same submission id may have won while this waited for the lock.
  v_prev := private.clock_in_replay(p_person_id, p_client_submission_id, p_l.id);
  if v_prev is not null then
    return v_prev;
  end if;
  select l.name into v_open
  from public.time_punches p join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
  where p.person_id = p_person_id and p.clock_out_at is null;
  if found then
    raise exception 'you are already clocked in at %', v_open using errcode = 'invalid_parameter_value';
  end if;
  if private.time_punch_overlaps(p_l.organization_id, p_person_id, v_now, null, null) then
    raise exception 'that overlaps another punch' using errcode = 'invalid_parameter_value';
  end if;

  if p_shift_id is not null then
    select s.id into v_shift
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    where s.id = p_shift_id and s.organization_id = p_l.organization_id and s.location_id = p_l.id
      and s.assigned_person_id = p_person_id and s.status = 'scheduled' and sc.status = 'published'
      and s.starts_at <= v_now + make_interval(mins => private.time_clock_link_minutes()) and s.ends_at > v_now;
    if v_shift is null then
      raise exception 'that is not your shift here' using errcode = 'invalid_parameter_value';
    end if;
  else
    select s.id into v_shift
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    where s.organization_id = p_l.organization_id and s.location_id = p_l.id and s.assigned_person_id = p_person_id
      and s.status = 'scheduled' and sc.status = 'published'
      and s.starts_at <= v_now + make_interval(mins => private.time_clock_link_minutes()) and s.ends_at > v_now
    order by abs(extract(epoch from s.starts_at - v_now)), s.starts_at, s.id
    limit 1;
  end if;

  begin
    insert into public.time_punches (organization_id, location_id, person_id, shift_id, clock_in_at, source,
                                     client_submission_id, kiosk_id, clock_in_geo, clock_in_distance_m,
                                     clock_in_accuracy_m)
    values (p_l.organization_id, p_l.id, p_person_id, v_shift, v_now, p_source, p_client_submission_id, p_kiosk_id,
            v_geo, v_dist, v_acc)
    returning * into v_p;
  exception when unique_violation or exclusion_violation then
    v_prev := private.clock_in_replay(p_person_id, p_client_submission_id, p_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'you are already clocked in' using errcode = 'invalid_parameter_value';
  end;
  return v_p.id;
end;
$$;

-- Close the open punch p_punch_id now. The caller has already checked who may close it and handled a
-- replay seen before the lock. Every 5c rule of clock_out, in its order: the write limit, the break
-- (0 to 480), the per-person lock, a concurrent replay ('you are not clocked in' when someone else
-- closed it), at most 24 hours ('this punch is over 24 hours long; ask a manager to fix it'), the
-- break shorter than the time worked. Plus clock_out_geo: 'kiosk' (p_source kiosk, with
-- clock_out_kiosk_id) or the location check of the phone's position (recorded, never refused).
create function private.time_clock_do_out(
  p_punch_id uuid, p_break_minutes integer, p_client_submission_id uuid, p_source text, p_kiosk_id uuid,
  p_latitude double precision, p_longitude double precision, p_accuracy_m double precision)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p public.time_punches%rowtype;
  v_now timestamptz := now();
  v_geo text;
  v_dist integer;
  v_acc integer;
begin
  select * into v_p from public.time_punches p where p.id = p_punch_id;
  if not found or p_source is null or p_source not in ('app', 'kiosk') or (p_source = 'kiosk') <> (p_kiosk_id is not null) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a punch needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  perform private.time_clock_punch_limit(v_p.person_id, p_source);
  if p_break_minutes is null or p_break_minutes not between 0 and 480 then
    raise exception 'a break is 0 to 480 minutes' using errcode = 'invalid_parameter_value';
  end if;
  perform private.lock_time_clock_person(v_p.person_id);
  select * into v_p from public.time_punches p where p.id = v_p.id for update;
  if v_p.clock_out_at is not null then
    -- A concurrent retry with the same submission id closed it while this waited.
    if v_p.clock_out_submission_id = p_client_submission_id then
      return v_p.id;
    end if;
    raise exception 'you are not clocked in' using errcode = 'invalid_parameter_value';
  end if;
  if v_now > v_p.clock_in_at + interval '24 hours' then
    raise exception 'this punch is over 24 hours long; ask a manager to fix it' using errcode = 'invalid_parameter_value';
  end if;
  if make_interval(mins => p_break_minutes) >= v_now - v_p.clock_in_at then
    raise exception 'the break must be shorter than the time worked' using errcode = 'invalid_parameter_value';
  end if;
  if p_source = 'kiosk' then
    v_geo := 'kiosk';
  else
    select g.geo, g.distance_m, g.accuracy_m into v_geo, v_dist, v_acc
    from private.time_clock_geo(v_p.location_id, p_latitude, p_longitude, p_accuracy_m) g;
  end if;
  begin
    update public.time_punches p
    set clock_out_at = v_now, break_minutes = p_break_minutes, clock_out_submission_id = p_client_submission_id,
        clock_out_kiosk_id = p_kiosk_id, clock_out_geo = v_geo, clock_out_distance_m = v_dist,
        clock_out_accuracy_m = v_acc
    where p.id = v_p.id;
  exception when unique_violation then
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;
  return v_p.id;
end;
$$;

revoke all on function
  private.time_clock_do_in(public.locations, uuid, uuid, uuid, text, uuid, double precision, double precision,
                           double precision),
  private.time_clock_do_out(uuid, integer, uuid, text, uuid, double precision, double precision, double precision)
from public, anon, authenticated;

-- ===========================================================================
-- clock_in, clock_out (dropped and created again with the position; same grants)
-- ===========================================================================

-- Same rules as 20261213000200 (private.time_clock_do_in), plus p_latitude, p_longitude and
-- p_accuracy_m: the phone's position at the tap, used for the location check and never stored.
drop function public.clock_in(uuid, uuid, uuid);
create function public.clock_in(p_location_id uuid, p_shift_id uuid default null, p_client_submission_id uuid default null,
                                p_latitude double precision default null, p_longitude double precision default null,
                                p_accuracy_m double precision default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
begin
  select * into v_l from public.locations l where l.id = p_location_id;
  v_me := private.time_clock_me(v_l);
  return private.time_clock_do_in(v_l, v_me, p_shift_id, p_client_submission_id, 'app', null,
                                  p_latitude, p_longitude, p_accuracy_m);
end;
$$;

-- Same rules as 20261213000200 (who may close which punch, the replay, then private.time_clock_do_out),
-- plus the position at the tap for clock_out_geo (recorded, never refused; never stored).
drop function public.clock_out(uuid, integer, uuid);
create function public.clock_out(p_punch_id uuid, p_break_minutes integer default 0,
                                 p_client_submission_id uuid default null,
                                 p_latitude double precision default null, p_longitude double precision default null,
                                 p_accuracy_m double precision default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_me uuid[];
  v_p public.time_punches%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  v_me := array(select private.my_person_ids());
  if cardinality(v_me) = 0 then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a punch needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  -- A replay: the punch this id already closed.
  select * into v_p from public.time_punches p
  where p.person_id = any (v_me) and p.clock_out_submission_id = p_client_submission_id;
  if found then
    if v_p.id is distinct from p_punch_id then
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    if not private.time_clock_may_close_own(v_p.organization_id, v_p.location_id, v_p.person_id) then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    return v_p.id;
  end if;
  select * into v_p from public.time_punches p where p.id = p_punch_id and p.person_id = any (v_me);
  if not found or v_p.clock_out_at is not null then
    raise exception 'you are not clocked in' using errcode = 'invalid_parameter_value';
  end if;
  if not private.time_clock_may_close_own(v_p.organization_id, v_p.location_id, v_p.person_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return private.time_clock_do_out(v_p.id, p_break_minutes, p_client_submission_id, 'app', null,
                                   p_latitude, p_longitude, p_accuracy_m);
end;
$$;

-- ===========================================================================
-- time_clock_day, my_punches (dropped and created again: four new last columns; same grants)
-- ===========================================================================

-- Same as 20261213000200 (who may call, the refusals, the rows, the order and the limit), plus
-- clock_in_geo, clock_out_geo, off_site (either is 'outside') and kiosk_name (the clock-in kiosk).
drop function public.time_clock_day(uuid, date);
create function public.time_clock_day(p_location_id uuid, p_date date)
returns table (shift_id uuid, punch_id uuid, person_id uuid, person_name text, position_name text,
               shift_starts_at timestamptz, shift_ends_at timestamptz, clock_in_at timestamptz,
               clock_out_at timestamptz, break_minutes integer, source text, edited boolean, late boolean,
               early_out boolean, no_show boolean, missed_clock_out boolean, unscheduled boolean,
               punched_elsewhere boolean, clock_in_geo text, clock_out_geo text, off_site boolean, kiosk_name text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_from timestamptz;
  v_to timestamptz;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_date is null or not isfinite(p_date) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  v_from := p_date::timestamp at time zone v_l.timezone;
  v_to := (p_date + 1)::timestamp at time zone v_l.timezone;
  return query
  select r.shift_id, r.punch_id, r.person_id,
         btrim(coalesce(nullif(btrim(pe.preferred_name), ''), pe.first_name) || ' ' || pe.last_name),
         po.name, r.shift_starts_at, r.shift_ends_at, r.clock_in_at, r.clock_out_at, r.break_minutes, r.source,
         r.punch_id is not null and exists (select 1 from public.time_punch_edits e where e.punch_id = r.punch_id
                                            and e.organization_id = v_l.organization_id),
         r.late, r.early_out, r.no_show, r.missed_clock_out, r.unscheduled, r.punched_elsewhere,
         tp.clock_in_geo, tp.clock_out_geo,
         coalesce(tp.clock_in_geo = 'outside' or tp.clock_out_geo = 'outside', false),
         k.name
  from private.time_clock_rows(v_l.organization_id, v_l.id, v_from, v_to, now()) r
  join public.people pe on pe.id = r.person_id and pe.organization_id = v_l.organization_id
  left join public.positions po on po.id = r.position_id and po.organization_id = v_l.organization_id
  left join public.time_punches tp on tp.id = r.punch_id and tp.organization_id = v_l.organization_id
  left join public.time_clock_kiosks k on k.id = tp.kiosk_id and k.organization_id = tp.organization_id
  order by coalesce(r.shift_starts_at, r.clock_in_at), r.clock_in_at nulls first, pe.last_name, pe.first_name, r.punch_id
  limit private.max_time_clock_rows();
end;
$$;

-- Same as 20261213000200 (rules, window, order, limit), plus clock_in_geo, clock_out_geo, off_site and
-- kiosk_name as the last columns.
drop function public.my_punches(date, date);
create function public.my_punches(p_from date, p_to date)
returns table (punch_id uuid, location_id uuid, location_name text, location_timezone text, shift_id uuid,
               shift_starts_at timestamptz, shift_ends_at timestamptz, clock_in_at timestamptz,
               clock_out_at timestamptz, break_minutes integer, source text, edited boolean, late boolean,
               early_out boolean, missed_clock_out boolean, unscheduled boolean,
               clock_in_geo text, clock_out_geo text, off_site boolean, kiosk_name text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to) or p_to < p_from
     or p_to - p_from > 30 then
    raise exception 'choose at most 31 days' using errcode = 'invalid_parameter_value';
  end if;
  return query
  select p.id, p.location_id, l.name, l.timezone, p.shift_id, s.starts_at, s.ends_at, p.clock_in_at, p.clock_out_at,
         p.break_minutes, p.source,
         exists (select 1 from public.time_punch_edits e where e.punch_id = p.id and e.organization_id = p.organization_id),
         p.shift_id is not null
           and p.clock_in_at > s.starts_at + make_interval(mins => private.time_clock_late_minutes())
           and not exists (select 1 from public.time_punches q where q.shift_id = p.shift_id
                             and q.organization_id = p.organization_id
                             and (q.clock_in_at, q.id) < (p.clock_in_at, p.id)),
         p.shift_id is not null and p.clock_out_at is not null
           and p.clock_out_at < s.ends_at - make_interval(mins => private.time_clock_early_minutes())
           and not exists (select 1 from public.time_punches q where q.shift_id = p.shift_id
                             and q.organization_id = p.organization_id
                             and (q.clock_in_at, q.id) > (p.clock_in_at, p.id)),
         p.clock_out_at is null and p.clock_in_at < now() - make_interval(hours => private.time_clock_missed_out_hours()),
         p.shift_id is null,
         p.clock_in_geo, p.clock_out_geo,
         coalesce(p.clock_in_geo = 'outside' or p.clock_out_geo = 'outside', false),
         k.name
  from public.time_punches p
  join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
  left join public.shifts s on s.id = p.shift_id and s.organization_id = p.organization_id
  left join public.time_clock_kiosks k on k.id = p.kiosk_id and k.organization_id = p.organization_id
  where p.person_id in (select private.my_person_ids())
    and p.clock_in_at >= (p_from::timestamp at time zone 'UTC') - interval '48 hours'
    and p.clock_in_at < ((p_to + 1)::timestamp at time zone 'UTC') + interval '48 hours'
    and p.clock_in_at >= (p_from::timestamp at time zone l.timezone)
    and p.clock_in_at < ((p_to + 1)::timestamp at time zone l.timezone)
    and public.has_permission(p.organization_id, p.location_id, 'time_clock', 'view')
  order by p.clock_in_at desc, p.id
  limit private.max_time_clock_rows();
end;
$$;

revoke all on function
  public.clock_in(uuid, uuid, uuid, double precision, double precision, double precision),
  public.clock_out(uuid, integer, uuid, double precision, double precision, double precision),
  public.time_clock_day(uuid, date),
  public.my_punches(date, date)
from public, anon, authenticated;
grant execute on function
  public.clock_in(uuid, uuid, uuid, double precision, double precision, double precision),
  public.clock_out(uuid, integer, uuid, double precision, double precision, double precision),
  public.time_clock_day(uuid, date),
  public.my_punches(date, date)
to authenticated, service_role;

-- ===========================================================================
-- Timesheet helpers
-- ===========================================================================

-- A person's timesheet at a location for the period p_start..p_end: the row (if any), and the totals
-- (live; the snapshot when approved). changed_since_approval: an approved timesheet whose live totals
-- differ from the snapshot (fixes here are refused while approved, but a fix at another location of
-- the same workweek can move overtime).
create function private.timesheet_view(p_organization_id uuid, p_location_id uuid, p_person_id uuid, p_start date,
                                       p_end date)
returns table (timesheet_id uuid, status text, confirmed_at timestamptz, approved_at timestamptz,
               approved_by_person_id uuid, punch_count integer, open_punches integer, worked_minutes integer,
               break_minutes integer, regular_minutes integer, overtime_minutes integer, edited_count integer,
               off_site_count integer, changed_since_approval boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_t public.timesheets%rowtype;
  v_count integer;
  v_open integer;
  v_worked integer;
  v_break integer;
  v_ot integer;
  v_edited integer;
  v_off integer;
begin
  select count(*)::integer, (count(*) filter (where x.is_open))::integer, coalesce(sum(x.worked_minutes), 0)::integer,
         coalesce(sum(x.break_minutes) filter (where not x.is_open), 0)::integer,
         coalesce(sum(x.overtime_minutes), 0)::integer, (count(*) filter (where x.edited))::integer,
         (count(*) filter (where x.off_site))::integer
    into v_count, v_open, v_worked, v_break, v_ot, v_edited, v_off
  from private.time_clock_person_punches(p_organization_id, p_person_id, p_start, p_end) x
  where x.location_id = p_location_id;
  select * into v_t from public.timesheets t
  where t.person_id = p_person_id and t.location_id = p_location_id and t.period_start = p_start
    and t.organization_id = p_organization_id;
  if v_t.status = 'approved' then
    return query select v_t.id, v_t.status, v_t.confirmed_at, v_t.approved_at, v_t.approved_by_person_id, v_t.punch_count,
                        0, v_t.worked_minutes, v_t.break_minutes, v_t.regular_minutes, v_t.overtime_minutes, v_edited,
                        v_off,
                        (v_t.punch_count, v_t.worked_minutes, v_t.break_minutes, v_t.overtime_minutes)
                          is distinct from (v_count, v_worked, v_break, v_ot);
  else
    return query select v_t.id, coalesce(v_t.status, 'open'), v_t.confirmed_at, null::timestamptz, null::uuid, v_count,
                        v_open, v_worked, v_break, v_worked - v_ot, v_ot, v_edited, v_off, false;
  end if;
end;
$$;

-- The people with a punch whose local date is in p_start..p_end at the location, or with a timesheet
-- row for p_start there.
create function private.timesheet_people(p_organization_id uuid, p_location_id uuid, p_start date, p_end date)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select p.person_id from public.time_punches p
  join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
  where p.organization_id = p_organization_id and p.location_id = p_location_id
    and p.clock_in_at >= (p_start::timestamp at time zone 'UTC') - interval '48 hours'
    and p.clock_in_at < ((p_end + 1)::timestamp at time zone 'UTC') + interval '48 hours'
    and (p.clock_in_at at time zone l.timezone)::date between p_start and p_end
  union
  select t.person_id from public.timesheets t
  where t.organization_id = p_organization_id and t.location_id = p_location_id and t.period_start = p_start
$$;

-- An admin's fix of a person's punch at a location touches these local dates: refused while one is in
-- an approved timesheet ('this timesheet is approved; reopen it first'); a confirmed timesheet that
-- holds one goes back to open with an 'unconfirmed' event by p_actor.
create function private.timesheet_fix_guard(p_organization_id uuid, p_location_id uuid, p_person_id uuid,
                                            p_dates date[], p_actor uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t record;
begin
  if exists (select 1 from public.timesheets t
             where t.organization_id = p_organization_id and t.location_id = p_location_id
               and t.person_id = p_person_id and t.status = 'approved'
               and exists (select 1 from unnest(p_dates) d where d between t.period_start and t.period_end)) then
    raise exception 'this timesheet is approved; reopen it first' using errcode = 'invalid_parameter_value';
  end if;
  for v_t in
    select t.id from public.timesheets t
    where t.organization_id = p_organization_id and t.location_id = p_location_id
      and t.person_id = p_person_id and t.status = 'confirmed'
      and exists (select 1 from unnest(p_dates) d where d between t.period_start and t.period_end)
    order by t.period_start
    for update
  loop
    update public.timesheets t set status = 'open', confirmed_at = null where t.id = v_t.id;
    insert into public.timesheet_events (organization_id, location_id, timesheet_id, kind, actor_person_id)
    values (p_organization_id, p_location_id, v_t.id, 'unconfirmed', p_actor);
  end loop;
end;
$$;

-- Approve one person's timesheet at p_l for p_start..p_end (period already checked as ended), signed
-- by p_me. Returns 'approved' (and the id), 'already_approved', or the plain refusal (never raises
-- for a person-level refusal, so approve_timesheets can go on with the others).
create function private.timesheet_approve_one(p_l public.locations, p_person_id uuid, p_start date, p_end date,
                                              p_me uuid)
returns table (result text, timesheet_id uuid)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_t public.timesheets%rowtype;
  v record;
  v_id uuid;
begin
  if p_person_id is null or not exists (select 1 from public.people pe
                                        where pe.id = p_person_id and pe.organization_id = p_l.organization_id) then
    return query select 'not allowed'::text, null::uuid;
    return;
  end if;
  if private.time_clock_is_mine(p_l.organization_id, p_person_id) then
    return query select 'you cannot approve your own hours'::text, null::uuid;
    return;
  end if;
  if not private.time_clock_outranks(p_l.organization_id, p_l.id, p_person_id) then
    return query select 'you can only approve the hours of people below you'::text, null::uuid;
    return;
  end if;
  perform private.lock_time_clock_person(p_person_id);
  select * into v_t from public.timesheets t
  where t.person_id = p_person_id and t.location_id = p_l.id and t.period_start = p_start
    and t.organization_id = p_l.organization_id
  for update;
  if v_t.status = 'approved' then
    return query select 'already_approved'::text, v_t.id;
    return;
  end if;
  select * into v from private.timesheet_view(p_l.organization_id, p_l.id, p_person_id, p_start, p_end);
  if v.open_punches > 0 then
    return query select 'clock out the open punch first'::text, null::uuid;
    return;
  end if;
  if v.punch_count = 0 then
    return query select 'there are no hours in this pay period'::text, null::uuid;
    return;
  end if;
  begin
    if v_t.id is null then
      insert into public.timesheets (organization_id, location_id, person_id, period_start, period_end, status,
                                     approved_at, approved_by_person_id, worked_minutes, break_minutes, regular_minutes,
                                     overtime_minutes, punch_count)
      values (p_l.organization_id, p_l.id, p_person_id, p_start, p_end, 'approved', now(), p_me, v.worked_minutes,
              v.break_minutes, v.regular_minutes, v.overtime_minutes, v.punch_count)
      returning id into v_id;
    else
      update public.timesheets t
      set status = 'approved', period_end = p_end, approved_at = now(), approved_by_person_id = p_me,
          worked_minutes = v.worked_minutes, break_minutes = v.break_minutes, regular_minutes = v.regular_minutes,
          overtime_minutes = v.overtime_minutes, punch_count = v.punch_count
      where t.id = v_t.id;
      v_id := v_t.id;
    end if;
  exception when exclusion_violation then
    return query select 'this pay period overlaps a timesheet that was already confirmed or approved'::text, null::uuid;
    return;
  end;
  insert into public.timesheet_events (organization_id, location_id, timesheet_id, kind, actor_person_id)
  values (p_l.organization_id, p_l.id, v_id, 'approved', p_me);
  perform private.emit_event(
    p_l.organization_id, p_l.id, 'timesheet.approved', 'timesheets', v_id,
    jsonb_build_object('timesheet_id', v_id, 'location_id', p_l.id, 'person_id', p_person_id,
                       'period_start', p_start, 'period_end', p_end));
  return query select 'approved'::text, v_id;
end;
$$;

-- A time_clock admin's location and their person (to sign rows), for the timesheet RPCs; 42501
-- otherwise (a platform admin with no person in the organization cannot sign).
create function private.time_clock_admin_me(p_l public.locations)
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
  if p_l.id is null or public.has_permission(p_l.organization_id, p_l.id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(p_l.organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return v_me;
end;
$$;

-- The name an admin screen shows for a person: preferred name (or first name) and last name.
create function private.time_clock_person_name(p_organization_id uuid, p_person_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select btrim(coalesce(nullif(btrim(pe.preferred_name), ''), pe.first_name) || ' ' || pe.last_name)
  from public.people pe where pe.id = p_person_id and pe.organization_id = p_organization_id
$$;

-- An audit row for a PIN change, written by hand (the PIN table is not audited): who, when, whose
-- PIN and what happened (pin_set / pin_cleared / pin_turned_off). Never the PIN or its hash.
create function private.audit_pin_event(p_organization_id uuid, p_person_id uuid, p_action text, p_event text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_role text := current_setting('role', true);
  v_row jsonb := jsonb_build_object('organization_id', p_organization_id, 'person_id', p_person_id, 'event', p_event);
begin
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, old_row, new_row)
  values (p_organization_id, null, v_uid,
          case when v_uid is not null then
            (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = p_organization_id) end,
          v_role, p_action, 'public', 'time_clock_pins', p_person_id::text,
          case when p_action = 'delete' then v_row end, case when p_action <> 'delete' then v_row end);
end;
$$;

revoke all on function
  private.timesheet_view(uuid, uuid, uuid, date, date),
  private.timesheet_people(uuid, uuid, date, date),
  private.timesheet_fix_guard(uuid, uuid, uuid, date[], uuid),
  private.timesheet_approve_one(public.locations, uuid, date, date, uuid),
  private.time_clock_admin_me(public.locations),
  private.time_clock_person_name(uuid, uuid),
  private.audit_pin_event(uuid, uuid, text, text)
from public, anon, authenticated;

-- ===========================================================================
-- Settings RPCs
-- ===========================================================================

-- The organization's pay period and overtime settings, or the defaults (is_default). Any active
-- member of the organization.
create function public.time_clock_settings_get(p_organization_id uuid)
returns table (pay_period_kind text, pay_period_anchor date, week_starts_on integer, weekly_overtime_minutes integer,
               is_default boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v public.time_clock_settings%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_organization_id is null or p_organization_id not in (select public.auth_org_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v := private.time_clock_settings_for(p_organization_id);
  return query select v.pay_period_kind, v.pay_period_anchor, v.week_starts_on, v.weekly_overtime_minutes,
                      v.created_at is null;
end;
$$;

-- Set the organization's pay period and overtime. Organization-scope time_clock admin. Refusals:
-- 'choose a pay period' (kind), 'choose the first day of a pay period' (an anchor is required for
-- weekly and biweekly; for semimonthly and monthly it is kept as it was), 'choose a week start' (0 to 6),
-- 'overtime is 1 to 168 hours a week, or none' (60 to 10080 minutes, or null).
create function public.set_time_clock_settings(p_organization_id uuid, p_pay_period_kind text, p_pay_period_anchor date,
                                               p_week_starts_on integer, p_weekly_overtime_minutes integer)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_anchor date;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_organization_id is null
     or public.has_permission(p_organization_id, null, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('time_clock_settings');
  if p_pay_period_kind is null or p_pay_period_kind not in ('weekly', 'biweekly', 'semimonthly', 'monthly') then
    raise exception 'choose a pay period' using errcode = 'invalid_parameter_value';
  end if;
  if p_pay_period_kind in ('weekly', 'biweekly') and not private.time_clock_date_ok(p_pay_period_anchor) then
    raise exception 'choose the first day of a pay period' using errcode = 'invalid_parameter_value';
  end if;
  if p_pay_period_anchor is not null and not private.time_clock_date_ok(p_pay_period_anchor) then
    raise exception 'choose the first day of a pay period' using errcode = 'invalid_parameter_value';
  end if;
  if p_week_starts_on is null or p_week_starts_on not between 0 and 6 then
    raise exception 'choose a week start' using errcode = 'invalid_parameter_value';
  end if;
  if p_weekly_overtime_minutes is not null and p_weekly_overtime_minutes not between 60 and 10080 then
    raise exception 'overtime is 1 to 168 hours a week, or none' using errcode = 'invalid_parameter_value';
  end if;
  v_anchor := coalesce(p_pay_period_anchor, (private.time_clock_settings_for(p_organization_id)).pay_period_anchor);
  insert into public.time_clock_settings (organization_id, pay_period_kind, pay_period_anchor, week_starts_on,
                                          weekly_overtime_minutes)
  values (p_organization_id, p_pay_period_kind, v_anchor, p_week_starts_on, p_weekly_overtime_minutes)
  on conflict (organization_id) do update
    set pay_period_kind = excluded.pay_period_kind, pay_period_anchor = excluded.pay_period_anchor,
        week_starts_on = excluded.week_starts_on, weekly_overtime_minutes = excluded.weekly_overtime_minutes;
end;
$$;

-- A location's check settings (or the defaults: off, 150 m, phones may clock in). time_clock >= edit
-- at the location. latitude / longitude only for a time_clock admin there (null for anyone else).
create function public.time_clock_location_settings_get(p_location_id uuid)
returns table (geo_mode text, radius_m integer, phone_clock_in boolean, latitude double precision,
               longitude double precision)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_s public.time_clock_location_settings%rowtype;
  v_admin boolean;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_admin := coalesce(public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'admin'), false);
  select * into v_s from public.time_clock_location_settings s where s.location_id = v_l.id;
  return query select coalesce(v_s.geo_mode, 'off'), coalesce(v_s.radius_m, 150), coalesce(v_s.phone_clock_in, true),
                      case when v_admin then v_s.latitude::double precision end,
                      case when v_admin then v_s.longitude::double precision end;
end;
$$;

-- Set a location's check settings. time_clock admin at the location. The map point is rounded to 6
-- decimals. Refusals: 'choose off, record or require', 'invalid location' (a point out of range, or
-- only one of the two), "set the location's map point first" (record or require without a point),
-- 'the circle is 25 to 5000 metres'.
create function public.set_time_clock_location_settings(p_location_id uuid, p_geo_mode text, p_latitude double precision,
                                                        p_longitude double precision, p_radius_m integer,
                                                        p_phone_clock_in boolean)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('time_clock_settings');
  if p_geo_mode is null or p_geo_mode not in ('off', 'record', 'require') then
    raise exception 'choose off, record or require' using errcode = 'invalid_parameter_value';
  end if;
  if (p_latitude is null) <> (p_longitude is null)
     or (p_latitude is not null and (not (p_latitude between -90 and 90) or not (p_longitude between -180 and 180))) then
    raise exception 'invalid location' using errcode = 'invalid_parameter_value';
  end if;
  if p_geo_mode <> 'off' and p_latitude is null then
    raise exception 'set the location''s map point first' using errcode = 'invalid_parameter_value';
  end if;
  if p_radius_m is null or p_radius_m not between 25 and 5000 then
    raise exception 'the circle is 25 to 5000 metres' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.time_clock_location_settings (location_id, organization_id, geo_mode, latitude, longitude, radius_m,
                                                   phone_clock_in)
  values (v_l.id, v_l.organization_id, p_geo_mode, round(p_latitude::numeric, 6), round(p_longitude::numeric, 6),
          p_radius_m, coalesce(p_phone_clock_in, true))
  on conflict (location_id) do update
    set geo_mode = excluded.geo_mode, latitude = excluded.latitude, longitude = excluded.longitude,
        radius_m = excluded.radius_m, phone_clock_in = excluded.phone_clock_in;
end;
$$;

-- The organization's pay period holding p_date. Any active member. 22023 'invalid date'.
create function public.pay_period_for(p_organization_id uuid, p_date date)
returns table (starts_on date, ends_on date)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_organization_id is null or p_organization_id not in (select public.auth_org_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not private.time_clock_date_ok(p_date) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  return query select p.starts_on, p.ends_on from private.time_clock_period(p_organization_id, p_date) p;
end;
$$;

-- Up to 6 pay periods before the one holding p_date, that one (is_current), and 1 after; newest first.
create function public.pay_periods_near(p_organization_id uuid, p_date date)
returns table (starts_on date, ends_on date, is_current boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_s date;
  v_e date;
  v_cs date;
  v_ce date;
  i integer;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_organization_id is null or p_organization_id not in (select public.auth_org_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not private.time_clock_date_ok(p_date) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  select p.starts_on, p.ends_on into v_cs, v_ce from private.time_clock_period(p_organization_id, p_date) p;
  if v_ce < date '2100-12-31' then
    return query select p.starts_on, p.ends_on, false from private.time_clock_period(p_organization_id, v_ce + 1) p;
  end if;
  return query select v_cs, v_ce, true;
  v_s := v_cs;
  for i in 1 .. 6 loop
    exit when v_s <= date '2000-01-01';
    select p.starts_on, p.ends_on into v_s, v_e from private.time_clock_period(p_organization_id, v_s - 1) p;
    return query select v_s, v_e, false;
  end loop;
end;
$$;

-- ===========================================================================
-- Timesheet RPCs
-- ===========================================================================

-- One row per person with a punch in the pay period at the location, or with a timesheet row there:
-- names, totals (live, or the snapshot when approved), edited and off-site punch counts, the status
-- and who approved. time_clock admin at the location. 22023 'that is not the start of a pay period'.
-- At most 2000 rows, by last and first name.
create function public.timesheet_summary(p_location_id uuid, p_period_start date)
returns table (person_id uuid, first_name text, last_name text, preferred_name text, employee_number text,
               punch_count integer, open_punches integer, worked_minutes integer, break_minutes integer,
               regular_minutes integer, overtime_minutes integer, edited_count integer, off_site_count integer,
               status text, confirmed_at timestamptz, approved_at timestamptz, approved_by_name text,
               changed_since_approval boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_end date;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_end := private.timesheet_period_end(v_l.organization_id, p_period_start);
  return query
  select pe.id, pe.first_name, pe.last_name, pe.preferred_name, pe.employee_number, v.punch_count, v.open_punches,
         v.worked_minutes, v.break_minutes, v.regular_minutes, v.overtime_minutes, v.edited_count, v.off_site_count,
         v.status, v.confirmed_at, v.approved_at,
         private.time_clock_person_name(v_l.organization_id, v.approved_by_person_id), v.changed_since_approval
  from (select x from private.timesheet_people(v_l.organization_id, v_l.id, p_period_start, v_end) x) ps (pid)
  join public.people pe on pe.id = ps.pid and pe.organization_id = v_l.organization_id
  cross join lateral private.timesheet_view(v_l.organization_id, v_l.id, pe.id, p_period_start, v_end) v
  order by pe.last_name, pe.first_name, pe.id
  limit private.max_timesheet_rows();
end;
$$;

-- Who may read one person's timesheet at a location: a time_clock admin there, or the person
-- themself with time_clock >= view there. Returns the location; 42501 otherwise.
create function private.timesheet_reader(p_location_id uuid, p_person_id uuid)
returns public.locations
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or p_person_id is null
     or not (coalesce(public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'admin'), false)
             or (p_person_id in (select private.my_person_ids())
                 and coalesce(public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'view'), false))) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return v_l;
end;
$$;
revoke all on function private.timesheet_reader(uuid, uuid) from public, anon, authenticated;

-- The header of one person's timesheet: the period, the status, totals (live, or the snapshot when
-- approved), who approved, whether the period has ended, and can_confirm (the caller's own, open,
-- ended, no open punch, at least one punch, time_clock >= edit there). One row.
create function public.timesheet_status(p_location_id uuid, p_person_id uuid, p_period_start date)
returns table (timesheet_id uuid, period_start date, period_end date, status text, confirmed_at timestamptz,
               approved_at timestamptz, approved_by_name text, punch_count integer, open_punches integer,
               worked_minutes integer, break_minutes integer, regular_minutes integer, overtime_minutes integer,
               edited_count integer, off_site_count integer, changed_since_approval boolean, period_ended boolean,
               can_confirm boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_end date;
  v_ended boolean;
begin
  v_l := private.timesheet_reader(p_location_id, p_person_id);
  v_end := private.timesheet_period_end(v_l.organization_id, p_period_start);
  v_ended := (now() at time zone v_l.timezone)::date > v_end;
  return query
  select v.timesheet_id, p_period_start, v_end, v.status, v.confirmed_at, v.approved_at,
         private.time_clock_person_name(v_l.organization_id, v.approved_by_person_id), v.punch_count, v.open_punches,
         v.worked_minutes, v.break_minutes, v.regular_minutes, v.overtime_minutes, v.edited_count, v.off_site_count,
         v.changed_since_approval, v_ended,
         v_ended and v.status = 'open' and v.open_punches = 0 and v.punch_count > 0
           and public.current_person_id(v_l.organization_id) = p_person_id
           and p_person_id in (select private.my_person_ids())
           and coalesce(public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'edit'), false)
  from private.timesheet_view(v_l.organization_id, v_l.id, p_person_id, p_period_start, v_end) v;
end;
$$;

-- The punches of one person's timesheet: one row per punch with its local date, times, break, worked
-- and overtime minutes, source, edited, the location check, the kiosk and the 5c flags. Same readers
-- as timesheet_status. By clock-in time.
create function public.timesheet_detail(p_location_id uuid, p_person_id uuid, p_period_start date)
returns table (punch_id uuid, local_date date, clock_in_at timestamptz, clock_out_at timestamptz, break_minutes integer,
               worked_minutes integer, overtime_minutes integer, source text, edited boolean, clock_in_geo text,
               clock_out_geo text, clock_in_distance_m integer, clock_out_distance_m integer, off_site boolean,
               kiosk_name text, shift_id uuid, shift_starts_at timestamptz, shift_ends_at timestamptz, late boolean,
               early_out boolean, missed_clock_out boolean, unscheduled boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_end date;
begin
  v_l := private.timesheet_reader(p_location_id, p_person_id);
  v_end := private.timesheet_period_end(v_l.organization_id, p_period_start);
  return query
  select x.punch_id, x.local_date, x.clock_in_at, x.clock_out_at, x.break_minutes, x.worked_minutes, x.overtime_minutes,
         x.source, x.edited, x.clock_in_geo, x.clock_out_geo, x.clock_in_distance_m, x.clock_out_distance_m, x.off_site,
         k.name, x.shift_id, s.starts_at, s.ends_at,
         x.shift_id is not null
           and x.clock_in_at > s.starts_at + make_interval(mins => private.time_clock_late_minutes())
           and not exists (select 1 from public.time_punches q where q.shift_id = x.shift_id
                             and q.organization_id = v_l.organization_id
                             and (q.clock_in_at, q.id) < (x.clock_in_at, x.punch_id)),
         x.shift_id is not null and x.clock_out_at is not null
           and x.clock_out_at < s.ends_at - make_interval(mins => private.time_clock_early_minutes())
           and not exists (select 1 from public.time_punches q where q.shift_id = x.shift_id
                             and q.organization_id = v_l.organization_id
                             and (q.clock_in_at, q.id) > (x.clock_in_at, x.punch_id)),
         x.clock_out_at is null and x.clock_in_at < now() - make_interval(hours => private.time_clock_missed_out_hours()),
         x.shift_id is null
  from private.time_clock_person_punches(v_l.organization_id, p_person_id, p_period_start, v_end) x
  left join public.shifts s on s.id = x.shift_id and s.organization_id = v_l.organization_id
  left join public.time_clock_kiosks k on k.id = x.kiosk_id and k.organization_id = v_l.organization_id
  where x.location_id = v_l.id
  order by x.clock_in_at, x.punch_id
  limit private.max_time_clock_rows();
end;
$$;

-- The caller's own timesheets for the pay period starting p_period_start: one row per location (in
-- each organization of the caller where that date starts a pay period) where they have a punch in
-- the period or a timesheet row, and time_clock >= view. 22023 'that is not the start of a pay period'
-- when it starts one in none of the caller's organizations. At most 200 rows.
create function public.my_timesheets(p_period_start date)
returns table (organization_id uuid, location_id uuid, location_name text, location_timezone text, period_start date,
               period_end date, punch_count integer, open_punches integer, worked_minutes integer,
               break_minutes integer, regular_minutes integer, overtime_minutes integer, status text,
               confirmed_at timestamptz, approved_at timestamptz, can_confirm boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_any boolean := false;
  v_o record;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if not private.time_clock_date_ok(p_period_start) then
    raise exception 'that is not the start of a pay period' using errcode = 'invalid_parameter_value';
  end if;
  for v_o in
    select pe.organization_id as org, pe.id as person, pp.ends_on as pend
    from public.people pe
    cross join lateral private.time_clock_period(pe.organization_id, p_period_start) pp
    where pe.id in (select private.my_person_ids()) and pp.starts_on = p_period_start
    order by pe.organization_id
    limit 20
  loop
    v_any := true;
    return query
    select v_o.org, l.id, l.name, l.timezone, p_period_start, v_o.pend, v.punch_count, v.open_punches, v.worked_minutes,
           v.break_minutes, v.regular_minutes, v.overtime_minutes, v.status, v.confirmed_at, v.approved_at,
           (now() at time zone l.timezone)::date > v_o.pend and v.status = 'open' and v.open_punches = 0
             and v.punch_count > 0 and public.current_person_id(v_o.org) = v_o.person
             and coalesce(public.has_permission(v_o.org, l.id, 'time_clock', 'edit'), false)
    from public.locations l
    cross join lateral private.timesheet_view(v_o.org, l.id, v_o.person, p_period_start, v_o.pend) v
    where l.organization_id = v_o.org
      and (v.punch_count > 0 or v.timesheet_id is not null)
      and coalesce(public.has_permission(v_o.org, l.id, 'time_clock', 'view'), false)
    order by l.name, l.id
    limit 200;
  end loop;
  -- No rows at all for someone with no membership (as my_punches); a wrong start date for a member is refused.
  if not v_any and exists (select 1 from private.my_person_ids()) then
    raise exception 'that is not the start of a pay period' using errcode = 'invalid_parameter_value';
  end if;
end;
$$;

-- "These hours are right": the caller confirms their own timesheet at a location (time_clock >= edit
-- there). The period has ended at the location ('this pay period has not ended'), no punch of it is
-- open ('clock out the open punch first'), there is at least one ('there are no hours in this pay
-- period'), and it is not approved ('this timesheet is already approved'). Confirming a confirmed
-- timesheet again is a no-op (no write limit spent). Writes a 'confirmed' event. Returns its id.
create function public.confirm_timesheet(p_location_id uuid, p_period_start date)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_end date;
  v_t public.timesheets%rowtype;
  v record;
  v_id uuid;
begin
  select * into v_l from public.locations l where l.id = p_location_id;
  v_me := private.time_clock_me(v_l);
  v_end := private.timesheet_period_end(v_l.organization_id, p_period_start);
  select * into v_t from public.timesheets t
  where t.person_id = v_me and t.location_id = v_l.id and t.period_start = p_period_start;
  if v_t.status = 'confirmed' then
    return v_t.id;
  end if;
  if v_t.status = 'approved' then
    raise exception 'this timesheet is already approved' using errcode = 'invalid_parameter_value';
  end if;
  perform private.enforce_write_limit('timesheet_review');
  if (now() at time zone v_l.timezone)::date <= v_end then
    raise exception 'this pay period has not ended' using errcode = 'invalid_parameter_value';
  end if;
  perform private.lock_time_clock_person(v_me);
  select * into v_t from public.timesheets t
  where t.person_id = v_me and t.location_id = v_l.id and t.period_start = p_period_start
  for update;
  if v_t.status = 'confirmed' then
    return v_t.id;
  end if;
  if v_t.status = 'approved' then
    raise exception 'this timesheet is already approved' using errcode = 'invalid_parameter_value';
  end if;
  select * into v from private.timesheet_view(v_l.organization_id, v_l.id, v_me, p_period_start, v_end);
  if v.open_punches > 0 then
    raise exception 'clock out the open punch first' using errcode = 'invalid_parameter_value';
  end if;
  if v.punch_count = 0 then
    raise exception 'there are no hours in this pay period' using errcode = 'invalid_parameter_value';
  end if;
  begin
    if v_t.id is null then
      insert into public.timesheets (organization_id, location_id, person_id, period_start, period_end, status, confirmed_at)
      values (v_l.organization_id, v_l.id, v_me, p_period_start, v_end, 'confirmed', now())
      returning id into v_id;
    else
      update public.timesheets t set status = 'confirmed', confirmed_at = now(), period_end = v_end where t.id = v_t.id;
      v_id := v_t.id;
    end if;
  exception when exclusion_violation then
    raise exception 'this pay period overlaps a timesheet that was already confirmed or approved'
      using errcode = 'invalid_parameter_value';
  end;
  insert into public.timesheet_events (organization_id, location_id, timesheet_id, kind, actor_person_id)
  values (v_l.organization_id, v_l.id, v_id, 'confirmed', v_me);
  return v_id;
end;
$$;

-- Approve a person's timesheet at a location: time_clock admin there with a person in the
-- organization; never your own ('you cannot approve your own hours', 42501); the tier rule
-- ('you can only approve the hours of people below you', 42501; organization-scope time_clock admins
-- and platform admins exempt). The period has ended ('this pay period has not ended'), no punch of it
-- is open ('clock out the open punch first'), at least one punch ('there are no hours in this pay
-- period'). Freezes the totals, writes an 'approved' event and the outbox event timesheet.approved.
-- Approving an approved timesheet again is a no-op. Returns the timesheet's id.
create function public.approve_timesheet(p_location_id uuid, p_person_id uuid, p_period_start date)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_end date;
  v_r record;
begin
  select * into v_l from public.locations l where l.id = p_location_id;
  v_me := private.time_clock_admin_me(v_l);
  if private.time_clock_is_mine(v_l.organization_id, p_person_id) then
    raise exception 'you cannot approve your own hours' using errcode = 'insufficient_privilege';
  end if;
  if not private.time_clock_outranks(v_l.organization_id, v_l.id, p_person_id) then
    raise exception 'you can only approve the hours of people below you' using errcode = 'insufficient_privilege';
  end if;
  v_end := private.timesheet_period_end(v_l.organization_id, p_period_start);
  perform private.enforce_write_limit('timesheet_review');
  if (now() at time zone v_l.timezone)::date <= v_end then
    raise exception 'this pay period has not ended' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_r from private.timesheet_approve_one(v_l, p_person_id, p_period_start, v_end, v_me);
  if v_r.result in ('approved', 'already_approved') then
    return v_r.timesheet_id;
  end if;
  if v_r.result in ('not allowed', 'you cannot approve your own hours', 'you can only approve the hours of people below you') then
    raise exception '%', v_r.result using errcode = 'insufficient_privilege';
  end if;
  raise exception '%', v_r.result using errcode = 'invalid_parameter_value';
end;
$$;

-- Approve several people's timesheets at a location for one period (1 to 500 distinct ids: 'choose 1
-- to 500 people'). The rules of approve_timesheet for each; one write-limit hit for the call. Returns
-- one row per person: result 'approved', 'already_approved', or the plain refusal for that person.
create function public.approve_timesheets(p_location_id uuid, p_period_start date, p_person_ids uuid[])
returns table (person_id uuid, result text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_end date;
  v_pid uuid;
  v_r record;
begin
  select * into v_l from public.locations l where l.id = p_location_id;
  v_me := private.time_clock_admin_me(v_l);
  if p_person_ids is null or cardinality(p_person_ids) not between 1 and 500 or array_position(p_person_ids, null) is not null then
    raise exception 'choose 1 to 500 people' using errcode = 'invalid_parameter_value';
  end if;
  v_end := private.timesheet_period_end(v_l.organization_id, p_period_start);
  perform private.enforce_write_limit('timesheet_review');
  if (now() at time zone v_l.timezone)::date <= v_end then
    raise exception 'this pay period has not ended' using errcode = 'invalid_parameter_value';
  end if;
  for v_pid in select distinct x from unnest(p_person_ids) x order by x loop
    select * into v_r from private.timesheet_approve_one(v_l, v_pid, p_period_start, v_end, v_me);
    return query select v_pid, v_r.result;
  end loop;
end;
$$;

-- Reopen an approved timesheet with a reason (1 to 500 characters: 'say why (1 to 500 characters)'):
-- the same rules as approve_timesheet for who may (not your own, the tier rule). Status back to open;
-- the confirmation, approval and snapshot are cleared (history stays in timesheet_events: a
-- 'reopened' event with the reason). 22023 'this timesheet is not approved'. Writes the outbox event
-- timesheet.reopened (ids and dates only). Returns the timesheet's id.
create function public.reopen_timesheet(p_location_id uuid, p_person_id uuid, p_period_start date, p_reason text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_reason text := btrim(p_reason);
  v_t public.timesheets%rowtype;
begin
  select * into v_l from public.locations l where l.id = p_location_id;
  v_me := private.time_clock_admin_me(v_l);
  if private.time_clock_is_mine(v_l.organization_id, p_person_id) then
    raise exception 'you cannot approve your own hours' using errcode = 'insufficient_privilege';
  end if;
  if not private.time_clock_outranks(v_l.organization_id, v_l.id, p_person_id) then
    raise exception 'you can only approve the hours of people below you' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('timesheet_review');
  if v_reason is null or char_length(v_reason) not between 1 and 500 then
    raise exception 'say why (1 to 500 characters)' using errcode = 'invalid_parameter_value';
  end if;
  perform private.timesheet_period_end(v_l.organization_id, p_period_start);
  perform private.lock_time_clock_person(p_person_id);
  select * into v_t from public.timesheets t
  where t.person_id = p_person_id and t.location_id = v_l.id and t.period_start = p_period_start
    and t.organization_id = v_l.organization_id
  for update;
  if v_t.status is distinct from 'approved' then
    raise exception 'this timesheet is not approved' using errcode = 'invalid_parameter_value';
  end if;
  update public.timesheets t
  set status = 'open', confirmed_at = null, approved_at = null, approved_by_person_id = null, worked_minutes = null,
      break_minutes = null, regular_minutes = null, overtime_minutes = null, punch_count = null
  where t.id = v_t.id;
  insert into public.timesheet_events (organization_id, location_id, timesheet_id, kind, reason, actor_person_id)
  values (v_l.organization_id, v_l.id, v_t.id, 'reopened', v_reason, v_me);
  perform private.emit_event(
    v_l.organization_id, v_l.id, 'timesheet.reopened', 'timesheets', v_t.id,
    jsonb_build_object('timesheet_id', v_t.id, 'location_id', v_l.id, 'person_id', p_person_id,
                       'period_start', v_t.period_start, 'period_end', v_t.period_end));
  return v_t.id;
end;
$$;

-- The payroll printout (and the seam for a later export): one row per person and location for the
-- pay period starting p_period_start. p_location_id given: time_clock admin there; null: every
-- location of the organization, for an organization-scope time_clock admin. Totals as in
-- timesheet_summary; status and who approved. At most 5000 rows, by location, last and first name.
create function public.payroll_report(p_organization_id uuid, p_location_id uuid, p_period_start date)
returns table (location_id uuid, location_name text, person_id uuid, first_name text, last_name text,
               preferred_name text, employee_number text, regular_minutes integer, overtime_minutes integer,
               break_minutes integer, worked_minutes integer, status text, approved_by_name text,
               approved_at timestamptz, open_punches integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_end date;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_organization_id is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_location_id is null then
    if public.has_permission(p_organization_id, null, 'time_clock', 'admin') is not true then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  elsif not exists (select 1 from public.locations l where l.id = p_location_id and l.organization_id = p_organization_id)
        or public.has_permission(p_organization_id, p_location_id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_end := private.timesheet_period_end(p_organization_id, p_period_start);
  return query
  select l.id, l.name, pe.id, pe.first_name, pe.last_name, pe.preferred_name, pe.employee_number, v.regular_minutes,
         v.overtime_minutes, v.break_minutes, v.worked_minutes, v.status,
         private.time_clock_person_name(p_organization_id, v.approved_by_person_id), v.approved_at, v.open_punches
  from public.locations l
  cross join lateral (select x from private.timesheet_people(p_organization_id, l.id, p_period_start, v_end) x
                      limit private.max_timesheet_rows()) ps (pid)
  join public.people pe on pe.id = ps.pid and pe.organization_id = p_organization_id
  cross join lateral private.timesheet_view(p_organization_id, l.id, pe.id, p_period_start, v_end) v
  where l.organization_id = p_organization_id and (p_location_id is null or l.id = p_location_id)
  order by l.name, l.id, pe.last_name, pe.first_name, pe.id
  limit 5000;
end;
$$;

-- ===========================================================================
-- Fixes: an approved timesheet cannot change (same signatures as 20261213000200)
-- ===========================================================================

-- Same signature and rules as 20261213000200, plus: refused when the punch's old or new local date is
-- in an approved timesheet of the person at the punch's location ('this timesheet is approved; reopen
-- it first'); a confirmed timesheet that holds either date goes back to open (an 'unconfirmed' event).
create or replace function public.admin_fix_punch(
  p_punch_id uuid, p_clock_in_at timestamptz, p_clock_out_at timestamptz, p_break_minutes integer, p_reason text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p public.time_punches%rowtype;
  v_me uuid;
  v_reason text := btrim(p_reason);
  v_id uuid;
  v_closing_only boolean := false;
  v_tz text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.time_punches p where p.id = p_punch_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if public.has_permission(v_p.organization_id, v_p.location_id, 'time_clock', 'admin') is not true then
    if private.module_enabled_at(v_p.location_id, 'time_clock')
       or public.has_permission(v_p.organization_id, null, 'time_clock', 'admin') is not true
       or v_p.clock_out_at is not null or p_clock_out_at is null
       or p_clock_in_at is distinct from v_p.clock_in_at then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    v_closing_only := true;
  end if;
  if private.time_clock_is_mine(v_p.organization_id, v_p.person_id) then
    raise exception 'you cannot fix your own punches' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_p.organization_id);
  if v_me is null then
    -- A platform admin with no person here cannot sign the history row.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not private.time_clock_outranks(v_p.organization_id, v_p.location_id, v_p.person_id) then
    raise exception 'you can only fix the punches of people below you' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('time_clock_fix');
  if v_reason is null or char_length(v_reason) not between 1 and 500 then
    raise exception 'say why (1 to 500 characters)' using errcode = 'invalid_parameter_value';
  end if;
  perform private.lock_time_clock_person(v_p.person_id);
  select * into v_p from public.time_punches p where p.id = p_punch_id for update;
  if v_closing_only and (v_p.clock_out_at is not null or p_clock_in_at is distinct from v_p.clock_in_at) then
    -- Closed (or moved) while this waited for the lock.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.check_punch_times(p_clock_in_at, p_clock_out_at, p_break_minutes, v_p.clock_out_at is null);
  if (v_p.clock_in_at, v_p.clock_out_at, v_p.break_minutes)
     is not distinct from (p_clock_in_at, p_clock_out_at, p_break_minutes) then
    raise exception 'the punch already has those times' using errcode = 'invalid_parameter_value';
  end if;
  perform private.raise_punch_overlap(private.time_punch_overlap_where(
    v_p.organization_id, v_p.person_id, p_clock_in_at, p_clock_out_at, v_p.id, v_p.location_id));
  select l.timezone into v_tz from public.locations l where l.id = v_p.location_id;
  perform private.timesheet_fix_guard(v_p.organization_id, v_p.location_id, v_p.person_id,
                                      array[(v_p.clock_in_at at time zone v_tz)::date, (p_clock_in_at at time zone v_tz)::date],
                                      v_me);
  begin
    update public.time_punches p
    set clock_in_at = p_clock_in_at, clock_out_at = p_clock_out_at, break_minutes = p_break_minutes
    where p.id = v_p.id;
  exception when exclusion_violation then
    raise exception 'that person already has a punch at that time' using errcode = 'invalid_parameter_value';
  end;
  insert into public.time_punch_edits (organization_id, location_id, punch_id, old_clock_in_at, old_clock_out_at,
                                       old_break_minutes, new_clock_in_at, new_clock_out_at, new_break_minutes, reason,
                                       edited_by_person_id)
  values (v_p.organization_id, v_p.location_id, v_p.id, v_p.clock_in_at, v_p.clock_out_at, v_p.break_minutes,
          p_clock_in_at, p_clock_out_at, p_break_minutes, v_reason, v_me)
  returning id into v_id;
  return v_id;
end;
$$;

-- Same signature and rules as 20261213000200, plus the approved-timesheet rule of admin_fix_punch for
-- the added punch's local date (and a confirmed timesheet that holds it goes back to open).
create or replace function public.admin_add_punch(
  p_person_id uuid, p_location_id uuid, p_clock_in_at timestamptz, p_clock_out_at timestamptz,
  p_break_minutes integer, p_reason text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_reason text := btrim(p_reason);
  v_shift uuid;
  v_p public.time_punches%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if private.time_clock_is_mine(v_l.organization_id, p_person_id) then
    raise exception 'you cannot fix your own punches' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('time_clock_fix');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if not private.time_clock_user(v_l.organization_id, v_l.id, p_person_id) then
    raise exception 'that person cannot use the time clock here' using errcode = 'invalid_parameter_value';
  end if;
  if not private.time_clock_outranks(v_l.organization_id, v_l.id, p_person_id) then
    raise exception 'you can only fix the punches of people below you' using errcode = 'insufficient_privilege';
  end if;
  if v_reason is null or char_length(v_reason) not between 1 and 500 then
    raise exception 'say why (1 to 500 characters)' using errcode = 'invalid_parameter_value';
  end if;
  perform private.check_punch_times(p_clock_in_at, p_clock_out_at, p_break_minutes, false);
  perform private.lock_time_clock_person(p_person_id);
  perform private.raise_punch_overlap(private.time_punch_overlap_where(
    v_l.organization_id, p_person_id, p_clock_in_at, p_clock_out_at, null, v_l.id));
  perform private.timesheet_fix_guard(v_l.organization_id, v_l.id, p_person_id,
                                      array[(p_clock_in_at at time zone v_l.timezone)::date], v_me);
  select s.id into v_shift
  from public.shifts s
  join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
  where s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.assigned_person_id = p_person_id
    and s.status = 'scheduled' and sc.status = 'published'
    and s.starts_at < p_clock_out_at and s.ends_at > p_clock_in_at
  order by least(s.ends_at, p_clock_out_at) - greatest(s.starts_at, p_clock_in_at) desc, s.starts_at, s.id
  limit 1;
  begin
    insert into public.time_punches (organization_id, location_id, person_id, shift_id, clock_in_at, clock_out_at,
                                     break_minutes, source, created_by_person_id)
    values (v_l.organization_id, v_l.id, p_person_id, v_shift, p_clock_in_at, p_clock_out_at, p_break_minutes,
            'admin_fix', v_me)
    returning * into v_p;
  exception when exclusion_violation then
    raise exception 'that person already has a punch at that time' using errcode = 'invalid_parameter_value';
  end;
  insert into public.time_punch_edits (organization_id, location_id, punch_id, new_clock_in_at, new_clock_out_at,
                                       new_break_minutes, reason, edited_by_person_id)
  values (v_p.organization_id, v_p.location_id, v_p.id, p_clock_in_at, p_clock_out_at, p_break_minutes, v_reason, v_me);
  return v_p.id;
end;
$$;

-- ===========================================================================
-- PINs (signed in)
-- ===========================================================================

-- Set or change the caller's kiosk PIN in an organization (their person there). 4 to 8 digits ('a PIN
-- is 4 to 8 digits'); not one digit repeated and not a straight run up or down like 1234 or 9876
-- ('choose a harder PIN'). Resets the failure counts and any lock. An audit row 'pin_set' (no hash).
create function public.set_my_time_clock_pin(p_organization_id uuid, p_pin text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_me uuid;
  v_digits integer[];
  v_up boolean := true;
  v_down boolean := true;
  v_same boolean := true;
  i integer;
  v_existed boolean;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(p_organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('time_clock_pin');
  if p_pin is null or p_pin !~ '^[0-9]{4,8}$' then
    raise exception 'a PIN is 4 to 8 digits' using errcode = 'invalid_parameter_value';
  end if;
  v_digits := array(select substr(p_pin, g, 1)::integer from generate_series(1, char_length(p_pin)) g);
  for i in 2 .. cardinality(v_digits) loop
    v_up := v_up and v_digits[i] = v_digits[i - 1] + 1;
    v_down := v_down and v_digits[i] = v_digits[i - 1] - 1;
    v_same := v_same and v_digits[i] = v_digits[i - 1];
  end loop;
  if v_up or v_down or v_same then
    raise exception 'choose a harder PIN' using errcode = 'invalid_parameter_value';
  end if;
  v_existed := exists (select 1 from public.time_clock_pins x where x.organization_id = p_organization_id and x.person_id = v_me);
  insert into public.time_clock_pins (organization_id, person_id, pin_hash, failed_count, locked_until, day_failed_count,
                                      day_window_start, set_at)
  values (p_organization_id, v_me, extensions.crypt(p_pin, extensions.gen_salt('bf', 8)), 0, null, 0, null, now())
  on conflict (organization_id, person_id) do update
    set pin_hash = excluded.pin_hash, failed_count = 0, locked_until = null, day_failed_count = 0,
        day_window_start = null, set_at = now();
  perform private.audit_pin_event(p_organization_id, v_me, case when v_existed then 'update' else 'insert' end, 'pin_set');
end;
$$;

-- The caller's own PIN status in an organization: has_pin, locked_until (while locked), set_at.
create function public.my_time_clock_pin(p_organization_id uuid)
returns table (has_pin boolean, locked_until timestamptz, set_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(p_organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return query
  select x.person_id is not null, case when x.locked_until > now() then x.locked_until end, x.set_at
  from (select 1) one
  left join public.time_clock_pins x on x.organization_id = p_organization_id and x.person_id = v_me;
end;
$$;

-- Clear a person's PIN (they set a new one on their phone). time_clock admin at a location where the
-- person is an active member (or an organization-scope time_clock admin); never your own ('you cannot
-- clear your own PIN', 42501); the tier rule ('you can only clear the PINs of people below you',
-- 42501). An audit row 'pin_cleared'. Clearing a person with no PIN changes nothing.
create function public.clear_time_clock_pin(p_person_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_loc uuid;
  v_n integer;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select pe.organization_id into v_org from public.people pe where pe.id = p_person_id;
  if v_org is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  -- A location where the caller is a time_clock admin and the person is an active member.
  if coalesce(public.has_permission(v_org, null, 'time_clock', 'admin'), false) then
    v_loc := null;
  else
    select l.id into v_loc
    from public.locations l
    where l.organization_id = v_org
      and coalesce(public.has_permission(v_org, l.id, 'time_clock', 'admin'), false)
      and private.person_is_active_member(v_org, p_person_id)
      and exists (select 1 from public.role_assignments ra
                  where ra.person_id = p_person_id and ra.organization_id = v_org
                    and (ra.location_id is null or ra.location_id = l.id))
    order by l.id
    limit 1;
    if v_loc is null then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  if private.time_clock_is_mine(v_org, p_person_id) then
    raise exception 'you cannot clear your own PIN' using errcode = 'insufficient_privilege';
  end if;
  if not private.time_clock_outranks(v_org, v_loc, p_person_id) then
    raise exception 'you can only clear the PINs of people below you' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('time_clock_kiosk_admin');
  delete from public.time_clock_pins x where x.organization_id = v_org and x.person_id = p_person_id;
  get diagnostics v_n = row_count;
  if v_n > 0 then
    perform private.audit_pin_event(v_org, p_person_id, 'delete', 'pin_cleared');
  end if;
end;
$$;

-- The people who may use the time clock at a location (active members with time_clock >= edit there)
-- and whether each has a PIN or is locked. time_clock admin there. At most 2000, by name.
create function public.time_clock_pin_people(p_location_id uuid)
returns table (person_id uuid, first_name text, last_name text, preferred_name text, has_pin boolean,
               locked_until timestamptz)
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
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return query
  select pe.id, pe.first_name, pe.last_name, pe.preferred_name, x.person_id is not null,
         case when x.locked_until > now() then x.locked_until end
  from private.staffing_location_people(v_l.organization_id, v_l.id, 'time_clock', 'edit') sp (pid)
  join public.people pe on pe.id = sp.pid and pe.organization_id = v_l.organization_id
  left join public.time_clock_pins x on x.organization_id = v_l.organization_id and x.person_id = pe.id
  order by pe.last_name, pe.first_name, pe.id
  limit private.max_timesheet_rows();
end;
$$;

-- ===========================================================================
-- Kiosk admin (signed in)
-- ===========================================================================

-- Make a kiosk at a location: time_clock admin there with a person in the organization. The name is 1
-- to 100 characters ('name the kiosk (1 to 100 characters)'). Returns the kiosk's id and its device
-- token (32 random bytes as hex), shown once and never again: only its sha256 is kept.
create function public.create_time_clock_kiosk(p_location_id uuid, p_name text)
returns table (kiosk_id uuid, token text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_name text := btrim(p_name);
  v_token text := encode(extensions.gen_random_bytes(32), 'hex');
  v_id uuid;
begin
  select * into v_l from public.locations l where l.id = p_location_id;
  v_me := private.time_clock_admin_me(v_l);
  perform private.enforce_write_limit('time_clock_kiosk_admin');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_name is null or char_length(v_name) not between 1 and 100 then
    raise exception 'name the kiosk (1 to 100 characters)' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.time_clock_kiosks (organization_id, location_id, name, token_hash, created_by_person_id)
  values (v_l.organization_id, v_l.id, v_name, extensions.digest(v_token, 'sha256'), v_me)
  returning id into v_id;
  return query select v_id, v_token;
end;
$$;

-- The kiosks of a location (revoked ones included), newest first: time_clock admin there. At most 200.
create function public.time_clock_kiosks_list(p_location_id uuid)
returns table (id uuid, name text, created_by_name text, created_at timestamptz, last_used_at timestamptz,
               locked_until timestamptz, revoked_at timestamptz)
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
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return query
  select k.id, k.name, private.time_clock_person_name(k.organization_id, k.created_by_person_id), k.created_at,
         k.last_used_at, case when k.locked_until > now() then k.locked_until end, k.revoked_at
  from public.time_clock_kiosks k
  where k.organization_id = v_l.organization_id and k.location_id = v_l.id
  order by k.created_at desc, k.id
  limit 200;
end;
$$;

-- The kiosk of p_kiosk_id for a time_clock admin at its location (locked); 42501 otherwise.
create function private.kiosk_for_admin(p_kiosk_id uuid)
returns public.time_clock_kiosks
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k public.time_clock_kiosks%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_k from public.time_clock_kiosks k where k.id = p_kiosk_id for update;
  if not found or public.has_permission(v_k.organization_id, v_k.location_id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return v_k;
end;
$$;
revoke all on function private.kiosk_for_admin(uuid) from public, anon, authenticated;

-- Revoke a kiosk (final: its token never works again). Revoking a revoked kiosk changes nothing.
create function public.revoke_time_clock_kiosk(p_kiosk_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k public.time_clock_kiosks%rowtype;
begin
  v_k := private.kiosk_for_admin(p_kiosk_id);
  if v_k.revoked_at is not null then
    return;
  end if;
  perform private.enforce_write_limit('time_clock_kiosk_admin');
  update public.time_clock_kiosks k set revoked_at = now() where k.id = v_k.id;
end;
$$;

-- Unlock a kiosk locked by wrong PINs (the counter starts again). 22023 'this kiosk is revoked'.
create function public.unlock_time_clock_kiosk(p_kiosk_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k public.time_clock_kiosks%rowtype;
begin
  v_k := private.kiosk_for_admin(p_kiosk_id);
  if v_k.revoked_at is not null then
    raise exception 'this kiosk is revoked' using errcode = 'invalid_parameter_value';
  end if;
  perform private.enforce_write_limit('time_clock_kiosk_admin');
  update public.time_clock_kiosks k
  set locked_until = null, failed_pins_count = 0, failed_pins_window_start = null
  where k.id = v_k.id;
end;
$$;

-- ===========================================================================
-- The kiosk (anon only: no signed-in user; the device token is the credential)
-- ===========================================================================

-- The kiosk of a device token: its sha256 among unrevoked kiosks, looked up first. Unknown, revoked
-- or malformed: 42501 'this kiosk is not set up'. A JWT with a sub (a signed-in caller) is refused
-- ('not allowed'). The kiosk's location must be live with time_clock on ('not allowed'). p_lock: lock
-- the kiosk row (the PIN functions serialize per kiosk, so the counts are exact).
create function private.kiosk_for_token(p_token text, p_lock boolean)
returns public.time_clock_kiosks
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k public.time_clock_kiosks%rowtype;
begin
  if p_token is not null and p_token ~ '^[0-9a-f]{64}$' then
    if p_lock then
      select * into v_k from public.time_clock_kiosks k
      where k.token_hash = extensions.digest(p_token, 'sha256') and k.revoked_at is null
      for update;
    else
      select * into v_k from public.time_clock_kiosks k
      where k.token_hash = extensions.digest(p_token, 'sha256') and k.revoked_at is null;
    end if;
  end if;
  if v_k.id is null then
    raise exception 'this kiosk is not set up' using errcode = 'insufficient_privilege';
  end if;
  if (select auth.uid()) is not null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from public.locations l
                 where l.id = v_k.location_id and l.organization_id = v_k.organization_id and l.archived_at is null)
     or not private.module_enabled_at(v_k.location_id, 'time_clock') then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return v_k;
end;
$$;

-- Note the kiosk was used (at most once a minute).
create function private.kiosk_touch(p_kiosk_id uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  update public.time_clock_kiosks k set last_used_at = now()
  where k.id = p_kiosk_id and (k.last_used_at is null or k.last_used_at < now() - interval '1 minute')
$$;

-- Check a PIN at a kiosk. Never raises for a wrong PIN (the counts must survive the call): returns
--   kiosk_locked   (locked_until) the kiosk is locked, or this wrong PIN locked it (20 in an hour)
--   person_locked  (locked_until) the person is locked, or this wrong PIN locked them (5 in a row)
--   pin_turned_off this wrong PIN was the 10th in 24 hours: the PIN is deleted
--   wrong_pin      a wrong PIN, or a person who is unknown, not on the roster or without a PIN
--                  (checked against the dummy hash: the same work and the same answer)
--   ok             the PIN is right (the person's count of wrong PINs in a row starts again)
create function private.kiosk_pin_check(p_k public.time_clock_kiosks, p_person_id uuid, p_pin text)
returns table (result text, locked_until timestamptz)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_now timestamptz := now();
  v_pin public.time_clock_pins%rowtype;
  v_hash text;
  v_ok boolean;
  v_result text;
  v_locked timestamptz;
  v_kc integer;
  v_klocked timestamptz;
begin
  if p_k.locked_until > v_now then
    return query select 'kiosk_locked'::text, p_k.locked_until;
    return;
  end if;
  if p_person_id is not null and private.time_clock_user(p_k.organization_id, p_k.location_id, p_person_id) then
    select * into v_pin from public.time_clock_pins x
    where x.organization_id = p_k.organization_id and x.person_id = p_person_id
    for update;
  end if;
  if v_pin.person_id is not null and v_pin.locked_until > v_now then
    return query select 'person_locked'::text, v_pin.locked_until;
    return;
  end if;
  v_hash := coalesce(v_pin.pin_hash, private.time_clock_dummy_pin_hash());
  -- Always one bcrypt computation, whatever the input.
  v_ok := extensions.crypt(coalesce(p_pin, ''), v_hash) = v_hash
          and v_pin.person_id is not null and p_pin ~ '^[0-9]{4,8}$';
  if v_ok then
    if v_pin.failed_count > 0 then
      update public.time_clock_pins x set failed_count = 0
      where x.organization_id = v_pin.organization_id and x.person_id = v_pin.person_id;
    end if;
    return query select 'ok'::text, null::timestamptz;
    return;
  end if;

  v_result := 'wrong_pin';
  if v_pin.person_id is not null then
    v_pin.failed_count := v_pin.failed_count + 1;
    if v_pin.day_window_start is null or v_pin.day_window_start <= v_now - interval '24 hours' then
      v_pin.day_window_start := v_now;
      v_pin.day_failed_count := 1;
    else
      v_pin.day_failed_count := v_pin.day_failed_count + 1;
    end if;
    if v_pin.day_failed_count >= private.pin_off_after() then
      delete from public.time_clock_pins x
      where x.organization_id = v_pin.organization_id and x.person_id = v_pin.person_id;
      perform private.audit_pin_event(v_pin.organization_id, v_pin.person_id, 'delete', 'pin_turned_off');
      v_result := 'pin_turned_off';
    else
      if v_pin.failed_count >= private.pin_lock_after() then
        v_pin.failed_count := 0;
        v_pin.locked_until := v_now + make_interval(mins => private.pin_lock_minutes());
        v_locked := v_pin.locked_until;
        v_result := 'person_locked';
      end if;
      update public.time_clock_pins x
      set failed_count = v_pin.failed_count, locked_until = v_pin.locked_until,
          day_failed_count = v_pin.day_failed_count, day_window_start = v_pin.day_window_start
      where x.organization_id = v_pin.organization_id and x.person_id = v_pin.person_id;
    end if;
  end if;

  -- Every wrong PIN counts against the kiosk (20 in an hour lock it for an hour).
  update public.time_clock_kiosks k
  set failed_pins_window_start = case when k.failed_pins_window_start is null
                                        or k.failed_pins_window_start <= v_now - interval '1 hour'
                                      then v_now else k.failed_pins_window_start end,
      failed_pins_count = case when k.failed_pins_window_start is null
                                 or k.failed_pins_window_start <= v_now - interval '1 hour'
                               then 1 else k.failed_pins_count + 1 end
  where k.id = p_k.id
  returning k.failed_pins_count into v_kc;
  if v_kc >= private.kiosk_lock_after() then
    v_klocked := v_now + make_interval(mins => private.kiosk_lock_minutes());
    update public.time_clock_kiosks k
    set locked_until = v_klocked, failed_pins_count = 0, failed_pins_window_start = null
    where k.id = p_k.id;
    return query select 'kiosk_locked'::text, v_klocked;
    return;
  end if;
  return query select v_result, v_locked;
end;
$$;

-- The name a kiosk shows: preferred name (or first name) and the last initial with a period.
create function private.kiosk_display_name(p_organization_id uuid, p_person_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select btrim(coalesce(nullif(btrim(pe.preferred_name), ''), pe.first_name)
               || coalesce(' ' || nullif(left(btrim(pe.last_name), 1), '') || '.', ''))
  from public.people pe where pe.id = p_person_id and pe.organization_id = p_organization_id
$$;

revoke all on function
  private.kiosk_for_token(text, boolean),
  private.kiosk_touch(uuid),
  private.kiosk_pin_check(public.time_clock_kiosks, uuid, text),
  private.kiosk_display_name(uuid, uuid)
from public, anon, authenticated;

-- The kiosk's screen: its name, the location's name and zone, locked_until (while locked), and one
-- row per person on its roster (active members with time_clock >= edit at the location who have a
-- PIN): person_id and display_name, by display name. The kiosk columns repeat on every row; with
-- nobody on the roster there is one row with person_id and display_name null. No clocked-in state.
-- At most 1000 people. Notes last_used_at (at most once a minute).
create function public.kiosk_roster(p_token text)
returns table (kiosk_name text, location_name text, location_timezone text, locked_until timestamptz,
               person_id uuid, display_name text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k public.time_clock_kiosks%rowtype;
  v_l public.locations%rowtype;
  v_locked timestamptz;
  v_n integer := 0;
  v_r record;
begin
  v_k := private.kiosk_for_token(p_token, false);
  select * into v_l from public.locations l where l.id = v_k.location_id;
  perform private.kiosk_touch(v_k.id);
  v_locked := case when v_k.locked_until > now() then v_k.locked_until end;
  for v_r in
    select pe.id, private.kiosk_display_name(v_k.organization_id, pe.id) as dn
    from private.staffing_location_people(v_k.organization_id, v_k.location_id, 'time_clock', 'edit') sp (pid)
    join public.people pe on pe.id = sp.pid and pe.organization_id = v_k.organization_id
    join public.time_clock_pins x on x.organization_id = v_k.organization_id and x.person_id = pe.id
    order by 2, pe.id
    limit private.max_kiosk_roster()
  loop
    v_n := v_n + 1;
    return query select v_k.name, v_l.name, v_l.timezone, v_locked, v_r.id, v_r.dn;
  end loop;
  if v_n = 0 then
    return query select v_k.name, v_l.name, v_l.timezone, v_locked, null::uuid, null::text;
  end if;
end;
$$;

-- Check a person's PIN at the kiosk. result first (see private.kiosk_pin_check); on ok also the
-- person's display name and their open punch, if any (anywhere in the organization): its id, clock-in
-- time, the location's name and whether it is here.
create function public.kiosk_check(p_token text, p_person_id uuid, p_pin text)
returns table (result text, locked_until timestamptz, display_name text, open_punch_id uuid,
               open_clock_in_at timestamptz, open_location_name text, open_here boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k public.time_clock_kiosks%rowtype;
  v_c record;
begin
  v_k := private.kiosk_for_token(p_token, true);
  select * into v_c from private.kiosk_pin_check(v_k, p_person_id, p_pin);
  if v_c.result <> 'ok' then
    return query select v_c.result, v_c.locked_until, null::text, null::uuid, null::timestamptz, null::text, null::boolean;
    return;
  end if;
  return query
  select 'ok'::text, null::timestamptz, private.kiosk_display_name(v_k.organization_id, p_person_id), p.id, p.clock_in_at,
         l.name, p.location_id = v_k.location_id
  from (select 1) one
  left join public.time_punches p on p.person_id = p_person_id and p.organization_id = v_k.organization_id
                                  and p.clock_out_at is null
  left join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
  limit 1;
end;
$$;

-- Clock a person in at the kiosk's location. result first; on ok the punch's id and clock-in time.
-- The rules of clock_in (private.time_clock_do_in, source 'kiosk', clock_in_geo 'kiosk'; phones-only
-- settings and the location check do not apply). The same submission id again gives the first punch
-- back. Refusals other than the PIN (already clocked in, overlap, write limit) raise as clock_in does.
create function public.kiosk_clock_in(p_token text, p_person_id uuid, p_pin text, p_client_submission_id uuid)
returns table (result text, locked_until timestamptz, punch_id uuid, clock_in_at timestamptz)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k public.time_clock_kiosks%rowtype;
  v_l public.locations%rowtype;
  v_c record;
  v_id uuid;
begin
  v_k := private.kiosk_for_token(p_token, true);
  select * into v_c from private.kiosk_pin_check(v_k, p_person_id, p_pin);
  if v_c.result <> 'ok' then
    return query select v_c.result, v_c.locked_until, null::uuid, null::timestamptz;
    return;
  end if;
  select * into v_l from public.locations l where l.id = v_k.location_id;
  v_id := private.time_clock_do_in(v_l, p_person_id, null, p_client_submission_id, 'kiosk', v_k.id, null, null, null);
  perform private.kiosk_touch(v_k.id);
  return query select 'ok'::text, null::timestamptz, p.id, p.clock_in_at from public.time_punches p where p.id = v_id;
end;
$$;

-- Clock a person out at the kiosk. result first; on ok the clock-out time and the worked minutes.
-- Only the person's own open punch at this kiosk's location ('you are clocked in at <location>; clock
-- out there'; 'you are not clocked in' otherwise). The rules of clock_out (private.time_clock_do_out,
-- clock_out_kiosk_id, clock_out_geo 'kiosk'). The same submission id again for the same punch gives it
-- back; for another punch 'that submission id was already used'.
create function public.kiosk_clock_out(p_token text, p_person_id uuid, p_pin text, p_punch_id uuid,
                                       p_break_minutes integer, p_client_submission_id uuid)
returns table (result text, locked_until timestamptz, clock_out_at timestamptz, worked_minutes integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_k public.time_clock_kiosks%rowtype;
  v_c record;
  v_p public.time_punches%rowtype;
  v_where text;
begin
  v_k := private.kiosk_for_token(p_token, true);
  select * into v_c from private.kiosk_pin_check(v_k, p_person_id, p_pin);
  if v_c.result <> 'ok' then
    return query select v_c.result, v_c.locked_until, null::timestamptz, null::integer;
    return;
  end if;
  if p_client_submission_id is null then
    raise exception 'a punch needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  -- A replay: the punch this id already closed.
  select * into v_p from public.time_punches p
  where p.person_id = p_person_id and p.clock_out_submission_id = p_client_submission_id;
  if found then
    if v_p.id is distinct from p_punch_id then
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    return query select 'ok'::text, null::timestamptz, v_p.clock_out_at,
                        private.time_clock_worked_minutes(v_p.clock_in_at, v_p.clock_out_at, v_p.break_minutes);
    return;
  end if;
  select * into v_p from public.time_punches p
  where p.id = p_punch_id and p.person_id = p_person_id and p.organization_id = v_k.organization_id;
  if not found or v_p.clock_out_at is not null then
    raise exception 'you are not clocked in' using errcode = 'invalid_parameter_value';
  end if;
  if v_p.location_id <> v_k.location_id then
    select l.name into v_where from public.locations l where l.id = v_p.location_id;
    raise exception 'you are clocked in at %; clock out there', v_where using errcode = 'invalid_parameter_value';
  end if;
  perform private.time_clock_do_out(v_p.id, p_break_minutes, p_client_submission_id, 'kiosk', v_k.id, null, null, null);
  perform private.kiosk_touch(v_k.id);
  return query
  select 'ok'::text, null::timestamptz, p.clock_out_at,
         private.time_clock_worked_minutes(p.clock_in_at, p.clock_out_at, p.break_minutes)
  from public.time_punches p where p.id = v_p.id;
end;
$$;

-- ===========================================================================
-- Grants
-- ===========================================================================
revoke all on function
  public.time_clock_settings_get(uuid),
  public.set_time_clock_settings(uuid, text, date, integer, integer),
  public.time_clock_location_settings_get(uuid),
  public.set_time_clock_location_settings(uuid, text, double precision, double precision, integer, boolean),
  public.pay_period_for(uuid, date),
  public.pay_periods_near(uuid, date),
  public.timesheet_summary(uuid, date),
  public.timesheet_status(uuid, uuid, date),
  public.timesheet_detail(uuid, uuid, date),
  public.my_timesheets(date),
  public.confirm_timesheet(uuid, date),
  public.approve_timesheet(uuid, uuid, date),
  public.approve_timesheets(uuid, date, uuid[]),
  public.reopen_timesheet(uuid, uuid, date, text),
  public.payroll_report(uuid, uuid, date),
  public.set_my_time_clock_pin(uuid, text),
  public.my_time_clock_pin(uuid),
  public.clear_time_clock_pin(uuid),
  public.time_clock_pin_people(uuid),
  public.create_time_clock_kiosk(uuid, text),
  public.time_clock_kiosks_list(uuid),
  public.revoke_time_clock_kiosk(uuid),
  public.unlock_time_clock_kiosk(uuid)
from public, anon, authenticated;
grant execute on function
  public.time_clock_settings_get(uuid),
  public.set_time_clock_settings(uuid, text, date, integer, integer),
  public.time_clock_location_settings_get(uuid),
  public.set_time_clock_location_settings(uuid, text, double precision, double precision, integer, boolean),
  public.pay_period_for(uuid, date),
  public.pay_periods_near(uuid, date),
  public.timesheet_summary(uuid, date),
  public.timesheet_status(uuid, uuid, date),
  public.timesheet_detail(uuid, uuid, date),
  public.my_timesheets(date),
  public.confirm_timesheet(uuid, date),
  public.approve_timesheet(uuid, uuid, date),
  public.approve_timesheets(uuid, date, uuid[]),
  public.reopen_timesheet(uuid, uuid, date, text),
  public.payroll_report(uuid, uuid, date),
  public.set_my_time_clock_pin(uuid, text),
  public.my_time_clock_pin(uuid),
  public.clear_time_clock_pin(uuid),
  public.time_clock_pin_people(uuid),
  public.create_time_clock_kiosk(uuid, text),
  public.time_clock_kiosks_list(uuid),
  public.revoke_time_clock_kiosk(uuid),
  public.unlock_time_clock_kiosk(uuid)
to authenticated, service_role;

-- The kiosk functions: anon only (the kiosk's server sends the device token with the plain anon key;
-- no service-role key, and a signed-in user never reaches them).
revoke all on function
  public.kiosk_roster(text),
  public.kiosk_check(text, uuid, text),
  public.kiosk_clock_in(text, uuid, text, uuid),
  public.kiosk_clock_out(text, uuid, text, uuid, integer, uuid)
from public, anon, authenticated, service_role;
grant execute on function
  public.kiosk_roster(text),
  public.kiosk_check(text, uuid, text),
  public.kiosk_clock_in(text, uuid, text, uuid),
  public.kiosk_clock_out(text, uuid, text, uuid, integer, uuid)
to anon;
