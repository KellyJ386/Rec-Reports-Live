-- Phase 5 slice 5c: time clock (module `time_clock`, domain `time-clock`; docs/plans/phase-5.md
-- "Slice 5c"). Staff clock themselves in and out; time_clock admins see the day's shifts and punches
-- with flags and fix punches with a reason. Built with the Phase 4 and 5 review lessons from the start:
--   * every write is a SECURITY DEFINER RPC (search_path '', in-body checks); tenants get SELECT
--     policies only and service_role gets no SELECT on any table here (the worker calls the
--     functions at the end of this file);
--   * app punches take server time only (now()); a phone's clock is never asked for. Each app write
--     takes a required client submission id: the same person sending it again gets the first
--     punch back and nothing is written (also over the write limit);
--   * per-person write limits (PT429); the sweep's events are capped per location per clock hour;
--   * events carry ids and times only, never a reason or a name;
--   * the fix reason is free text: redacted in the audit log, never in an event or a notification;
--   * every loop and every read is bounded; every level check goes through has_permission /
--     person_effective_level, so a module switched off at a location refuses there.
--   * no GPS or location check in the pilot; timesheets and payroll export are Phase 6.
--
--   time_punches         one clock-in (and its clock-out) of a person at a location, optionally for
--                        one of their published shifts there. One open punch per person (partial
--                        unique index); a person's punches never overlap (exclusion constraint).
--                        source app (clock_in / clock_out) or admin_fix (admin_add_punch).
--   time_punch_edits     append-only fix history: old and new times and break, the reason (1 to 500
--                        characters), who and when. A missed punch an admin added has an edit row
--                        with no old values.
--   time_clock_no_shows  the sweep's memory: one row per shift it reported as a no-show (event_id
--                        null when the location's hourly cap held the event back).
--
-- Module (key seeded in 20261111000200; defaults staff edit / manager admin / admin admin):
--   time_clock  edit: clock yourself in and out at the location and read your own punches;
--               admin: the day's shifts and punches with flags at the location, fix a punch (not
--               your own) and add a missed punch (not for yourself), the admin home counts.
--
-- Flags (computed on read by private.time_clock_rows, never stored):
--   late              the first punch of a shift clocked in more than 5 minutes after it started
--   early_out         the last punch of a shift clocked out more than 5 minutes before it ended
--   no_show           a published shift that started more than 15 minutes ago, assigned to someone
--                     who may use the time clock there, with no punch linked to it and no punch of
--                     that person overlapping it
--   missed_clock_out  a punch still open more than 16 hours after it began
--   unscheduled       a punch linked to no shift
--
-- Events (schema_version 1; ids and times only; none is a workflow trigger), from the sweep
-- public.flag_time_clock_exceptions (/api/cron/time-clock, every 15 minutes):
--   shift.no_show                once per shift (time_clock_no_shows): shift_id, location_id,
--                                person_id, starts_at, ends_at, anchor_at. At most 30 per location
--                                per clock hour. Tells the staff_schedule and time_clock admins at
--                                the location while it is still a no-show.
--   time_punch.missed_clock_out  once per punch (time_punches.missed_clock_out_flagged_at): punch_id,
--                                location_id, person_id, clock_in_at, anchor_at. At most 30 per
--                                location per clock hour. Tells the person and the time_clock admins
--                                at the location while the punch is still open.

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261212000100, every earlier row kept, Phase 5c rows added.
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
    ('time_clock_punch', 20,  3600),  -- clock_in, clock_out (a replay is free): 20 per hour
    ('time_clock_fix',  120,  600)    -- admin_fix_punch, admin_add_punch: 120 per 10 minutes
$$;

-- Late: the first punch of a shift clocked in more than this many minutes after it started.
create function private.time_clock_late_minutes()
returns integer language sql immutable set search_path = '' as $$ select 5 $$;
-- Early out: the last punch of a shift clocked out more than this many minutes before it ended.
create function private.time_clock_early_minutes()
returns integer language sql immutable set search_path = '' as $$ select 5 $$;
-- No show: this many minutes after a shift started with no punch.
create function private.time_clock_no_show_minutes()
returns integer language sql immutable set search_path = '' as $$ select 15 $$;
-- Missed clock-out: a punch open this many hours.
create function private.time_clock_missed_out_hours()
returns integer language sql immutable set search_path = '' as $$ select 16 $$;
-- clock_in links a shift that is current or starts within this many minutes.
create function private.time_clock_link_minutes()
returns integer language sql immutable set search_path = '' as $$ select 60 $$;
-- The sweep looks back this many hours for no-shows (older shifts are never reported).
create function private.time_clock_no_show_lookback_hours()
returns integer language sql immutable set search_path = '' as $$ select 12 $$;
-- At most this many shift.no_show and this many time_punch.missed_clock_out events per location per
-- clock hour (each type has its own count).
create function private.max_time_clock_events_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 30 $$;
-- At most this many rows from time_clock_day and my_punches.
create function private.max_time_clock_rows()
returns integer language sql immutable set search_path = '' as $$ select 5000 $$;

revoke all on function
  private.time_clock_late_minutes(),
  private.time_clock_early_minutes(),
  private.time_clock_no_show_minutes(),
  private.time_clock_missed_out_hours(),
  private.time_clock_link_minutes(),
  private.time_clock_no_show_lookback_hours(),
  private.max_time_clock_events_per_hour(),
  private.max_time_clock_rows()
from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- time_punches ------------------------------------------------------------------------
create table public.time_punches (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  person_id uuid not null,
  shift_id uuid,                            -- the person's own shift at this location, in a published schedule
  clock_in_at timestamptz not null,
  clock_out_at timestamptz,                 -- null: still clocked in
  break_minutes integer not null default 0 check (break_minutes between 0 and 480),
  source text not null check (source in ('app', 'admin_fix')),
  client_submission_id uuid,                -- clock_in's id for an offline retry; unique per person
  clock_out_submission_id uuid,             -- clock_out's id for an offline retry; unique per person
  created_by_person_id uuid,                -- the admin who added a missed punch (source admin_fix)
  missed_clock_out_flagged_at timestamptz,  -- when the sweep reported it still open (once per punch)
  missed_clock_out_event_id uuid,           -- that event (null when the hourly cap held it back; not a reference)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (person_id, client_submission_id),
  unique (person_id, clock_out_submission_id),
  constraint time_punches_out_after_in check (clock_out_at is null or clock_out_at > clock_in_at),
  constraint time_punches_at_most_24h check (clock_out_at is null or clock_out_at <= clock_in_at + interval '24 hours'),
  constraint time_punches_break_fits check (
    (clock_out_at is null and break_minutes = 0)
    or (clock_out_at is not null and make_interval(mins => break_minutes) < clock_out_at - clock_in_at)),
  constraint time_punches_app check (source <> 'app' or (client_submission_id is not null and created_by_person_id is null)),
  constraint time_punches_admin check (source <> 'admin_fix' or (client_submission_id is null and created_by_person_id is not null)),
  constraint time_punches_out_submission check (clock_out_submission_id is null or clock_out_at is not null),
  constraint time_punches_flagged check (missed_clock_out_event_id is null or missed_clock_out_flagged_at is not null),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (person_id, organization_id) references public.people (id, organization_id),
  foreign key (shift_id, organization_id, location_id) references public.shifts (id, organization_id, location_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id),
  -- A person's punches never overlap (an open punch runs to infinity). organization_id first so the
  -- DETAIL can only print a row of the caller's own tenant; the RPCs check first and turn a race-time
  -- violation into plain words. Built-in tstzrange only (no custom range type).
  constraint time_punches_no_overlap exclude using gist (
    organization_id with =,
    person_id with =,
    tstzrange(clock_in_at, clock_out_at, '[)') with &&)
);
-- One open punch per person.
create unique index time_punches_one_open_key on public.time_punches (person_id) where clock_out_at is null;
create index time_punches_location_idx on public.time_punches (location_id, organization_id, clock_in_at);
create index time_punches_person_idx on public.time_punches (person_id, organization_id, clock_in_at);
create index time_punches_shift_idx on public.time_punches (shift_id, organization_id, location_id) where shift_id is not null;
create index time_punches_created_by_idx on public.time_punches (created_by_person_id, organization_id)
  where created_by_person_id is not null;
create index time_punches_open_idx on public.time_punches (clock_in_at) where clock_out_at is null;

-- time_punch_edits ----------------------------------------------------------------------
-- Append-only. old_* null: the admin added a missed punch (admin_add_punch).
create table public.time_punch_edits (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  punch_id uuid not null,
  old_clock_in_at timestamptz,
  old_clock_out_at timestamptz,
  old_break_minutes integer check (old_break_minutes is null or old_break_minutes between 0 and 480),
  new_clock_in_at timestamptz not null,
  new_clock_out_at timestamptz,
  new_break_minutes integer not null check (new_break_minutes between 0 and 480),
  reason text not null check (char_length(reason) between 1 and 500 and reason = btrim(reason)),
  edited_by_person_id uuid not null,
  edited_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint time_punch_edits_old check ((old_clock_in_at is null) = (old_break_minutes is null)
                                         and (old_clock_out_at is null or old_clock_in_at is not null)),
  foreign key (punch_id, organization_id, location_id)
    references public.time_punches (id, organization_id, location_id) on delete cascade,
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (edited_by_person_id, organization_id) references public.people (id, organization_id)
);
create index time_punch_edits_punch_idx on public.time_punch_edits (punch_id, organization_id, location_id, edited_at);
create index time_punch_edits_location_idx on public.time_punch_edits (organization_id, location_id);
create index time_punch_edits_edited_by_idx on public.time_punch_edits (edited_by_person_id, organization_id);

-- time_clock_no_shows -------------------------------------------------------------------
-- The sweep's memory: shift.no_show once per shift.
create table public.time_clock_no_shows (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  shift_id uuid not null,
  person_id uuid not null,                  -- the assignee when it was reported
  shift_starts_at timestamptz not null,     -- the shift's start when it was reported
  event_id uuid,                            -- the shift.no_show event (null: held back by the hourly cap; not a reference)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (shift_id),
  foreign key (shift_id, organization_id, location_id) references public.shifts (id, organization_id, location_id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (person_id, organization_id) references public.people (id, organization_id)
);
create index time_clock_no_shows_shift_idx on public.time_clock_no_shows (shift_id, organization_id, location_id);
create index time_clock_no_shows_location_idx on public.time_clock_no_shows (organization_id, location_id, shift_starts_at);
create index time_clock_no_shows_person_idx on public.time_clock_no_shows (person_id, organization_id);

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
      and c.relname in ('time_punches', 'time_punch_edits', 'time_clock_no_shows')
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
create trigger time_punches_timestamps before insert or update on public.time_punches
  for each row execute function private.tg_set_timestamps();
create trigger time_punches_immutable before update on public.time_punches
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'person_id', 'source', 'client_submission_id', 'created_by_person_id');
create trigger time_punch_edits_timestamps before insert on public.time_punch_edits
  for each row execute function private.tg_set_timestamps();
-- immutable-organization_id trigger (catalog guard), on top of append-only below
create trigger time_punch_edits_immutable before update on public.time_punch_edits
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'punch_id');
-- History is written once, inside the RPCs. UPDATE, DELETE and TRUNCATE raise for every role, the
-- owner included; a DELETE passes only as the cascade of deleting the punch (or its organization).
create trigger time_punch_edits_append_only before update or delete on public.time_punch_edits
  for each row execute function private.tg_append_only('public.time_punches', 'punch_id');
create trigger time_punch_edits_append_only_truncate before truncate on public.time_punch_edits
  for each statement execute function private.tg_append_only();
create trigger time_clock_no_shows_timestamps before insert or update on public.time_clock_no_shows
  for each row execute function private.tg_set_timestamps();
create trigger time_clock_no_shows_immutable before update on public.time_clock_no_shows
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'shift_id', 'person_id', 'shift_starts_at');

-- Audit. The fix reason is free text: redacted.
do $$
begin
  perform private.enable_audit('public.time_punches');
  perform private.enable_audit('public.time_punch_edits', 'id', array['reason']);
  perform private.enable_audit('public.time_clock_no_shows');
end;
$$;

-- ===========================================================================
-- Seeded module defaults (plan): time_clock edit / admin / admin (already so since
-- 20261111000200; restated so the plan's levels hold whatever happened since)
-- ===========================================================================
update public.role_default_permissions d set level = v.level::public.permission_level
from public.roles r, (values ('staff', 'time_clock', 'edit'), ('manager', 'time_clock', 'admin'),
                             ('admin', 'time_clock', 'admin'))
                     v (role_key, module_key, level)
where d.role_id = r.id and r.organization_id is null and r.key = v.role_key and d.module_key = v.module_key
  and d.level is distinct from v.level::public.permission_level;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.time_punches enable row level security;
alter table public.time_punch_edits enable row level security;
alter table public.time_clock_no_shows enable row level security;

-- Your own punches (time_clock >= view at the location); a time_clock admin there reads all.
create policy time_punches_select on public.time_punches for select to authenticated
  using (public.has_permission(organization_id, location_id, 'time_clock', 'admin')
         or (person_id in (select private.my_person_ids())
             and public.has_permission(organization_id, location_id, 'time_clock', 'view')));
-- The fixes of your own punches (time_clock >= view); a time_clock admin at the location reads all.
create policy time_punch_edits_select on public.time_punch_edits for select to authenticated
  using (public.has_permission(organization_id, location_id, 'time_clock', 'admin')
         or (public.has_permission(organization_id, location_id, 'time_clock', 'view')
             and exists (select 1 from public.time_punches p
                         where p.id = punch_id and p.organization_id = time_punch_edits.organization_id
                           and p.person_id in (select private.my_person_ids()))));
create policy time_clock_no_shows_select on public.time_clock_no_shows for select to authenticated
  using (public.has_permission(organization_id, location_id, 'time_clock', 'admin'));

revoke all on table public.time_punches, public.time_punch_edits, public.time_clock_no_shows
from public, anon, authenticated, service_role;
-- Reads only, for signed-in people. service_role reads none of these tables; the worker calls the
-- SECURITY DEFINER functions below. Every write is an RPC.
grant select on table public.time_punches, public.time_punch_edits, public.time_clock_no_shows to authenticated;

-- ===========================================================================
-- Helpers
-- ===========================================================================

-- May p_person use the time clock at p_location: an active member of the organization (not
-- archived, an enabled account, a live role) with time_clock >= edit there.
create function private.time_clock_user(p_organization_id uuid, p_location_id uuid, p_person_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_person_id is not null
     and exists (select 1 from public.people p
                 where p.id = p_person_id and p.organization_id = p_organization_id and p.archived_at is null)
     and private.person_is_active_member(p_organization_id, p_person_id)
     and coalesce(private.person_effective_level(p_organization_id, p_person_id, p_location_id, 'time_clock') >= 'edit',
                  false)
$$;

-- The caller's person for a location's organization, with time_clock >= edit at the location; 42501
-- otherwise (also for a platform admin with no person there).
create function private.time_clock_me(p_l public.locations)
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
  if p_l.id is null or public.has_permission(p_l.organization_id, p_l.id, 'time_clock', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(p_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return v_me;
end;
$$;

-- The flags of a location's punches and published shifts whose day (the linked shift's start, else
-- the clock-in time) falls in [p_from, p_to), as of p_now. One row per punch (with its linked shift)
-- and one row per shift with no punch linked to it and no punch of its assignee overlapping it.
-- Shifts: scheduled, assigned, in a published schedule. Bounded by the caller (a day).
create function private.time_clock_rows(
  p_organization_id uuid, p_location_id uuid, p_from timestamptz, p_to timestamptz, p_now timestamptz)
returns table (shift_id uuid, punch_id uuid, person_id uuid, position_id uuid, shift_starts_at timestamptz,
               shift_ends_at timestamptz, clock_in_at timestamptz, clock_out_at timestamptz, break_minutes integer,
               source text, late boolean, early_out boolean, no_show boolean, missed_clock_out boolean,
               unscheduled boolean)
language sql
stable
security definer
set search_path = ''
as $$
  with pu as (
    select p.id, p.person_id, p.shift_id, p.clock_in_at, p.clock_out_at, p.break_minutes, p.source,
           s.position_id, s.starts_at, s.ends_at,
           row_number() over (partition by p.shift_id order by p.clock_in_at, p.id) as rn_first,
           row_number() over (partition by p.shift_id order by p.clock_in_at desc, p.id desc) as rn_last
    from public.time_punches p
    left join public.shifts s on s.id = p.shift_id and s.organization_id = p.organization_id
    where p.organization_id = p_organization_id and p.location_id = p_location_id
      and coalesce(s.starts_at, p.clock_in_at) >= p_from and coalesce(s.starts_at, p.clock_in_at) < p_to
  ),
  sh as (
    select s.id, s.assigned_person_id, s.position_id, s.starts_at, s.ends_at
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    where s.organization_id = p_organization_id and s.location_id = p_location_id
      and s.status = 'scheduled' and s.assigned_person_id is not null and sc.status = 'published'
      and s.starts_at >= p_from and s.starts_at < p_to
      and not exists (select 1 from public.time_punches p
                      where p.shift_id = s.id and p.organization_id = s.organization_id)
      and not exists (select 1 from public.time_punches p
                      where p.organization_id = s.organization_id and p.person_id = s.assigned_person_id
                        and p.clock_in_at < s.ends_at and coalesce(p.clock_out_at, p_now) > s.starts_at)
  )
  select pu.shift_id, pu.id, pu.person_id, pu.position_id, pu.starts_at, pu.ends_at, pu.clock_in_at, pu.clock_out_at,
         pu.break_minutes, pu.source,
         pu.shift_id is not null and pu.rn_first = 1
           and pu.clock_in_at > pu.starts_at + make_interval(mins => private.time_clock_late_minutes()),
         pu.shift_id is not null and pu.rn_last = 1 and pu.clock_out_at is not null
           and pu.clock_out_at < pu.ends_at - make_interval(mins => private.time_clock_early_minutes()),
         false,
         pu.clock_out_at is null and pu.clock_in_at < p_now - make_interval(hours => private.time_clock_missed_out_hours()),
         pu.shift_id is null
  from pu
  union all
  select sh.id, null, sh.assigned_person_id, sh.position_id, sh.starts_at, sh.ends_at, null, null, null, null,
         false, false,
         sh.starts_at <= p_now - make_interval(mins => private.time_clock_no_show_minutes())
           and private.time_clock_user(p_organization_id, p_location_id, sh.assigned_person_id),
         false, false
  from sh
$$;

-- Lock a person's punches for a write (one writer per person: the overlap check stays right).
create function private.lock_time_clock_person(p_person_id uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  select pg_advisory_xact_lock(hashtextextended('time_clock:person:' || p_person_id::text, 0))
$$;

-- Does [p_in, p_out) (p_out null: open) overlap another punch of the person (p_except excluded)?
create function private.time_punch_overlaps(p_organization_id uuid, p_person_id uuid, p_in timestamptz,
                                            p_out timestamptz, p_except uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.time_punches p
                 where p.organization_id = p_organization_id and p.person_id = p_person_id
                   and p.id is distinct from p_except
                   and tstzrange(p.clock_in_at, p.clock_out_at, '[)') && tstzrange(p_in, p_out, '[)'))
$$;

-- Check the times of a fix or a missed punch (raises 22023 in plain words). p_out null is allowed
-- only when p_allow_open (a fix of a punch that is still open).
create function private.check_punch_times(p_in timestamptz, p_out timestamptz, p_break integer, p_allow_open boolean)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if p_in is null or not isfinite(p_in) or (p_out is not null and not isfinite(p_out)) then
    raise exception 'enter the clock-in time' using errcode = 'invalid_parameter_value';
  end if;
  if p_out is null and not p_allow_open then
    raise exception 'enter the clock-out time' using errcode = 'invalid_parameter_value';
  end if;
  if p_in > now() or p_out > now() then
    raise exception 'a punch cannot be in the future' using errcode = 'invalid_parameter_value';
  end if;
  if p_in < now() - interval '366 days' then
    raise exception 'a punch is at most a year back' using errcode = 'invalid_parameter_value';
  end if;
  if p_out is not null and p_out <= p_in then
    raise exception 'clock-out must be after clock-in' using errcode = 'invalid_parameter_value';
  end if;
  if p_out is not null and p_out > p_in + interval '24 hours' then
    raise exception 'a punch is at most 24 hours long' using errcode = 'invalid_parameter_value';
  end if;
  if p_break is null or p_break not between 0 and 480 then
    raise exception 'a break is 0 to 480 minutes' using errcode = 'invalid_parameter_value';
  end if;
  if p_out is null and p_break <> 0 then
    raise exception 'a break is entered at clock-out' using errcode = 'invalid_parameter_value';
  end if;
  if p_out is not null and make_interval(mins => p_break) >= p_out - p_in then
    raise exception 'the break must be shorter than the time worked' using errcode = 'invalid_parameter_value';
  end if;
end;
$$;

-- The punch an earlier clock_in by p_person with p_client_submission_id made, when it was for the
-- same location. Null when there is none. Raises when the id was used for another location.
create function private.clock_in_replay(p_person_id uuid, p_client_submission_id uuid, p_location_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.time_punches%rowtype;
begin
  select * into v_prev from public.time_punches p
  where p.person_id = p_person_id and p.client_submission_id = p_client_submission_id;
  if not found then
    return null;
  end if;
  if v_prev.location_id = p_location_id then
    return v_prev.id;
  end if;
  raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
end;
$$;

revoke all on function
  private.time_clock_user(uuid, uuid, uuid),
  private.time_clock_me(public.locations),
  private.time_clock_rows(uuid, uuid, timestamptz, timestamptz, timestamptz),
  private.lock_time_clock_person(uuid),
  private.time_punch_overlaps(uuid, uuid, timestamptz, timestamptz, uuid),
  private.check_punch_times(timestamptz, timestamptz, integer, boolean),
  private.clock_in_replay(uuid, uuid, uuid)
from public, anon, authenticated;

-- ===========================================================================
-- Clock in and out (time_clock >= edit at the location; server time only)
-- ===========================================================================

-- Clock the caller in at a location now. time_clock >= edit there, with a person there (an active
-- member: has_permission needs a live role and an enabled account). p_shift_id: one of the caller's
-- own scheduled shifts at that location in a published schedule that is current or starts within
-- the next 60 minutes ('that is not your shift here', 22023); without one, the caller's shift there
-- that is current or starts within 60 minutes (the nearest start) is linked, if any.
-- p_client_submission_id: required; the same person sending it again for the same location gets the
-- first punch's id back (nothing written, no write limit spent). Refused while the caller has an open
-- punch ('you are already clocked in', 22023). Returns the punch's id.
create function public.clock_in(p_location_id uuid, p_shift_id uuid default null, p_client_submission_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_prev uuid;
  v_shift uuid;
  v_now timestamptz := now();
  v_p public.time_punches%rowtype;
begin
  select * into v_l from public.locations l where l.id = p_location_id;
  v_me := private.time_clock_me(v_l);
  if p_client_submission_id is null then
    raise exception 'a punch needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  v_prev := private.clock_in_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('time_clock_punch');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  perform private.lock_time_clock_person(v_me);
  -- A concurrent retry with the same submission id may have won while this waited for the lock.
  v_prev := private.clock_in_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;
  if exists (select 1 from public.time_punches p where p.person_id = v_me and p.clock_out_at is null) then
    raise exception 'you are already clocked in' using errcode = 'invalid_parameter_value';
  end if;
  if private.time_punch_overlaps(v_l.organization_id, v_me, v_now, null, null) then
    raise exception 'that overlaps another punch' using errcode = 'invalid_parameter_value';
  end if;

  if p_shift_id is not null then
    select s.id into v_shift
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    where s.id = p_shift_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
      and s.assigned_person_id = v_me and s.status = 'scheduled' and sc.status = 'published'
      and s.starts_at <= v_now + make_interval(mins => private.time_clock_link_minutes()) and s.ends_at > v_now;
    if v_shift is null then
      raise exception 'that is not your shift here' using errcode = 'invalid_parameter_value';
    end if;
  else
    select s.id into v_shift
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    where s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.assigned_person_id = v_me
      and s.status = 'scheduled' and sc.status = 'published'
      and s.starts_at <= v_now + make_interval(mins => private.time_clock_link_minutes()) and s.ends_at > v_now
    order by abs(extract(epoch from s.starts_at - v_now)), s.starts_at, s.id
    limit 1;
  end if;

  begin
    insert into public.time_punches (organization_id, location_id, person_id, shift_id, clock_in_at, source,
                                     client_submission_id)
    values (v_l.organization_id, v_l.id, v_me, v_shift, v_now, 'app', p_client_submission_id)
    returning * into v_p;
  exception when unique_violation or exclusion_violation then
    v_prev := private.clock_in_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'you are already clocked in' using errcode = 'invalid_parameter_value';
  end;
  return v_p.id;
end;
$$;

-- Clock the caller out of their open punch now, with p_break_minutes (0 to 480, shorter than the
-- time worked). time_clock >= edit at the punch's location. p_client_submission_id: required; the
-- same person sending it again gets the punch it closed back (nothing written, no write limit spent).
-- Refused without an open punch ('you are not clocked in', 22023) and for a punch open more than 24
-- hours ('this punch is over 24 hours long; ask a manager to fix it', 22023). Returns the punch's id.
create function public.clock_out(p_break_minutes integer default 0, p_client_submission_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_me uuid[];
  v_p public.time_punches%rowtype;
  v_l public.locations%rowtype;
  v_now timestamptz := now();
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
    select * into v_l from public.locations l where l.id = v_p.location_id;
    perform private.time_clock_me(v_l);
    return v_p.id;
  end if;
  select * into v_p from public.time_punches p where p.person_id = any (v_me) and p.clock_out_at is null
  order by p.clock_in_at desc limit 1;
  if not found then
    raise exception 'you are not clocked in' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_l from public.locations l where l.id = v_p.location_id;
  if private.time_clock_me(v_l) is distinct from v_p.person_id then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('time_clock_punch');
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
  begin
    update public.time_punches p
    set clock_out_at = v_now, break_minutes = p_break_minutes, clock_out_submission_id = p_client_submission_id
    where p.id = v_p.id;
  exception when unique_violation then
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;
  return v_p.id;
end;
$$;

-- ===========================================================================
-- Fixes (time_clock admin at the punch's location; never your own punches)
-- ===========================================================================

-- Fix a punch: new clock-in, clock-out and break, with a reason (1 to 500 characters) the person can
-- read. time_clock admin at the punch's location, and never one of your own punches ('you cannot fix
-- your own punches', 42501, like the schedule rule that an admin cannot override for themself).
-- Times: not in the future, at most a year back, clock-out after clock-in and at most 24 hours later,
-- the break shorter than the time worked; clock-out may stay empty only for a punch that is still
-- open. No overlap with the person's other punches. The same values again: 'the punch already has those times'.
-- Writes a time_punch_edits row. The shift link and the source do not change.
create function public.admin_fix_punch(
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
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.time_punches p where p.id = p_punch_id;
  if not found or public.has_permission(v_p.organization_id, v_p.location_id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_p.person_id in (select private.my_person_ids()) then
    raise exception 'you cannot fix your own punches' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_p.organization_id);
  if v_me is null then
    -- A platform admin with no person here cannot sign the history row.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('time_clock_fix');
  if v_reason is null or char_length(v_reason) not between 1 and 500 then
    raise exception 'say why (1 to 500 characters)' using errcode = 'invalid_parameter_value';
  end if;
  perform private.lock_time_clock_person(v_p.person_id);
  select * into v_p from public.time_punches p where p.id = p_punch_id for update;
  perform private.check_punch_times(p_clock_in_at, p_clock_out_at, p_break_minutes, v_p.clock_out_at is null);
  if (v_p.clock_in_at, v_p.clock_out_at, v_p.break_minutes)
     is not distinct from (p_clock_in_at, p_clock_out_at, p_break_minutes) then
    raise exception 'the punch already has those times' using errcode = 'invalid_parameter_value';
  end if;
  if private.time_punch_overlaps(v_p.organization_id, v_p.person_id, p_clock_in_at, p_clock_out_at, v_p.id) then
    raise exception 'that overlaps another punch' using errcode = 'invalid_parameter_value';
  end if;
  begin
    update public.time_punches p
    set clock_in_at = p_clock_in_at, clock_out_at = p_clock_out_at, break_minutes = p_break_minutes
    where p.id = v_p.id;
  exception when exclusion_violation then
    raise exception 'that overlaps another punch' using errcode = 'invalid_parameter_value';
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

-- Add a missed punch for a person (source admin_fix), with a reason (1 to 500 characters).
-- time_clock admin at the location, never for yourself ('you cannot fix your own punches', 42501).
-- The person: an active member with time_clock >= edit at the location ('that person cannot use the
-- time clock here', 22023). Clock-out is required; the time rules and the overlap rule of
-- admin_fix_punch apply. The person's published shift at the location that overlaps the punch the
-- most (the earliest on a tie) is linked, if any. Writes a time_punch_edits row with no old values.
-- Returns the punch's id.
create function public.admin_add_punch(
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
  if p_person_id in (select private.my_person_ids()) then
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
  if v_reason is null or char_length(v_reason) not between 1 and 500 then
    raise exception 'say why (1 to 500 characters)' using errcode = 'invalid_parameter_value';
  end if;
  perform private.check_punch_times(p_clock_in_at, p_clock_out_at, p_break_minutes, false);
  perform private.lock_time_clock_person(p_person_id);
  if private.time_punch_overlaps(v_l.organization_id, p_person_id, p_clock_in_at, p_clock_out_at, null) then
    raise exception 'that overlaps another punch' using errcode = 'invalid_parameter_value';
  end if;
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
    raise exception 'that overlaps another punch' using errcode = 'invalid_parameter_value';
  end;
  insert into public.time_punch_edits (organization_id, location_id, punch_id, new_clock_in_at, new_clock_out_at,
                                       new_break_minutes, reason, edited_by_person_id)
  values (v_p.organization_id, v_p.location_id, v_p.id, p_clock_in_at, p_clock_out_at, p_break_minutes, v_reason, v_me);
  return v_p.id;
end;
$$;

-- ===========================================================================
-- Reads with flags
-- ===========================================================================

-- The day's published shifts and punches at a location (the location's local date p_date; a
-- clock-change day is 23 or 25 hours long) with their flags. time_clock admin at the location.
-- One row per punch (with its linked shift) and one row per shift with no punch; person and
-- position names; edited: the punch has a fix history. At most 5000 rows, by start time.
create function public.time_clock_day(p_location_id uuid, p_date date)
returns table (shift_id uuid, punch_id uuid, person_id uuid, person_name text, position_name text,
               shift_starts_at timestamptz, shift_ends_at timestamptz, clock_in_at timestamptz,
               clock_out_at timestamptz, break_minutes integer, source text, edited boolean, late boolean,
               early_out boolean, no_show boolean, missed_clock_out boolean, unscheduled boolean)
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
         r.late, r.early_out, r.no_show, r.missed_clock_out, r.unscheduled
  from private.time_clock_rows(v_l.organization_id, v_l.id, v_from, v_to, now()) r
  join public.people pe on pe.id = r.person_id and pe.organization_id = v_l.organization_id
  left join public.positions po on po.id = r.position_id and po.organization_id = v_l.organization_id
  order by coalesce(r.shift_starts_at, r.clock_in_at), r.clock_in_at nulls first, pe.last_name, pe.first_name, r.punch_id
  limit private.max_time_clock_rows();
end;
$$;

-- The caller's own punches whose local date (the punch location's time zone, by clock-in) is from
-- p_from to p_to (at most 31 days), at locations where they have time_clock >= view, with the flags
-- of time_clock_day that apply to a punch. Newest first, at most 5000 rows.
create function public.my_punches(p_from date, p_to date)
returns table (punch_id uuid, location_id uuid, location_name text, location_timezone text, shift_id uuid,
               shift_starts_at timestamptz, shift_ends_at timestamptz, clock_in_at timestamptz,
               clock_out_at timestamptz, break_minutes integer, source text, edited boolean, late boolean,
               early_out boolean, missed_clock_out boolean, unscheduled boolean)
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
         p.shift_id is null
  from public.time_punches p
  join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
  left join public.shifts s on s.id = p.shift_id and s.organization_id = p.organization_id
  where p.person_id in (select private.my_person_ids())
    and p.clock_in_at >= (p_from::timestamp at time zone l.timezone)
    and p.clock_in_at < ((p_to + 1)::timestamp at time zone l.timezone)
    and public.has_permission(p.organization_id, p.location_id, 'time_clock', 'view')
  order by p.clock_in_at desc, p.id
  limit private.max_time_clock_rows();
end;
$$;

-- ===========================================================================
-- Admin home: admin_attention gains two time clock counts (new columns, so drop and create)
-- ===========================================================================
-- Same as 20261212000100 (every count, null rule, refusal and column order unchanged), plus, at the end:
--   no_shows_today          time_clock = admin: today's (the location's date) no-show shifts, the
--                           same rule as time_clock_day's no_show flag
--   open_punches_over_16h   time_clock = admin: punches at the location still open more than 16 hours
drop function public.admin_attention(uuid);
create function public.admin_attention(p_location_id uuid)
returns table (
  overdue_tasks bigint, uncovered_shifts_48h bigint, missed_checklists_today bigint, open_checklists_now bigint,
  incidents_waiting bigint, accidents_waiting bigint, pending_time_off bigint, pending_swaps_and_claims bigint,
  handoffs_unread_by_me bigint, over_capacity_today bigint, coverage_gaps_48h bigint, open_urgent_requests bigint,
  overdue_work_orders bigint, no_shows_today bigint, open_punches_over_16h bigint)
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
         and p.clock_in_at < v_now - make_interval(hours => private.time_clock_missed_out_hours())) end;
end;
$$;

revoke all on function
  public.clock_in(uuid, uuid, uuid),
  public.clock_out(integer, uuid),
  public.admin_fix_punch(uuid, timestamptz, timestamptz, integer, text),
  public.admin_add_punch(uuid, uuid, timestamptz, timestamptz, integer, text),
  public.time_clock_day(uuid, date),
  public.my_punches(date, date),
  public.admin_attention(uuid)
from public, anon, authenticated;
grant execute on function
  public.clock_in(uuid, uuid, uuid),
  public.clock_out(integer, uuid),
  public.admin_fix_punch(uuid, timestamptz, timestamptz, integer, text),
  public.admin_add_punch(uuid, uuid, timestamptz, timestamptz, integer, text),
  public.time_clock_day(uuid, date),
  public.my_punches(date, date),
  public.admin_attention(uuid)
to authenticated, service_role;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a sub)
-- ===========================================================================

-- The time clock sweep (/api/cron/time-clock, every 15 minutes). Idempotent; concurrent runs share
-- the work. Returns the number of events emitted.
--   no-shows: every published, scheduled, assigned shift that started between 12 hours and 15 minutes
--     ago, at a location where time_clock is on and its assignee may use the time clock, with no punch
--     linked and no punch of the assignee overlapping it, gets one time_clock_no_shows row (unique per
--     shift) and, within the location's hourly cap of 30, shift.no_show.
--   missed clock-outs: every punch open more than 16 hours, at a location where time_clock is on, not
--     flagged before, is flagged (missed_clock_out_flagged_at) and, within the location's hourly cap
--     of 30, emits time_punch.missed_clock_out. Nothing is closed.
-- At most p_limit (1 to 5000) of each per run, oldest first.
create function public.flag_time_clock_exceptions(p_limit integer default 500)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s record;
  v_p record;
  v_ns public.time_clock_no_shows%rowtype;
  v_ev uuid;
  v_n integer := 0;
  v_now timestamptz := now();
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;

  for v_s in
    select s.id, s.organization_id, s.location_id, s.assigned_person_id, s.starts_at, s.ends_at
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    join public.locations l on l.id = s.location_id and l.organization_id = s.organization_id
    where s.status = 'scheduled' and s.assigned_person_id is not null and sc.status = 'published'
      and l.archived_at is null
      and s.starts_at <= v_now - make_interval(mins => private.time_clock_no_show_minutes())
      and s.starts_at > v_now - make_interval(hours => private.time_clock_no_show_lookback_hours())
      and not exists (select 1 from public.time_clock_no_shows n where n.shift_id = s.id)
      and not exists (select 1 from public.time_punches p where p.shift_id = s.id and p.organization_id = s.organization_id)
      and not exists (select 1 from public.time_punches p
                      where p.organization_id = s.organization_id and p.person_id = s.assigned_person_id
                        and p.clock_in_at < s.ends_at and coalesce(p.clock_out_at, v_now) > s.starts_at)
      and private.module_enabled_at(s.location_id, 'time_clock')
      and private.time_clock_user(s.organization_id, s.location_id, s.assigned_person_id)
    order by s.starts_at, s.id
    limit p_limit
  loop
    v_ns := null;
    insert into public.time_clock_no_shows (organization_id, location_id, shift_id, person_id, shift_starts_at)
    values (v_s.organization_id, v_s.location_id, v_s.id, v_s.assigned_person_id, v_s.starts_at)
    on conflict (shift_id) do nothing
    returning * into v_ns;
    -- A concurrent run recorded it first.
    continue when v_ns.id is null;
    if public.consume_rate_limit('shift.no_show', v_s.organization_id::text || ':' || v_s.location_id::text,
                                 private.max_time_clock_events_per_hour(), 3600) then
      v_ev := private.emit_event(
        v_s.organization_id, v_s.location_id, 'shift.no_show', 'shifts', v_s.id,
        jsonb_build_object('shift_id', v_s.id, 'location_id', v_s.location_id, 'person_id', v_s.assigned_person_id,
                           'starts_at', v_s.starts_at, 'ends_at', v_s.ends_at, 'anchor_at', v_s.starts_at));
      update public.time_clock_no_shows n set event_id = v_ev where n.id = v_ns.id;
      v_n := v_n + 1;
    end if;
  end loop;

  for v_p in
    select p.id, p.organization_id, p.location_id, p.person_id, p.clock_in_at
    from public.time_punches p
    join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
    where p.clock_out_at is null and p.missed_clock_out_flagged_at is null
      and p.clock_in_at < v_now - make_interval(hours => private.time_clock_missed_out_hours())
      and l.archived_at is null
      and private.module_enabled_at(p.location_id, 'time_clock')
    order by p.clock_in_at, p.id
    limit p_limit
    for update of p skip locked
  loop
    v_ev := null;
    if public.consume_rate_limit('time_punch.missed_clock_out', v_p.organization_id::text || ':' || v_p.location_id::text,
                                 private.max_time_clock_events_per_hour(), 3600) then
      v_ev := private.emit_event(
        v_p.organization_id, v_p.location_id, 'time_punch.missed_clock_out', 'time_punches', v_p.id,
        jsonb_build_object('punch_id', v_p.id, 'location_id', v_p.location_id, 'person_id', v_p.person_id,
                           'clock_in_at', v_p.clock_in_at, 'anchor_at', v_p.clock_in_at));
      v_n := v_n + 1;
    end if;
    update public.time_punches p
    set missed_clock_out_flagged_at = v_now, missed_clock_out_event_id = v_ev
    where p.id = v_p.id and p.missed_clock_out_flagged_at is null;
  end loop;
  return v_n;
end;
$$;

-- What a shift.no_show or time_punch.missed_clock_out event is about (same organization as the
-- event): the location's name and time zone and the time (the shift's start, or the clock-in). Never
-- a person's name, a position or a reason.
create function public.worker_time_clock_for_event(p_event_id uuid)
returns table (kind text, organization_id uuid, location_id uuid, location_name text, location_timezone text,
               shift_id uuid, punch_id uuid, starts_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select 'no_show'::text, s.organization_id, s.location_id, l.name, l.timezone, s.id, null::uuid, s.starts_at
  from public.outbox_events e
  join public.shifts s on s.id = e.entity_id and s.organization_id = e.organization_id
  join public.locations l on l.id = s.location_id and l.organization_id = s.organization_id
  where e.id = p_event_id and e.type = 'shift.no_show' and e.entity_table = 'shifts'
  union all
  select 'missed_clock_out'::text, p.organization_id, p.location_id, l.name, l.timezone, p.shift_id, p.id, p.clock_in_at
  from public.outbox_events e
  join public.time_punches p on p.id = e.entity_id and p.organization_id = e.organization_id
  join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
  where e.id = p_event_id and e.type = 'time_punch.missed_clock_out' and e.entity_table = 'time_punches';
end;
$$;

-- Who to tell about a time clock event (one row per person; active, non-archived members):
--   shift.no_show                'no_show': the staff_schedule admins and time_clock admins at the
--                                location, the absent person excluded, while the shift is still
--                                scheduled, still theirs and still without a punch
--   time_punch.missed_clock_out  'own_punch': the person (while they may use the time clock there) and
--                                'time_clock_admin': the time_clock admins at the location (the person
--                                excluded), while the punch is still open
create function public.worker_time_clock_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_s public.shifts%rowtype;
  v_p public.time_punches%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found then
    return;
  end if;
  if v_ev.type = 'shift.no_show' and v_ev.entity_table = 'shifts' then
    select * into v_s from public.shifts s where s.id = v_ev.entity_id and s.organization_id = v_ev.organization_id;
    if not found or v_s.status <> 'scheduled' or v_s.assigned_person_id is null
       or (v_ev.payload ->> 'person_id') is distinct from v_s.assigned_person_id::text
       or exists (select 1 from public.time_punches p where p.shift_id = v_s.id and p.organization_id = v_s.organization_id)
       or exists (select 1 from public.time_punches p
                  where p.organization_id = v_s.organization_id and p.person_id = v_s.assigned_person_id
                    and p.clock_in_at < v_s.ends_at and coalesce(p.clock_out_at, now()) > v_s.starts_at) then
      return;
    end if;
    return query
    select q.x, 'no_show'::text
    from (select y from private.staffing_location_people(v_s.organization_id, v_s.location_id, 'staff_schedule', 'admin') y
          union
          select y from private.staffing_location_people(v_s.organization_id, v_s.location_id, 'time_clock', 'admin') y) q (x)
    where q.x <> v_s.assigned_person_id
    order by q.x;
    return;
  end if;
  if v_ev.type = 'time_punch.missed_clock_out' and v_ev.entity_table = 'time_punches' then
    select * into v_p from public.time_punches p where p.id = v_ev.entity_id and p.organization_id = v_ev.organization_id;
    if not found or v_p.clock_out_at is not null then
      return;
    end if;
    return query
    select r.person_id, r.reason
    from (select v_p.person_id as person_id, 'own_punch'::text as reason
          where private.time_clock_user(v_p.organization_id, v_p.location_id, v_p.person_id)
          union all
          select x, 'time_clock_admin'::text
          from private.staffing_location_people(v_p.organization_id, v_p.location_id, 'time_clock', 'admin') x
          where x <> v_p.person_id) r
    order by r.reason, r.person_id;
  end if;
end;
$$;

revoke all on function
  public.flag_time_clock_exceptions(integer),
  public.worker_time_clock_for_event(uuid),
  public.worker_time_clock_recipients(uuid)
from public, anon, authenticated;
grant execute on function
  public.flag_time_clock_exceptions(integer),
  public.worker_time_clock_for_event(uuid),
  public.worker_time_clock_recipients(uuid)
to service_role;

-- ===========================================================================
-- Job schedule (20261207000100, ADR-0007): an eighth job for /api/cron/time-clock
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
    jsonb_build_object('name', 'rec-reports-time-clock',            'schedule', '13-59/15 * * * *', 'path', '/api/cron/time-clock')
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
