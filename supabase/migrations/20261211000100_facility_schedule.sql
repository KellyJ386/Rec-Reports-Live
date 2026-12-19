-- Phase 5 slice 5a: facility schedule (module `facility_schedule`, domain `scheduling`;
-- docs/plans/phase-5.md, ADR-0006). Built with the Phase 4 review lessons from the start:
--   * every write is a SECURITY DEFINER RPC (search_path '', in-body checks); tenants get SELECT
--     policies only and service_role gets no SELECT on any table here (the worker calls the
--     functions at the end of this file);
--   * a one-off booking and a series take a required client_submission_id: the same person sending
--     it again for the same location gets the first result back and nothing is written;
--   * per-person write limits (PT429); the coverage alert has a silent per-location hourly cap;
--   * events carry ids, kinds and times only, never a title, a contact or a note;
--   * contact names and notes are redacted in the audit log;
--   * every loop is bounded; every level check goes through has_permission /
--     person_effective_level, so a module switched off at a location refuses there.
--
--   bookings                 a space booked for a time (confirmed / cancelled)
--   booking_space_holds      ADR-0006: one row per space a booking reserves (the space itself, and
--                            every active child when it is a parent). The exclusion constraint lives
--                            here: no space, whole or divided, is ever booked twice at once
--   booking_series           a weekly pattern; its bookings are written in one transaction
--   booking_task_templates   per location and booking kind: a task template and when it is due
--                            (minutes before the start or after the end); booking.confirmed makes
--                            those tasks once per booking
--   coverage_rules           per location: bookings (of a kind, of a space or kind of space) need
--                            at least N people of a position on published shifts
--   booking_coverage_alerts  which coverage gaps were announced (booking.coverage_gap), so the
--                            sweep tells once per booking and position until it is covered
--   tasks (changed)          a task made from an event no longer needs a workflow rule: booking
--                            task templates make tasks with source_rule_id null
--   spaces (changed)         ADR-0006 triggers: a new (or restored) child of a parent with future
--                            bookings gets holds for them in the same transaction; moving a space to
--                            or from a parent is refused while it or either parent has a future booking
--
-- Module (key seeded in 20261111000200; defaults staff / manager / admin = view / admin / admin):
--   facility_schedule  view: see bookings, series and holds at the location, find free spaces;
--                      edit: also create, move and cancel bookings and series;
--                      admin: also booking task templates, coverage rules, booking outside opening
--                      hours or in a closure (p_override, recorded on the booking, audited), and
--                      the coverage count on the admin home
--
-- Events (schema_version 1):
--   booking.confirmed    create_booking, create_booking_series (one per booking). booking_id,
--                        location_id, space_id, kind, series_id, start_at, end_at, anchor_at (=
--                        start_at), actor_person_id. Workflow trigger; also makes the booking's tasks
--                        (create_booking_tasks)
--   booking.rescheduled  update_booking when the space or the time changes; as above plus
--                        previous_space_id, previous_start_at, previous_end_at. Workflow trigger;
--                        moves the booking's open tasks (move_booking_tasks)
--   booking.cancelled    cancel_booking, cancel_booking_series (one per booking). As booking.confirmed.
--                        Workflow trigger; cancels the booking's open tasks (cancel_booking_tasks)
--   booking.coverage_gap emit_coverage_gap_events (sweep): booking_id, location_id, space_id,
--                        position_id, required, scheduled, start_at, end_at, anchor_at. Once per
--                        booking and position until covered, at most 30 per location per clock hour.
--                        Not a workflow trigger

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261210000100, every earlier row kept, Phase 5a rows added.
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
    ('facility_config', 120,  600)    -- save / archive booking task templates and coverage rules: 120 per 10 minutes
$$;

-- The kinds of booking.
create function private.booking_kinds()
returns text[] language sql immutable set search_path = ''
as $$ select array['practice', 'game', 'rental', 'program', 'event', 'maintenance', 'other'] $$;
-- A booking starts at most this far ahead.
create function private.max_booking_horizon()
returns interval language sql immutable set search_path = '' as $$ select interval '2 years' $$;
-- At most this many bookings in one series.
create function private.max_bookings_per_series()
returns integer language sql immutable set search_path = '' as $$ select 400 $$;
-- At most this many active booking task templates per location and booking kind.
create function private.max_booking_task_templates()
returns integer language sql immutable set search_path = '' as $$ select 5 $$;
-- At most this many active coverage rules per location.
create function private.max_coverage_rules_per_location()
returns integer language sql immutable set search_path = '' as $$ select 100 $$;
-- At most this many booking.coverage_gap events per location per clock hour.
create function private.max_coverage_gap_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 30 $$;

-- Days of the week (ISO: 1 = Monday .. 7 = Sunday): 1 to 7 distinct days, no nulls.
create function private.valid_days_of_week(p_days smallint[])
returns boolean language sql immutable set search_path = ''
as $$
  select p_days is not null and cardinality(p_days) between 1 and 7
     and array_position(p_days, null) is null
     and p_days <@ array[1, 2, 3, 4, 5, 6, 7]::smallint[]
     and cardinality(p_days) = (select count(distinct d) from unnest(p_days) d)
$$;

-- Contact text must not carry a card or account number: no run of 13 or more digits, even with
-- spaces or dashes between them (a phone number has at most 12 digits).
create function private.no_card_number(p_text text)
returns boolean language sql immutable set search_path = ''
as $$ select p_text is null or p_text !~ '([0-9][ -]?){13,}' $$;

revoke all on function
  private.booking_kinds(),
  private.max_booking_horizon(),
  private.max_bookings_per_series(),
  private.max_booking_task_templates(),
  private.max_coverage_rules_per_location(),
  private.max_coverage_gap_per_hour(),
  private.valid_days_of_week(smallint[]),
  private.no_card_number(text)
from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- booking_series ------------------------------------------------------------------
create table public.booking_series (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  space_id uuid not null,
  title text not null check (char_length(title) between 1 and 200 and title = btrim(title)),
  kind text not null check (kind = any (private.booking_kinds())),
  days_of_week smallint[] not null check (private.valid_days_of_week(days_of_week)),
  start_time time not null,                 -- local time at the location
  duration_minutes integer not null check (duration_minutes between 1 and 1440),
  setup_minutes integer not null default 0 check (setup_minutes between 0 and 240),
  cleanup_minutes integer not null default 0 check (cleanup_minutes between 0 and 240),
  starts_on date not null,
  ends_on date not null,
  contact_name text check (contact_name is null or (char_length(contact_name) between 1 and 200
                                                    and contact_name = btrim(contact_name)
                                                    and private.no_card_number(contact_name))),
  contact_note text check (contact_note is null or (char_length(contact_note) between 1 and 500
                                                    and contact_note = btrim(contact_note)
                                                    and private.no_card_number(contact_note))),
  booking_count integer not null default 0 check (booking_count between 0 and 400),
  skipped_clash_dates date[] not null default '{}' check (cardinality(skipped_clash_dates) <= 400),
  skipped_closed_dates date[] not null default '{}' check (cardinality(skipped_closed_dates) <= 400),
  cancelled_from date,                      -- the earliest date cancel_booking_series was given
  hours_override boolean not null default false,
  created_by_person_id uuid not null,
  client_submission_id uuid not null,       -- the app's id for a retry; unique per creator
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (created_by_person_id, client_submission_id),
  constraint booking_series_dates check (ends_on >= starts_on and ends_on < starts_on + 364),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create index booking_series_location_idx on public.booking_series (organization_id, location_id, starts_on);
create index booking_series_space_idx on public.booking_series (space_id, organization_id, location_id);
create index booking_series_created_by_idx on public.booking_series (created_by_person_id, organization_id);

-- bookings ------------------------------------------------------------------------
create table public.bookings (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  space_id uuid not null,                   -- what was booked (a parent space also holds its children)
  series_id uuid,
  title text not null check (char_length(title) between 1 and 200 and title = btrim(title)),
  kind text not null check (kind = any (private.booking_kinds())),
  start_at timestamptz not null,
  end_at timestamptz not null,
  setup_minutes integer not null default 0 check (setup_minutes between 0 and 240),
  cleanup_minutes integer not null default 0 check (cleanup_minutes between 0 and 240),
  status text not null default 'confirmed' check (status in ('confirmed', 'cancelled')),
  contact_name text check (contact_name is null or (char_length(contact_name) between 1 and 200
                                                    and contact_name = btrim(contact_name)
                                                    and private.no_card_number(contact_name))),
  contact_note text check (contact_note is null or (char_length(contact_note) between 1 and 500
                                                    and contact_note = btrim(contact_note)
                                                    and private.no_card_number(contact_note))),
  program_session_id uuid,                  -- room for programs (deferred): no FK yet
  hours_override boolean not null default false,   -- booked outside opening hours or in a closure by an admin
  created_by_person_id uuid not null,
  cancelled_at timestamptz,
  cancelled_by_person_id uuid,
  confirmed_event_id uuid,                  -- the booking.confirmed event: the key of the tasks it made (not a reference)
  client_submission_id uuid,                -- the app's id for a retry (one-off bookings); unique per creator
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (created_by_person_id, client_submission_id),
  constraint bookings_times check (end_at > start_at and end_at - start_at <= interval '24 hours'),
  constraint bookings_cancelled check ((status = 'cancelled') = (cancelled_at is not null)),
  constraint bookings_cancelled_by check (cancelled_by_person_id is null or status = 'cancelled'),
  constraint bookings_one_off_or_series check ((series_id is null) = (client_submission_id is not null)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (series_id, organization_id, location_id) references public.booking_series (id, organization_id, location_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (cancelled_by_person_id, organization_id) references public.people (id, organization_id)
);
create index bookings_location_time_idx on public.bookings (organization_id, location_id, start_at);
create index bookings_space_idx on public.bookings (space_id, organization_id, location_id, start_at);
create index bookings_series_idx on public.bookings (series_id, organization_id, location_id) where series_id is not null;
create index bookings_created_by_idx on public.bookings (created_by_person_id, organization_id);
create index bookings_cancelled_by_idx on public.bookings (cancelled_by_person_id, organization_id)
  where cancelled_by_person_id is not null;
create index bookings_confirmed_upcoming_idx on public.bookings (start_at) where status = 'confirmed';

-- booking_space_holds (ADR-0006) ------------------------------------------------------
-- Written only by the booking functions and the spaces triggers below, never by a tenant.
-- held_range = [start_at - setup, end_at + cleanup): back-to-back bookings without buffers fit.
create table public.booking_space_holds (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  booking_id uuid not null,
  space_id uuid not null,
  held_range tstzrange not null check (not isempty(held_range) and lower(held_range) is not null
                                       and upper(held_range) is not null
                                       and isfinite(lower(held_range)) and isfinite(upper(held_range))),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (booking_id, space_id),
  foreign key (booking_id, organization_id, location_id)
    references public.bookings (id, organization_id, location_id) on delete cascade,
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  -- No space is held twice at once. Built-in tstzrange only (no custom range type).
  constraint booking_space_holds_no_overlap exclude using gist (space_id with =, held_range with &&) where (active)
);
create index booking_space_holds_booking_idx on public.booking_space_holds (booking_id, organization_id, location_id);
create index booking_space_holds_location_idx on public.booking_space_holds (organization_id, location_id);
create index booking_space_holds_space_idx on public.booking_space_holds (space_id, organization_id, location_id);

-- booking_task_templates ------------------------------------------------------------
create table public.booking_task_templates (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  booking_kind text not null check (booking_kind = any (private.booking_kinds())),
  task_template_id uuid not null,           -- organization-wide or at this location (checked by the RPC)
  anchor text not null check (anchor in ('before_start', 'after_end')),
  offset_minutes integer not null check (offset_minutes between 0 and 1440),
  archived_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (task_template_id, organization_id) references public.task_templates (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create unique index booking_task_templates_active_key
  on public.booking_task_templates (location_id, booking_kind, task_template_id) where archived_at is null;
create index booking_task_templates_location_idx on public.booking_task_templates (organization_id, location_id, booking_kind);
create index booking_task_templates_template_idx on public.booking_task_templates (task_template_id, organization_id);
create index booking_task_templates_created_by_idx on public.booking_task_templates (created_by_person_id, organization_id)
  where created_by_person_id is not null;

-- coverage_rules ----------------------------------------------------------------------
create table public.coverage_rules (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  space_id uuid,                            -- this space (or, for a booking of a child, its parent)
  space_kind_id uuid,                       -- or every space of this kind
  booking_kind text check (booking_kind is null or booking_kind = any (private.booking_kinds())),   -- null = every kind
  position_id uuid not null,                -- organization-wide or at this location (checked by the RPC)
  min_staff integer not null check (min_staff between 1 and 20),
  archived_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  constraint coverage_rules_space_or_kind check (space_id is null or space_kind_id is null),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (space_kind_id, organization_id) references public.space_kinds (id, organization_id),
  foreign key (position_id, organization_id) references public.positions (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create unique index coverage_rules_active_key on public.coverage_rules
  (location_id, position_id, booking_kind, space_id, space_kind_id) nulls not distinct where archived_at is null;
create index coverage_rules_location_idx on public.coverage_rules (organization_id, location_id);
create index coverage_rules_space_idx on public.coverage_rules (space_id, organization_id, location_id) where space_id is not null;
create index coverage_rules_space_kind_idx on public.coverage_rules (space_kind_id, organization_id) where space_kind_id is not null;
create index coverage_rules_position_idx on public.coverage_rules (position_id, organization_id);
create index coverage_rules_created_by_idx on public.coverage_rules (created_by_person_id, organization_id)
  where created_by_person_id is not null;

-- booking_coverage_alerts -----------------------------------------------------------
-- One row per booking.coverage_gap emitted. Open (cleared_at null) until the gap is gone: covered,
-- the booking cancelled or moved, or the rule archived. At most one open row per booking and position.
create table public.booking_coverage_alerts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  booking_id uuid not null,
  position_id uuid not null,
  booking_start_at timestamptz not null,    -- the start the gap was announced for
  required integer not null check (required between 1 and 20),
  scheduled integer not null check (scheduled >= 0 and scheduled < required),
  event_id uuid not null,                   -- the booking.coverage_gap event (not a reference)
  cleared_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (booking_id, organization_id, location_id)
    references public.bookings (id, organization_id, location_id) on delete cascade,
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (position_id, organization_id) references public.positions (id, organization_id)
);
create unique index booking_coverage_alerts_open_key on public.booking_coverage_alerts (booking_id, position_id)
  where cleared_at is null;
create index booking_coverage_alerts_booking_idx on public.booking_coverage_alerts (booking_id, organization_id, location_id);
create index booking_coverage_alerts_location_idx on public.booking_coverage_alerts (organization_id, location_id);
create index booking_coverage_alerts_position_idx on public.booking_coverage_alerts (position_id, organization_id);
create index booking_coverage_alerts_event_idx on public.booking_coverage_alerts (event_id);

-- tasks (changed): a task made from an event needs its template; the rule is only for tasks made by
-- workflow rules (booking task templates make tasks with source_rule_id null). Was tasks_check2:
-- source_event_id is null or (source_rule_id is not null and task_template_id is not null).
alter table public.tasks drop constraint tasks_check2;
alter table public.tasks add constraint tasks_source_check
  check (source_event_id is null or task_template_id is not null);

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
      and c.relname in ('booking_series', 'bookings', 'booking_space_holds', 'booking_task_templates',
                        'coverage_rules', 'booking_coverage_alerts')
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
create trigger booking_series_timestamps before insert or update on public.booking_series
  for each row execute function private.tg_set_timestamps();
create trigger booking_series_immutable before update on public.booking_series
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'space_id', 'kind',
                                                            'created_by_person_id', 'client_submission_id');
create trigger bookings_timestamps before insert or update on public.bookings
  for each row execute function private.tg_set_timestamps();
create trigger bookings_immutable before update on public.bookings
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'series_id', 'kind',
                                                            'created_by_person_id', 'client_submission_id');
create trigger booking_space_holds_timestamps before insert or update on public.booking_space_holds
  for each row execute function private.tg_set_timestamps();
create trigger booking_space_holds_immutable before update on public.booking_space_holds
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'booking_id', 'space_id');
create trigger booking_task_templates_timestamps before insert or update on public.booking_task_templates
  for each row execute function private.tg_set_timestamps();
create trigger booking_task_templates_immutable before update on public.booking_task_templates
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'booking_kind',
                                                            'task_template_id', 'created_by_person_id');
create trigger coverage_rules_timestamps before insert or update on public.coverage_rules
  for each row execute function private.tg_set_timestamps();
create trigger coverage_rules_immutable before update on public.coverage_rules
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'created_by_person_id');
create trigger booking_coverage_alerts_timestamps before insert or update on public.booking_coverage_alerts
  for each row execute function private.tg_set_timestamps();
create trigger booking_coverage_alerts_immutable before update on public.booking_coverage_alerts
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'booking_id',
                                                            'position_id', 'booking_start_at', 'event_id');

-- Audit. Contact names and notes are personal free text: redacted. Titles are like task titles.
do $$
begin
  perform private.enable_audit('public.booking_series', 'id', array['contact_name', 'contact_note']);
  perform private.enable_audit('public.bookings', 'id', array['contact_name', 'contact_note']);
  perform private.enable_audit('public.booking_space_holds');
  perform private.enable_audit('public.booking_task_templates');
  perform private.enable_audit('public.coverage_rules');
  perform private.enable_audit('public.booking_coverage_alerts');
end;
$$;

-- ===========================================================================
-- Seeded module defaults (plan): facility_schedule view / admin / admin
-- (already so since 20261111000200; restated so the plan's levels hold whatever happened since)
-- ===========================================================================
update public.role_default_permissions d set level = v.level::public.permission_level
from public.roles r, (values ('staff', 'facility_schedule', 'view'), ('manager', 'facility_schedule', 'admin'),
                             ('admin', 'facility_schedule', 'admin')) v (role_key, module_key, level)
where d.role_id = r.id and r.organization_id is null and r.key = v.role_key and d.module_key = v.module_key
  and d.level is distinct from v.level::public.permission_level;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.booking_series enable row level security;
alter table public.bookings enable row level security;
alter table public.booking_space_holds enable row level security;
alter table public.booking_task_templates enable row level security;
alter table public.coverage_rules enable row level security;
alter table public.booking_coverage_alerts enable row level security;

-- Who may read coverage (rules, alerts, gaps): facility_schedule admin, or staff_schedule >= edit
-- (the people who fix a gap) at the location.
create function private.can_read_coverage(p_organization_id uuid, p_location_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(public.has_permission(p_organization_id, p_location_id, 'facility_schedule', 'admin')
                  or public.has_permission(p_organization_id, p_location_id, 'staff_schedule', 'edit'), false)
$$;
revoke all on function private.can_read_coverage(uuid, uuid) from public, anon, authenticated;
grant execute on function private.can_read_coverage(uuid, uuid) to authenticated;

create policy booking_series_select on public.booking_series for select to authenticated
  using (public.has_permission(organization_id, location_id, 'facility_schedule', 'view'));
create policy bookings_select on public.bookings for select to authenticated
  using (public.has_permission(organization_id, location_id, 'facility_schedule', 'view'));
create policy booking_space_holds_select on public.booking_space_holds for select to authenticated
  using (public.has_permission(organization_id, location_id, 'facility_schedule', 'view'));
create policy booking_task_templates_select on public.booking_task_templates for select to authenticated
  using (public.has_permission(organization_id, location_id, 'facility_schedule', 'admin'));
create policy coverage_rules_select on public.coverage_rules for select to authenticated
  using (private.can_read_coverage(organization_id, location_id));
create policy booking_coverage_alerts_select on public.booking_coverage_alerts for select to authenticated
  using (private.can_read_coverage(organization_id, location_id));

revoke all on table public.booking_series, public.bookings, public.booking_space_holds, public.booking_task_templates,
  public.coverage_rules, public.booking_coverage_alerts
from public, anon, authenticated, service_role;
-- Reads only, for signed-in people. service_role reads none of these tables; the worker calls the
-- SECURITY DEFINER functions below. Every write is an RPC.
grant select on table public.booking_series, public.bookings, public.booking_space_holds, public.booking_task_templates,
  public.coverage_rules, public.booking_coverage_alerts
to authenticated;

-- ===========================================================================
-- Helpers: hours, closures, holds, messages
-- ===========================================================================

-- "Mon Dec 14, 6:00 PM to 7:00 PM" in the given time zone (the second date only when it differs).
create function private.local_span(p_from timestamptz, p_to timestamptz, p_tz text)
returns text
language sql
stable
set search_path = ''
as $$
  select to_char(p_from at time zone p_tz, 'Dy Mon FMDD, FMHH12:MI AM') || ' to '
         || case when (p_from at time zone p_tz)::date = (p_to at time zone p_tz)::date
                 then to_char(p_to at time zone p_tz, 'FMHH12:MI AM')
                 else to_char(p_to at time zone p_tz, 'Dy Mon FMDD, FMHH12:MI AM') end
$$;

-- The spaces a booking of p_space_id holds: the space and its active children (ADR-0006).
create function private.booking_hold_spaces(p_space_id uuid)
returns uuid[]
language sql
stable
security definer
set search_path = ''
as $$
  select array[p_space_id]
         || coalesce((select array_agg(k.id order by k.id) from public.spaces k
                      where k.parent_space_id = p_space_id and k.archived_at is null), '{}'::uuid[])
$$;

-- Why a space cannot be booked from p_start to p_end, or null when it can:
--   'closed'         a closure of the whole location, of the space, of its parent or of one of its
--                    active children overlaps the time
--   'outside_hours'  the space has opening hours (its own, or else its parent's) and the time is
--                    not inside them (each local date checked against that day's rows; adjacent rows
--                    join, so 06:00-12:00 and 12:00-22:00 cover 06:00-22:00). A space without hours
--                    (and whose parent has none) is always open.
create function private.booking_time_refusal(p_space_id uuid, p_start timestamptz, p_end timestamptz)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_s public.spaces%rowtype;
  v_tz text;
  v_hours_space uuid;
  v_ls timestamp;
  v_le timestamp;
  v_d date;
begin
  select * into v_s from public.spaces s where s.id = p_space_id;
  if not found then
    return 'closed';
  end if;
  select l.timezone into v_tz from public.locations l where l.id = v_s.location_id and l.organization_id = v_s.organization_id;
  if exists (
       select 1 from public.space_closures c
       where c.organization_id = v_s.organization_id and c.location_id = v_s.location_id
         and c.starts_at < p_end and c.ends_at > p_start
         and (c.space_id is null or c.space_id = v_s.id or c.space_id = v_s.parent_space_id
              or c.space_id in (select k.id from public.spaces k
                                where k.parent_space_id = v_s.id and k.organization_id = v_s.organization_id
                                  and k.archived_at is null))) then
    return 'closed';
  end if;
  v_hours_space := case
    when exists (select 1 from public.space_hours h where h.space_id = v_s.id) then v_s.id
    when v_s.parent_space_id is not null
         and exists (select 1 from public.space_hours h where h.space_id = v_s.parent_space_id) then v_s.parent_space_id
  end;
  if v_hours_space is null then
    return null;
  end if;
  v_ls := p_start at time zone v_tz;
  v_le := p_end at time zone v_tz;
  if v_le <= v_ls then
    -- An autumn clock change can make a short booking end "before" it starts in local time.
    v_le := v_ls + (p_end - p_start);
  end if;
  v_d := v_ls::date;
  -- A booking lasts at most 24 hours, so this runs at most 3 times.
  while v_d::timestamp < v_le loop
    if not coalesce(
         (select range_agg(tsrange(v_d + h.opens_at, v_d + h.closes_at, '[)'))
          from public.space_hours h
          where h.space_id = v_hours_space and h.day_of_week = extract(isodow from v_d)
            and (h.effective_from is null or h.effective_from <= v_d)
            and (h.effective_to is null or h.effective_to >= v_d)),
         '{}'::tsmultirange)
       @> tsrange(greatest(v_ls, v_d::timestamp), least(v_le, (v_d + 1)::timestamp), '[)') then
      return 'outside_hours';
    end if;
    v_d := v_d + 1;
  end loop;
  return null;
end;
$$;

-- The plain words for the first active hold (of another booking) that overlaps p_range on one of
-- p_space_ids, naming the space that booking booked: "Gym is already booked Mon Dec 14, 6:00 PM to
-- 7:00 PM" (also when Court A was asked for and the whole Gym is booked). When that booking has
-- setup or cleanup time, the held time follows in brackets. Null when nothing overlaps.
create function private.booking_clash_message(p_space_ids uuid[], p_range tstzrange, p_exclude_booking_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select s.name || ' is already booked ' || private.local_span(b.start_at, b.end_at, l.timezone)
         || case when b.setup_minutes > 0 or b.cleanup_minutes > 0
                 then ' (held ' || private.local_span(lower(h.held_range), upper(h.held_range), l.timezone)
                      || ' with setup and cleanup)'
                 else '' end
  from public.booking_space_holds h
  join public.bookings b on b.id = h.booking_id and b.organization_id = h.organization_id
  join public.spaces s on s.id = b.space_id and s.organization_id = b.organization_id
  join public.locations l on l.id = h.location_id and l.organization_id = h.organization_id
  where h.active and h.space_id = any (p_space_ids) and h.held_range && p_range
    and h.booking_id is distinct from p_exclude_booking_id
  order by lower(h.held_range), s.name, b.id
  limit 1
$$;

-- Write the holds of a confirmed booking (its space and that space's active children). A clash
-- raises 23P01 with plain words. Takes the per-space lock the spaces triggers take, so a child added
-- at the same moment either sees this booking's holds or is seen by it.
create function private.place_booking_holds(p_b public.bookings)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_spaces uuid[];
  v_range tstzrange;
  v_msg text;
begin
  perform pg_advisory_xact_lock(hashtextextended('facility:space:' || p_b.space_id::text, 0));
  v_spaces := private.booking_hold_spaces(p_b.space_id);
  v_range := tstzrange(p_b.start_at - make_interval(mins => p_b.setup_minutes),
                       p_b.end_at + make_interval(mins => p_b.cleanup_minutes), '[)');
  v_msg := private.booking_clash_message(v_spaces, v_range, p_b.id);
  if v_msg is not null then
    raise exception '%', v_msg using errcode = 'exclusion_violation';
  end if;
  begin
    insert into public.booking_space_holds (organization_id, location_id, booking_id, space_id, held_range, active)
    select p_b.organization_id, p_b.location_id, p_b.id, x, v_range, true
    from unnest(v_spaces) x;
  exception when exclusion_violation then
    -- A booking committed between the check and the insert.
    raise exception '%', coalesce(private.booking_clash_message(v_spaces, v_range, p_b.id),
                                  'that space was just booked for that time')
      using errcode = 'exclusion_violation';
  end;
end;
$$;

-- Refuse a booking time the space is closed for or outside its hours, unless p_override (the caller
-- has already been checked for facility_schedule admin). Returns whether an override was used.
create function private.check_booking_time(p_space_id uuid, p_start timestamptz, p_end timestamptz, p_override boolean)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_why text := private.booking_time_refusal(p_space_id, p_start, p_end);
  v_name text;
begin
  if v_why is null then
    return false;
  end if;
  if coalesce(p_override, false) then
    return true;
  end if;
  select s.name into v_name from public.spaces s where s.id = p_space_id;
  if v_why = 'closed' then
    raise exception '% is closed at that time', v_name using errcode = 'check_violation', detail = 'closed';
  end if;
  raise exception 'that time is outside the opening hours of %', v_name using errcode = 'check_violation',
    detail = 'outside_hours';
end;
$$;

-- Check the fields every booking shares. Raises 22023 with plain words.
create function private.check_booking_fields(
  p_title text, p_kind text, p_start timestamptz, p_end timestamptz, p_setup integer, p_cleanup integer,
  p_contact_name text, p_contact_note text)
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if p_title is null or char_length(btrim(p_title)) not between 1 and 200 then
    raise exception 'a title needs 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_kind is null or not (p_kind = any (private.booking_kinds())) then
    raise exception 'choose a kind of booking' using errcode = 'invalid_parameter_value';
  end if;
  if p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end) then
    raise exception 'invalid time' using errcode = 'invalid_parameter_value';
  end if;
  if p_end <= p_start then
    raise exception 'a booking ends after it starts' using errcode = 'invalid_parameter_value';
  end if;
  if p_end - p_start > interval '24 hours' then
    raise exception 'a booking lasts at most 24 hours' using errcode = 'invalid_parameter_value';
  end if;
  if p_end <= now() then
    raise exception 'a booking must end in the future' using errcode = 'invalid_parameter_value';
  end if;
  if p_start > now() + private.max_booking_horizon() then
    raise exception 'a booking starts at most 2 years ahead' using errcode = 'invalid_parameter_value';
  end if;
  if p_setup is null or p_cleanup is null or p_setup not between 0 and 240 or p_cleanup not between 0 and 240 then
    raise exception 'setup and cleanup are 0 to 240 minutes' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_contact_name)) > 200 then
    raise exception 'a contact name has at most 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_contact_note)) > 500 then
    raise exception 'a contact note has at most 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  if not private.no_card_number(p_contact_name) or not private.no_card_number(p_contact_note) then
    raise exception 'do not enter card or account numbers' using errcode = 'invalid_parameter_value';
  end if;
end;
$$;

-- Emit a booking.* event: ids, kind and times only.
create function private.emit_booking_event(p_type text, p_b public.bookings, p_extra jsonb default '{}'::jsonb)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  return private.emit_event(
    p_b.organization_id, p_b.location_id, p_type, 'bookings', p_b.id,
    jsonb_build_object(
      'booking_id', p_b.id, 'location_id', p_b.location_id, 'space_id', p_b.space_id, 'kind', p_b.kind,
      'series_id', p_b.series_id, 'start_at', p_b.start_at, 'end_at', p_b.end_at, 'anchor_at', p_b.start_at,
      'actor_person_id', case when (select auth.uid()) is not null then public.current_person_id(p_b.organization_id) end)
    || coalesce(p_extra, '{}'::jsonb));
end;
$$;

-- Insert a confirmed booking with its holds and its booking.confirmed event.
create function private.write_booking(p_b public.bookings)
returns public.bookings
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_b public.bookings%rowtype;
  v_ev uuid;
begin
  insert into public.bookings (organization_id, location_id, space_id, series_id, title, kind, start_at, end_at,
                               setup_minutes, cleanup_minutes, contact_name, contact_note, hours_override,
                               created_by_person_id, client_submission_id)
  values (p_b.organization_id, p_b.location_id, p_b.space_id, p_b.series_id, p_b.title, p_b.kind, p_b.start_at,
          p_b.end_at, p_b.setup_minutes, p_b.cleanup_minutes, p_b.contact_name, p_b.contact_note, p_b.hours_override,
          p_b.created_by_person_id, p_b.client_submission_id)
  returning * into v_b;
  perform private.place_booking_holds(v_b);
  v_ev := private.emit_booking_event('booking.confirmed', v_b);
  update public.bookings b set confirmed_event_id = v_ev where b.id = v_b.id returning * into v_b;
  return v_b;
end;
$$;

-- Cancel a confirmed booking: status, holds inactive, booking.cancelled.
create function private.cancel_one_booking(p_b public.bookings, p_me uuid)
returns void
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
    return;
  end if;
  update public.booking_space_holds h set active = false where h.booking_id = v_b.id and h.active;
  perform private.emit_booking_event('booking.cancelled', v_b);
end;
$$;

-- The row an earlier booking by p_person with p_client_submission_id made, when it was for the same
-- location. Null when there is none. Raises when the id was used for another location.
create function private.booking_submission_replay(p_person_id uuid, p_client_submission_id uuid, p_location_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.bookings%rowtype;
begin
  if p_person_id is null or p_client_submission_id is null then
    return null;
  end if;
  select * into v_prev from public.bookings b
  where b.created_by_person_id = p_person_id and b.client_submission_id = p_client_submission_id;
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
  private.local_span(timestamptz, timestamptz, text),
  private.booking_hold_spaces(uuid),
  private.booking_time_refusal(uuid, timestamptz, timestamptz),
  private.booking_clash_message(uuid[], tstzrange, uuid),
  private.place_booking_holds(public.bookings),
  private.check_booking_time(uuid, timestamptz, timestamptz, boolean),
  private.check_booking_fields(text, text, timestamptz, timestamptz, integer, integer, text, text),
  private.emit_booking_event(text, public.bookings, jsonb),
  private.write_booking(public.bookings),
  private.cancel_one_booking(public.bookings, uuid),
  private.booking_submission_replay(uuid, uuid, uuid)
from public, anon, authenticated;

-- ===========================================================================
-- Spaces (ADR-0006): new children get holds; a space with future bookings does not move
-- ===========================================================================

-- BEFORE UPDATE OF parent_space_id: moving a space to another parent, or out from under one, is
-- refused while the space or either parent holds a future active booking.
create function private.tg_spaces_booking_move()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if new.parent_space_id is not distinct from old.parent_space_id then
    return new;
  end if;
  -- The same per-space locks the booking functions take, in a fixed order.
  for v_id in select x from unnest(array[new.id, old.parent_space_id, new.parent_space_id]) x
              where x is not null order by x loop
    perform pg_advisory_xact_lock(hashtextextended('facility:space:' || v_id::text, 0));
  end loop;
  if exists (select 1 from public.booking_space_holds h
             where h.organization_id = new.organization_id and h.active and upper(h.held_range) > now()
               and h.space_id in (new.id, old.parent_space_id, new.parent_space_id)) then
    raise exception 'a space with future bookings cannot move to or from a parent space'
      using errcode = 'check_violation', detail = 'space_has_bookings';
  end if;
  return new;
end;
$$;

-- AFTER INSERT, or a restore (archived_at set -> null): a child of a parent with future active
-- bookings gets a hold for each of them, in the same transaction. A new child has no bookings, so it
-- cannot clash; a restored child can (its own bookings), and then the restore is refused (23P01).
create function private.tg_spaces_child_holds()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg text;
begin
  if new.parent_space_id is null or new.archived_at is not null then
    return null;
  end if;
  if tg_op = 'UPDATE' and (old.archived_at is null or old.parent_space_id is distinct from new.parent_space_id) then
    return null;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('facility:space:' || new.parent_space_id::text, 0));
  begin
    insert into public.booking_space_holds (organization_id, location_id, booking_id, space_id, held_range, active)
    select h.organization_id, h.location_id, h.booking_id, new.id, h.held_range, true
    from public.booking_space_holds h
    join public.bookings b on b.id = h.booking_id and b.organization_id = h.organization_id
    where h.organization_id = new.organization_id and h.space_id = new.parent_space_id
      and b.space_id = new.parent_space_id and b.status = 'confirmed'
      and h.active and upper(h.held_range) > now()
      and not exists (select 1 from public.booking_space_holds x where x.booking_id = h.booking_id and x.space_id = new.id);
  exception when exclusion_violation then
    v_msg := new.name || ' has bookings at the same time as bookings of the whole space';
    raise exception '%', v_msg using errcode = 'exclusion_violation';
  end;
  return null;
end;
$$;
revoke all on function private.tg_spaces_booking_move(), private.tg_spaces_child_holds() from public, anon, authenticated;

create trigger spaces_booking_move before update of parent_space_id on public.spaces
  for each row execute function private.tg_spaces_booking_move();
create trigger spaces_child_holds after insert or update of archived_at on public.spaces
  for each row execute function private.tg_spaces_child_holds();

-- ===========================================================================
-- Bookings
-- ===========================================================================

-- Book a space. facility_schedule >= edit at the location, with a person there. The space must be
-- active at the location; booking a parent also holds its active children (ADR-0006). A clash with
-- another booking raises 23P01 with plain words ("Court A is already booked Mon Dec 14, 6:00 PM to
-- 7:00 PM"). A time the space is closed or outside its opening hours raises 23514 unless the caller
-- is facility_schedule admin and passes p_override (recorded as hours_override, audited).
-- p_client_submission_id: required; the same person sending it again for the same location gets
-- the first booking's id back (no second booking, no second event). Emits booking.confirmed.
create function public.create_booking(
  p_location_id uuid, p_space_id uuid, p_title text, p_kind text, p_start_at timestamptz, p_end_at timestamptz,
  p_client_submission_id uuid, p_setup_minutes integer default 0, p_cleanup_minutes integer default 0,
  p_contact_name text default null, p_contact_note text default null, p_override boolean default false)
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
  v_b public.bookings%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a booking needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  v_prev := private.booking_submission_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('booking_edit');
  if coalesce(p_override, false)
     and public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'admin') is not true then
    raise exception 'only a facility schedule admin can book outside opening hours' using errcode = 'insufficient_privilege';
  end if;
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is null or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  perform private.check_booking_fields(p_title, p_kind, p_start_at, p_end_at, p_setup_minutes, p_cleanup_minutes,
                                       p_contact_name, p_contact_note);

  v_b.organization_id := v_l.organization_id;
  v_b.location_id := v_l.id;
  v_b.space_id := p_space_id;
  v_b.title := btrim(p_title);
  v_b.kind := p_kind;
  v_b.start_at := p_start_at;
  v_b.end_at := p_end_at;
  v_b.setup_minutes := p_setup_minutes;
  v_b.cleanup_minutes := p_cleanup_minutes;
  v_b.contact_name := nullif(btrim(p_contact_name), '');
  v_b.contact_note := nullif(btrim(p_contact_note), '');
  v_b.created_by_person_id := v_me;
  v_b.client_submission_id := p_client_submission_id;
  v_b.hours_override := private.check_booking_time(p_space_id, p_start_at, p_end_at, p_override);

  begin
    v_b := private.write_booking(v_b);
  exception when unique_violation then
    -- A concurrent retry with the same submission id won.
    v_prev := private.booking_submission_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;
  return v_b.id;
end;
$$;

-- Move, resize or retitle a booking (the kind never changes). facility_schedule >= edit at its
-- location. Every field is replaced (send them all; a null contact clears it). Only a confirmed
-- booking that has not ended. Holds are rewritten when the space, the time or a buffer changes;
-- opening hours and closures are checked again when the space or the time changes (p_override as
-- in create_booking). Emits booking.rescheduled when the space or the time changes.
create function public.update_booking(
  p_booking_id uuid, p_space_id uuid, p_title text, p_start_at timestamptz, p_end_at timestamptz,
  p_setup_minutes integer, p_cleanup_minutes integer, p_contact_name text, p_contact_note text,
  p_override boolean default false)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_b public.bookings%rowtype;
  v_old public.bookings%rowtype;
  v_moved boolean;
  v_holds boolean;
  v_override boolean;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_b from public.bookings b where b.id = p_booking_id;
  if not found or public.has_permission(v_b.organization_id, v_b.location_id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('booking_edit');
  if coalesce(p_override, false)
     and public.has_permission(v_b.organization_id, v_b.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'only a facility schedule admin can book outside opening hours' using errcode = 'insufficient_privilege';
  end if;
  select * into v_old from public.bookings b where b.id = p_booking_id for update;
  if v_old.status <> 'confirmed' then
    raise exception 'this booking is cancelled' using errcode = 'invalid_parameter_value';
  end if;
  if v_old.end_at <= now() then
    raise exception 'a booking that has ended cannot change' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is distinct from v_old.space_id and (p_space_id is null or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_old.organization_id and s.location_id = v_old.location_id
         and s.archived_at is null)) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  perform private.check_booking_fields(p_title, v_old.kind, p_start_at, p_end_at, p_setup_minutes, p_cleanup_minutes,
                                       p_contact_name, p_contact_note);
  v_moved := (p_space_id, p_start_at, p_end_at) is distinct from (v_old.space_id, v_old.start_at, v_old.end_at);
  v_holds := v_moved or (p_setup_minutes, p_cleanup_minutes) is distinct from (v_old.setup_minutes, v_old.cleanup_minutes);
  v_override := case when v_moved then private.check_booking_time(p_space_id, p_start_at, p_end_at, p_override)
                     else v_old.hours_override end;

  update public.bookings b
  set space_id = p_space_id, title = btrim(p_title), start_at = p_start_at, end_at = p_end_at,
      setup_minutes = p_setup_minutes, cleanup_minutes = p_cleanup_minutes,
      contact_name = nullif(btrim(p_contact_name), ''), contact_note = nullif(btrim(p_contact_note), ''),
      hours_override = v_override
  where b.id = v_old.id
    and (b.space_id, b.title, b.start_at, b.end_at, b.setup_minutes, b.cleanup_minutes, b.contact_name, b.contact_note,
         b.hours_override)
        is distinct from (p_space_id, btrim(p_title), p_start_at, p_end_at, p_setup_minutes, p_cleanup_minutes,
                          nullif(btrim(p_contact_name), ''), nullif(btrim(p_contact_note), ''), v_override)
  returning * into v_b;
  if v_b.id is null then
    return;   -- nothing changed
  end if;
  if v_holds then
    -- The old space's lock too, so a child added under it now is not missed.
    perform pg_advisory_xact_lock(hashtextextended('facility:space:' || v_old.space_id::text, 0));
    delete from public.booking_space_holds h where h.booking_id = v_b.id;
    perform private.place_booking_holds(v_b);
  end if;
  if v_moved then
    perform private.emit_booking_event('booking.rescheduled', v_b,
      jsonb_build_object('previous_space_id', v_old.space_id, 'previous_start_at', v_old.start_at,
                         'previous_end_at', v_old.end_at));
  end if;
end;
$$;

-- Cancel a booking. facility_schedule >= edit at its location. Only a confirmed booking that has not
-- ended. Its holds stop counting at once; emits booking.cancelled (which cancels its open tasks).
create function public.cancel_booking(p_booking_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_b public.bookings%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_b from public.bookings b where b.id = p_booking_id;
  if not found or public.has_permission(v_b.organization_id, v_b.location_id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('booking_edit');
  select * into v_b from public.bookings b where b.id = p_booking_id for update;
  if v_b.status <> 'confirmed' then
    raise exception 'this booking is already cancelled' using errcode = 'invalid_parameter_value';
  end if;
  if v_b.end_at <= now() then
    raise exception 'a booking that has ended cannot be cancelled' using errcode = 'invalid_parameter_value';
  end if;
  perform private.cancel_one_booking(v_b, public.current_person_id(v_b.organization_id));
end;
$$;

-- ===========================================================================
-- Series
-- ===========================================================================

-- Book a space every week on p_days_of_week (ISO 1 = Monday .. 7 = Sunday) at p_start_time (local)
-- for p_duration_minutes, from p_starts_on (today or later) to p_ends_on (at most 52 weeks, at most
-- 400 bookings). facility_schedule >= edit, with a person there; p_override as in create_booking
-- (admin only). Every booking is written in this one transaction.
--   Default (all or nothing): if any date clashes with another booking (clash_dates) or falls in a
--   closure or outside opening hours (closed_dates), nothing is written and series_id is null.
--   p_skip_conflicts: those dates are skipped and the rest are written (when no date is left,
--   nothing is written).
-- Returns one row: series_id, booking_count, clash_dates, closed_dates. Same retry rule as
-- create_booking (a retry returns the first call's row). Each booking emits booking.confirmed.
create function public.create_booking_series(
  p_location_id uuid, p_space_id uuid, p_title text, p_kind text, p_days_of_week integer[], p_start_time time,
  p_duration_minutes integer, p_starts_on date, p_ends_on date, p_client_submission_id uuid,
  p_setup_minutes integer default 0, p_cleanup_minutes integer default 0, p_contact_name text default null,
  p_contact_note text default null, p_skip_conflicts boolean default false, p_override boolean default false)
returns table (series_id uuid, booking_count integer, clash_dates date[], closed_dates date[])
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_prev public.booking_series%rowtype;
  v_ser public.booking_series%rowtype;
  v_days smallint[];
  v_dates date[];
  v_d date;
  v_b public.bookings%rowtype;
  v_clash date[] := '{}';
  v_closed date[] := '{}';
  v_n integer := 0;
  v_any_override boolean := false;
  v_why text;
  v_override boolean := coalesce(p_override, false);
  v_skip boolean := coalesce(p_skip_conflicts, false);
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a series needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_prev from public.booking_series s
  where s.created_by_person_id = v_me and s.client_submission_id = p_client_submission_id;
  if found then
    if v_prev.location_id <> v_l.id then
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    return query select v_prev.id, v_prev.booking_count, v_prev.skipped_clash_dates, v_prev.skipped_closed_dates;
    return;
  end if;

  perform private.enforce_write_limit('booking_series');
  if v_override and public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'admin') is not true then
    raise exception 'only a facility schedule admin can book outside opening hours' using errcode = 'insufficient_privilege';
  end if;
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is null or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_days_of_week is null or cardinality(p_days_of_week) > 7 or array_position(p_days_of_week, null) is not null
     or not (p_days_of_week <@ array[1, 2, 3, 4, 5, 6, 7]) then
    raise exception 'choose days of the week' using errcode = 'invalid_parameter_value';
  end if;
  v_days := p_days_of_week::smallint[];
  if not private.valid_days_of_week(v_days) then
    raise exception 'choose days of the week' using errcode = 'invalid_parameter_value';
  end if;
  if p_start_time is null then
    raise exception 'choose a start time' using errcode = 'invalid_parameter_value';
  end if;
  if p_duration_minutes is null or p_duration_minutes not between 1 and 1440 then
    raise exception 'a booking lasts 1 to 1440 minutes' using errcode = 'invalid_parameter_value';
  end if;
  if p_starts_on is null or p_ends_on is null or not isfinite(p_starts_on) or not isfinite(p_ends_on) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  if p_starts_on < (now() at time zone v_l.timezone)::date then
    raise exception 'a series starts today or later' using errcode = 'invalid_parameter_value';
  end if;
  if p_ends_on < p_starts_on then
    raise exception 'a series ends on or after its first day' using errcode = 'invalid_parameter_value';
  end if;
  if p_ends_on >= p_starts_on + 364 then
    raise exception 'a series spans at most 52 weeks' using errcode = 'invalid_parameter_value';
  end if;
  select array_agg(d::date order by d) into v_dates
  from generate_series(p_starts_on::timestamp, p_ends_on::timestamp, interval '1 day') d
  where extract(isodow from d)::smallint = any (v_days);
  if v_dates is null then
    raise exception 'no dates match those days' using errcode = 'invalid_parameter_value';
  end if;
  if cardinality(v_dates) > private.max_bookings_per_series() then
    raise exception 'a series holds at most 400 bookings' using errcode = 'invalid_parameter_value';
  end if;
  -- The shared fields, checked on the last date (it must end in the future and start within the
  -- horizon; every earlier date then starts within it too).
  perform private.check_booking_fields(
    p_title, p_kind, (v_dates[cardinality(v_dates)] + p_start_time) at time zone v_l.timezone,
    ((v_dates[cardinality(v_dates)] + p_start_time) at time zone v_l.timezone) + make_interval(mins => p_duration_minutes),
    p_setup_minutes, p_cleanup_minutes, p_contact_name, p_contact_note);

  begin
    insert into public.booking_series (organization_id, location_id, space_id, title, kind, days_of_week, start_time,
                                       duration_minutes, setup_minutes, cleanup_minutes, starts_on, ends_on,
                                       contact_name, contact_note, created_by_person_id, client_submission_id)
    values (v_l.organization_id, v_l.id, p_space_id, btrim(p_title), p_kind, v_days, p_start_time,
            p_duration_minutes, p_setup_minutes, p_cleanup_minutes, p_starts_on, p_ends_on,
            nullif(btrim(p_contact_name), ''), nullif(btrim(p_contact_note), ''), v_me, p_client_submission_id)
    returning * into v_ser;

    -- At most 400 dates (checked above).
    foreach v_d in array v_dates loop
      v_b := null;
      v_b.organization_id := v_l.organization_id;
      v_b.location_id := v_l.id;
      v_b.space_id := p_space_id;
      v_b.series_id := v_ser.id;
      v_b.title := v_ser.title;
      v_b.kind := p_kind;
      v_b.start_at := (v_d + p_start_time) at time zone v_l.timezone;
      v_b.end_at := v_b.start_at + make_interval(mins => p_duration_minutes);
      v_b.setup_minutes := p_setup_minutes;
      v_b.cleanup_minutes := p_cleanup_minutes;
      v_b.contact_name := v_ser.contact_name;
      v_b.contact_note := v_ser.contact_note;
      v_b.created_by_person_id := v_me;
      if v_b.end_at <= now() then
        -- Today's time has already passed: not booked, not reported.
        continue;
      end if;
      v_why := private.booking_time_refusal(p_space_id, v_b.start_at, v_b.end_at);
      if v_why is not null and not v_override then
        v_closed := v_closed || v_d;
        continue;
      end if;
      v_b.hours_override := v_why is not null;
      begin
        perform private.write_booking(v_b);
        v_n := v_n + 1;
        v_any_override := v_any_override or v_b.hours_override;
      exception when exclusion_violation then
        v_clash := v_clash || v_d;
      end;
    end loop;

    if v_n = 0 or (not v_skip and (cardinality(v_clash) > 0 or cardinality(v_closed) > 0)) then
      raise exception 'series not written' using errcode = 'RR001';
    end if;
    update public.booking_series s
    set booking_count = v_n, skipped_clash_dates = v_clash, skipped_closed_dates = v_closed,
        hours_override = v_any_override
    where s.id = v_ser.id;
  exception
    when sqlstate 'RR001' then
      -- Everything in this block (the series, its bookings, holds and events) is rolled back.
      return query select null::uuid, 0, v_clash, v_closed;
      return;
    when unique_violation then
      -- A concurrent retry with the same submission id won.
      select * into v_prev from public.booking_series s
      where s.created_by_person_id = v_me and s.client_submission_id = p_client_submission_id;
      if found and v_prev.location_id = v_l.id then
        return query select v_prev.id, v_prev.booking_count, v_prev.skipped_clash_dates, v_prev.skipped_closed_dates;
        return;
      end if;
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;
  return query select v_ser.id, v_n, v_clash, v_closed;
end;
$$;

-- Cancel the bookings of a series from a local date on (p_from; that date included). facility_schedule
-- >= edit at the series' location. Bookings already cancelled or already ended are left as they are.
-- Each cancelled booking emits booking.cancelled. Returns how many were cancelled.
create function public.cancel_booking_series(p_series_id uuid, p_from date)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.booking_series%rowtype;
  v_tz text;
  v_me uuid;
  v_b public.bookings%rowtype;
  v_n integer := 0;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.booking_series s where s.id = p_series_id;
  if not found or public.has_permission(v_s.organization_id, v_s.location_id, 'facility_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('booking_series');
  if p_from is null or not isfinite(p_from) then
    raise exception 'choose a date' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_s from public.booking_series s where s.id = p_series_id for update;
  select l.timezone into v_tz from public.locations l where l.id = v_s.location_id;
  v_me := public.current_person_id(v_s.organization_id);
  -- At most 400 bookings per series.
  for v_b in
    select * from public.bookings b
    where b.series_id = v_s.id and b.organization_id = v_s.organization_id and b.status = 'confirmed'
      and b.end_at > now() and (b.start_at at time zone v_tz)::date >= p_from
    order by b.start_at
    for update
  loop
    perform private.cancel_one_booking(v_b, v_me);
    v_n := v_n + 1;
  end loop;
  update public.booking_series s set cancelled_from = least(coalesce(s.cancelled_from, p_from), p_from)
  where s.id = v_s.id and s.cancelled_from is distinct from least(coalesce(s.cancelled_from, p_from), p_from);
  return v_n;
end;
$$;

-- ===========================================================================
-- Finding free spaces
-- ===========================================================================

-- The active spaces at a location that could be booked from p_start to p_end (with the given setup
-- and cleanup): nothing they would hold is booked then, and they are open (no closure, inside their
-- opening hours). facility_schedule >= view at the location. Reads only.
create function public.find_free_spaces(
  p_location_id uuid, p_start timestamptz, p_end timestamptz, p_setup_minutes integer default 0,
  p_cleanup_minutes integer default 0)
returns table (space_id uuid, space_name text, parent_space_id uuid, space_kind_id uuid, capacity integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_range tstzrange;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'view') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end) then
    raise exception 'invalid time' using errcode = 'invalid_parameter_value';
  end if;
  if p_end <= p_start then
    raise exception 'a booking ends after it starts' using errcode = 'invalid_parameter_value';
  end if;
  if p_end - p_start > interval '24 hours' then
    raise exception 'a booking lasts at most 24 hours' using errcode = 'invalid_parameter_value';
  end if;
  if p_setup_minutes is null or p_cleanup_minutes is null
     or p_setup_minutes not between 0 and 240 or p_cleanup_minutes not between 0 and 240 then
    raise exception 'setup and cleanup are 0 to 240 minutes' using errcode = 'invalid_parameter_value';
  end if;
  v_range := tstzrange(p_start - make_interval(mins => p_setup_minutes), p_end + make_interval(mins => p_cleanup_minutes), '[)');
  return query
  select s.id, s.name, s.parent_space_id, s.space_kind_id, s.capacity
  from public.spaces s
  where s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.archived_at is null
    and not exists (select 1 from public.booking_space_holds h
                    where h.active and h.space_id = any (private.booking_hold_spaces(s.id)) and h.held_range && v_range)
    and private.booking_time_refusal(s.id, p_start, p_end) is null
  order by coalesce(s.parent_space_id, s.id), s.parent_space_id nulls first, s.sort_order, s.name;
end;
$$;

-- ===========================================================================
-- Booking task templates: facility_schedule admin at the location
-- ===========================================================================

-- Create (p_booking_task_template_id null) or change when a task is due for bookings of a kind at a
-- location: p_anchor 'before_start' (due p_offset_minutes before the start) or 'after_end' (due
-- p_offset_minutes after the end), 0 to 1440 minutes. The task template must be active, of the
-- organization, organization-wide or at this location, and readable by the caller (tasks admin;
-- 22023 "unknown task template" otherwise). At most 5 active per location and kind. The kind and the
-- task template never change (archive and add another).
create function public.save_booking_task_template(
  p_location_id uuid, p_booking_kind text, p_task_template_id uuid, p_anchor text, p_offset_minutes integer,
  p_booking_task_template_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_bt public.booking_task_templates%rowtype;
  v_t public.task_templates%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_booking_task_template_id is not null then
    select * into v_bt from public.booking_task_templates bt where bt.id = p_booking_task_template_id;
    -- A row of another location (or organization) is refused like an unknown id.
    if not found or v_bt.organization_id <> v_l.organization_id or v_bt.location_id <> v_l.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('facility_config');
  if p_anchor is null or p_anchor not in ('before_start', 'after_end') then
    raise exception 'choose before the start or after the end' using errcode = 'invalid_parameter_value';
  end if;
  if p_offset_minutes is null or p_offset_minutes not between 0 and 1440 then
    raise exception 'the offset is 0 to 1440 minutes' using errcode = 'invalid_parameter_value';
  end if;
  if p_booking_task_template_id is not null then
    if p_booking_kind is distinct from v_bt.booking_kind or p_task_template_id is distinct from v_bt.task_template_id then
      raise exception 'the kind and the task template cannot change' using errcode = 'invalid_parameter_value';
    end if;
    select * into v_bt from public.booking_task_templates bt where bt.id = p_booking_task_template_id for update;
    if v_bt.archived_at is not null then
      raise exception 'this booking task is archived' using errcode = 'invalid_parameter_value';
    end if;
    update public.booking_task_templates bt set anchor = p_anchor, offset_minutes = p_offset_minutes
    where bt.id = v_bt.id and (bt.anchor, bt.offset_minutes) is distinct from (p_anchor, p_offset_minutes);
    return v_bt.id;
  end if;
  if p_booking_kind is null or not (p_booking_kind = any (private.booking_kinds())) then
    raise exception 'choose a kind of booking' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_t from public.task_templates t
  where t.id = p_task_template_id and t.organization_id = v_l.organization_id and t.archived_at is null
    and (t.location_id is null or t.location_id = v_l.id);
  if not found or private.can_read_task_template(v_t.organization_id, v_t.location_id, v_t.assign_person_id) is not true then
    raise exception 'unknown task template' using errcode = 'invalid_parameter_value';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('facility:booking_tasks:' || v_l.id::text, 0));
  if (select count(*) from public.booking_task_templates bt
      where bt.location_id = v_l.id and bt.booking_kind = p_booking_kind and bt.archived_at is null)
     >= private.max_booking_task_templates() then
    raise exception 'at most 5 tasks per kind of booking' using errcode = 'check_violation', detail = 'too_many_booking_tasks';
  end if;
  begin
    insert into public.booking_task_templates (organization_id, location_id, booking_kind, task_template_id, anchor,
                                               offset_minutes, created_by_person_id)
    values (v_l.organization_id, v_l.id, p_booking_kind, v_t.id, p_anchor, p_offset_minutes,
            public.current_person_id(v_l.organization_id))
    returning * into v_bt;
  exception when unique_violation then
    raise exception 'that task is already made for this kind of booking' using errcode = 'invalid_parameter_value';
  end;
  return v_bt.id;
end;
$$;

-- Archive (or restore) a booking task template. A restore counts against the 5 and needs the task
-- template still active.
create function public.archive_booking_task_template(p_booking_task_template_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_bt public.booking_task_templates%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_bt from public.booking_task_templates bt where bt.id = p_booking_task_template_id;
  if not found or public.has_permission(v_bt.organization_id, v_bt.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('facility_config');
  perform pg_advisory_xact_lock(hashtextextended('facility:booking_tasks:' || v_bt.location_id::text, 0));
  select * into v_bt from public.booking_task_templates bt where bt.id = p_booking_task_template_id for update;
  if not coalesce(p_archived, true) and v_bt.archived_at is not null then
    if (select count(*) from public.booking_task_templates bt
        where bt.location_id = v_bt.location_id and bt.booking_kind = v_bt.booking_kind and bt.archived_at is null)
       >= private.max_booking_task_templates() then
      raise exception 'at most 5 tasks per kind of booking' using errcode = 'check_violation', detail = 'too_many_booking_tasks';
    end if;
    if exists (select 1 from public.task_templates t where t.id = v_bt.task_template_id and t.archived_at is not null) then
      raise exception 'that task template is archived' using errcode = 'invalid_parameter_value';
    end if;
  end if;
  begin
    update public.booking_task_templates bt
    set archived_at = case when coalesce(p_archived, true) then coalesce(bt.archived_at, now()) end
    where bt.id = v_bt.id;
  exception when unique_violation then
    raise exception 'that task is already made for this kind of booking' using errcode = 'invalid_parameter_value';
  end;
end;
$$;

-- ===========================================================================
-- Coverage rules: facility_schedule admin at the location
-- ===========================================================================

-- Create (p_rule_id null) or change a coverage rule: bookings at the location (optionally only of
-- p_booking_kind, and only of p_space_id (or a child of it) or of spaces of p_space_kind_id, not
-- both) need at least p_min_staff (1 to 20) people of p_position_id on published shifts for their
-- whole time. The position must be active, organization-wide or at this location. At most 100
-- active rules per location; one active rule per (position, kind, space, kind of space).
create function public.save_coverage_rule(
  p_location_id uuid, p_position_id uuid, p_min_staff integer, p_booking_kind text default null,
  p_space_id uuid default null, p_space_kind_id uuid default null, p_rule_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_r public.coverage_rules%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_rule_id is not null then
    select * into v_r from public.coverage_rules r where r.id = p_rule_id;
    if not found or v_r.organization_id <> v_l.organization_id or v_r.location_id <> v_l.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('facility_config');
  if p_min_staff is null or p_min_staff not between 1 and 20 then
    raise exception 'the minimum is 1 to 20 people' using errcode = 'invalid_parameter_value';
  end if;
  if p_booking_kind is not null and not (p_booking_kind = any (private.booking_kinds())) then
    raise exception 'choose a kind of booking' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is not null and p_space_kind_id is not null then
    raise exception 'choose a space or a kind of space, not both' using errcode = 'invalid_parameter_value';
  end if;
  if p_position_id is null or not exists (
       select 1 from public.positions p
       where p.id = p_position_id and p.organization_id = v_l.organization_id and p.archived_at is null
         and (p.location_id is null or p.location_id = v_l.id)) then
    raise exception 'unknown position' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is not null and not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_kind_id is not null and not exists (
       select 1 from public.space_kinds k
       where k.id = p_space_kind_id and k.organization_id = v_l.organization_id and k.archived_at is null) then
    raise exception 'unknown kind of space' using errcode = 'invalid_parameter_value';
  end if;
  if p_rule_id is not null then
    select * into v_r from public.coverage_rules r where r.id = p_rule_id for update;
    if v_r.archived_at is not null then
      raise exception 'this coverage rule is archived' using errcode = 'invalid_parameter_value';
    end if;
    begin
      update public.coverage_rules r
      set position_id = p_position_id, min_staff = p_min_staff, booking_kind = p_booking_kind,
          space_id = p_space_id, space_kind_id = p_space_kind_id
      where r.id = v_r.id
        and (r.position_id, r.min_staff, r.booking_kind, r.space_id, r.space_kind_id)
            is distinct from (p_position_id, p_min_staff, p_booking_kind, p_space_id, p_space_kind_id);
    exception when unique_violation then
      raise exception 'a rule like that already exists' using errcode = 'invalid_parameter_value';
    end;
    return v_r.id;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('facility:coverage_rules:' || v_l.id::text, 0));
  if (select count(*) from public.coverage_rules r where r.location_id = v_l.id and r.archived_at is null)
     >= private.max_coverage_rules_per_location() then
    raise exception 'a location holds at most 100 coverage rules' using errcode = 'check_violation',
      detail = 'too_many_coverage_rules';
  end if;
  begin
    insert into public.coverage_rules (organization_id, location_id, space_id, space_kind_id, booking_kind, position_id,
                                       min_staff, created_by_person_id)
    values (v_l.organization_id, v_l.id, p_space_id, p_space_kind_id, p_booking_kind, p_position_id, p_min_staff,
            public.current_person_id(v_l.organization_id))
    returning * into v_r;
  exception when unique_violation then
    raise exception 'a rule like that already exists' using errcode = 'invalid_parameter_value';
  end;
  return v_r.id;
end;
$$;

-- Archive (or restore) a coverage rule. A restore counts against the 100.
create function public.archive_coverage_rule(p_rule_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.coverage_rules%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.coverage_rules r where r.id = p_rule_id;
  if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'facility_schedule', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('facility_config');
  perform pg_advisory_xact_lock(hashtextextended('facility:coverage_rules:' || v_r.location_id::text, 0));
  select * into v_r from public.coverage_rules r where r.id = p_rule_id for update;
  if not coalesce(p_archived, true) and v_r.archived_at is not null
     and (select count(*) from public.coverage_rules r where r.location_id = v_r.location_id and r.archived_at is null)
         >= private.max_coverage_rules_per_location() then
    raise exception 'a location holds at most 100 coverage rules' using errcode = 'check_violation',
      detail = 'too_many_coverage_rules';
  end if;
  begin
    update public.coverage_rules r
    set archived_at = case when coalesce(p_archived, true) then coalesce(r.archived_at, now()) end
    where r.id = v_r.id;
  exception when unique_violation then
    raise exception 'a rule like that already exists' using errcode = 'invalid_parameter_value';
  end;
end;
$$;

-- ===========================================================================
-- Coverage
-- ===========================================================================

-- What a confirmed booking needs and has, per position: required = the largest min_staff of the
-- active rules that match it (its location; its kind or every kind; its space, its parent, its kind
-- of space, or every space; an active position), scheduled = the fewest people of that position on
-- scheduled shifts of published schedules at the location at any moment of the booking (from its
-- start to its end; setup and cleanup not included). One row per position a rule asks for.
create function private.booking_coverage(p_booking_id uuid)
returns table (position_id uuid, required integer, scheduled integer)
language sql
stable
security definer
set search_path = ''
as $$
  with b as (
    select bk.*, s.parent_space_id, s.space_kind_id
    from public.bookings bk
    join public.spaces s on s.id = bk.space_id and s.organization_id = bk.organization_id
    where bk.id = p_booking_id and bk.status = 'confirmed'),
  need as (
    select r.position_id, max(r.min_staff)::integer as required
    from b
    join public.coverage_rules r on r.organization_id = b.organization_id and r.location_id = b.location_id
     and r.archived_at is null
     and (r.booking_kind is null or r.booking_kind = b.kind)
     and (r.space_id is null or r.space_id = b.space_id or r.space_id = b.parent_space_id)
     and (r.space_kind_id is null or r.space_kind_id = b.space_kind_id)
    join public.positions p on p.id = r.position_id and p.organization_id = r.organization_id and p.archived_at is null
    group by r.position_id),
  on_shift as (
    select sh.position_id, sh.assigned_person_id, sh.starts_at, sh.ends_at
    from b
    join public.shifts sh on sh.organization_id = b.organization_id and sh.location_id = b.location_id
     and sh.status = 'scheduled' and sh.assigned_person_id is not null
     and sh.starts_at < b.end_at and sh.ends_at > b.start_at
    join public.schedules sc on sc.id = sh.schedule_id and sc.organization_id = sh.organization_id and sc.status = 'published'
    where sh.position_id in (select n.position_id from need n))
  select n.position_id, n.required,
         -- The count only drops at a shift's end, so its smallest value over [start, end) is at the
         -- start or at one of those ends.
         (select coalesce(min((select count(distinct o.assigned_person_id) from on_shift o
                               where o.position_id = n.position_id and o.starts_at <= pt.t and o.ends_at > pt.t)), 0)::integer
          from (select b.start_at as t from b
                union
                select o.ends_at from on_shift o, b
                where o.position_id = n.position_id and o.ends_at > b.start_at and o.ends_at < b.end_at) pt)
  from need n
$$;

-- The coverage gaps of confirmed bookings of one location that overlap [p_from, p_to): one row per
-- booking and position whose scheduled count is below the required count.
create function private.location_coverage_gaps(p_organization_id uuid, p_location_id uuid, p_from timestamptz, p_to timestamptz)
returns table (booking_id uuid, space_id uuid, kind text, start_at timestamptz, end_at timestamptz,
               position_id uuid, required integer, scheduled integer)
language sql
stable
security definer
set search_path = ''
as $$
  select b.id, b.space_id, b.kind, b.start_at, b.end_at, c.position_id, c.required, c.scheduled
  from public.bookings b
  cross join lateral private.booking_coverage(b.id) c
  where b.organization_id = p_organization_id and b.location_id = p_location_id and b.status = 'confirmed'
    and b.start_at < p_to and b.end_at > p_from and c.scheduled < c.required
  order by b.start_at, b.id, c.position_id
$$;

revoke all on function
  private.booking_coverage(uuid),
  private.location_coverage_gaps(uuid, uuid, timestamptz, timestamptz)
from public, anon, authenticated;

-- The coverage gaps at a location from p_from to p_to (at most 31 days): each confirmed booking in
-- that window and each position a coverage rule asks for where fewer people are on published shifts
-- than required. facility_schedule admin or staff_schedule >= edit at the location. Ids, kinds,
-- times and counts only. Reads only.
create function public.coverage_gaps(p_location_id uuid, p_from timestamptz, p_to timestamptz)
returns table (booking_id uuid, space_id uuid, kind text, start_at timestamptz, end_at timestamptz,
               position_id uuid, required integer, scheduled integer)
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
  if not found or private.can_read_coverage(v_l.organization_id, v_l.id) is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to) or p_to <= p_from then
    raise exception 'invalid time' using errcode = 'invalid_parameter_value';
  end if;
  if p_to - p_from > interval '31 days' then
    raise exception 'look at most 31 days at a time' using errcode = 'invalid_parameter_value';
  end if;
  return query select * from private.location_coverage_gaps(v_l.organization_id, v_l.id, p_from, p_to);
end;
$$;

revoke all on function
  public.create_booking(uuid, uuid, text, text, timestamptz, timestamptz, uuid, integer, integer, text, text, boolean),
  public.update_booking(uuid, uuid, text, timestamptz, timestamptz, integer, integer, text, text, boolean),
  public.cancel_booking(uuid),
  public.create_booking_series(uuid, uuid, text, text, integer[], time, integer, date, date, uuid, integer, integer, text, text, boolean, boolean),
  public.cancel_booking_series(uuid, date),
  public.find_free_spaces(uuid, timestamptz, timestamptz, integer, integer),
  public.save_booking_task_template(uuid, text, uuid, text, integer, uuid),
  public.archive_booking_task_template(uuid, boolean),
  public.save_coverage_rule(uuid, uuid, integer, text, uuid, uuid, uuid),
  public.archive_coverage_rule(uuid, boolean),
  public.coverage_gaps(uuid, timestamptz, timestamptz)
from public, anon, authenticated;
grant execute on function
  public.create_booking(uuid, uuid, text, text, timestamptz, timestamptz, uuid, integer, integer, text, text, boolean),
  public.update_booking(uuid, uuid, text, timestamptz, timestamptz, integer, integer, text, text, boolean),
  public.cancel_booking(uuid),
  public.create_booking_series(uuid, uuid, text, text, integer[], time, integer, date, date, uuid, integer, integer, text, text, boolean, boolean),
  public.cancel_booking_series(uuid, date),
  public.find_free_spaces(uuid, timestamptz, timestamptz, integer, integer),
  public.save_booking_task_template(uuid, text, uuid, text, integer, uuid),
  public.archive_booking_task_template(uuid, boolean),
  public.save_coverage_rule(uuid, uuid, integer, text, uuid, uuid, uuid),
  public.archive_coverage_rule(uuid, boolean),
  public.coverage_gaps(uuid, timestamptz, timestamptz)
to authenticated, service_role;

-- ===========================================================================
-- Admin home: admin_attention gains coverage_gaps_48h (a new column, so drop and create)
-- ===========================================================================
-- Same as 20261210000100 (every count, null rule and refusal unchanged), plus:
--   coverage_gaps_48h   facility_schedule = admin: (booking, position) coverage gaps of confirmed
--                       bookings starting in the next 48 hours
drop function public.admin_attention(uuid);
create function public.admin_attention(p_location_id uuid)
returns table (
  overdue_tasks bigint, uncovered_shifts_48h bigint, missed_checklists_today bigint, open_checklists_now bigint,
  incidents_waiting bigint, accidents_waiting bigint, pending_time_off bigint, pending_swaps_and_claims bigint,
  handoffs_unread_by_me bigint, over_capacity_today bigint, coverage_gaps_48h bigint)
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
       where g.start_at > v_now and g.start_at <= v_now + interval '48 hours') end;
end;
$$;
revoke all on function public.admin_attention(uuid) from public, anon, authenticated;
grant execute on function public.admin_attention(uuid) to authenticated, service_role;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a sub)
-- ===========================================================================

-- The open tasks a booking's events made: tasks keyed on its booking.confirmed event (booking task
-- templates and workflow rules on booking.confirmed alike).
-- booking.confirmed -> the booking's tasks, at most once per booking and template: for every active
-- booking task template of the booking's location and kind (with an active task template that
-- still serves the location), a task keyed on (this event, the task template), due p_offset before
-- the start or after the end, at the booked space. Only for the event the booking recorded as its
-- confirmation, and only while the booking is confirmed (a cancelled booking makes none). Run again,
-- it creates nothing new. Returns the number of the booking's template tasks (new or existing).
create function public.create_booking_tasks(p_event_id uuid)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_e public.outbox_events%rowtype;
  v_b public.bookings%rowtype;
  v_bt public.booking_task_templates%rowtype;
  v_tpl public.task_templates%rowtype;
  v_t public.tasks%rowtype;
  v_person uuid;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  select * into v_e from public.outbox_events e where e.id = p_event_id;
  if not found or v_e.type <> 'booking.confirmed' or v_e.entity_table <> 'bookings' then
    return 0;
  end if;
  -- FOR SHARE: a cancel waits for this to commit, so its booking.cancelled sees these tasks.
  select * into v_b from public.bookings b
  where b.id = v_e.entity_id and b.organization_id = v_e.organization_id
  for share;
  if not found or v_b.status <> 'confirmed' or v_b.confirmed_event_id is distinct from v_e.id then
    return 0;
  end if;
  -- At most 5 active rows per location and kind.
  for v_bt in
    select bt.* from public.booking_task_templates bt
    join public.task_templates t on t.id = bt.task_template_id and t.organization_id = bt.organization_id
    where bt.organization_id = v_b.organization_id and bt.location_id = v_b.location_id
      and bt.booking_kind = v_b.kind and bt.archived_at is null and t.archived_at is null
      and (t.location_id is null or t.location_id = v_b.location_id)
    order by bt.created_at, bt.id
  loop
    select * into v_tpl from public.task_templates t where t.id = v_bt.task_template_id;
    if exists (select 1 from public.tasks t where t.source_event_id = v_e.id and t.task_template_id = v_tpl.id) then
      v_n := v_n + 1;
      continue;
    end if;
    v_person := case when v_tpl.assign_to = 'person'
                          and private.valid_task_assignee(v_b.organization_id, v_b.location_id, v_tpl.assign_person_id)
                     then v_tpl.assign_person_id end;
    v_t := null;
    insert into public.tasks (
      organization_id, location_id, space_id, title, instructions, priority, due_at,
      assigned_person_id, assigned_job_title_id, source_event_id, source_rule_id, task_template_id)
    values (
      v_b.organization_id, v_b.location_id, v_b.space_id, v_tpl.title, v_tpl.instructions, v_tpl.default_priority,
      case v_bt.anchor when 'before_start' then v_b.start_at - make_interval(mins => v_bt.offset_minutes)
                       else v_b.end_at + make_interval(mins => v_bt.offset_minutes) end,
      v_person,
      case when v_tpl.assign_to = 'job_title' then v_tpl.assign_job_title_id end,
      v_e.id, null, v_tpl.id)
    on conflict (source_event_id, task_template_id) do nothing
    returning * into v_t;
    if v_t.id is not null then
      perform private.record_task_change(v_t, 'created', null, null, v_e.id, v_e.correlation_id);
    end if;
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

-- booking.rescheduled -> the booking's open tasks follow it: a booking-template task is due again
-- relative to the new start or end (its template's anchor and offset), a workflow-rule task at the
-- new start plus its template's offset; both move to the booked space. Reads the booking as it is
-- now, so running it again (or late) changes nothing more. Returns the number of tasks changed.
create function public.move_booking_tasks(p_event_id uuid)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_e public.outbox_events%rowtype;
  v_b public.bookings%rowtype;
  v_t public.tasks%rowtype;
  v_due timestamptz;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  select * into v_e from public.outbox_events e where e.id = p_event_id;
  if not found or v_e.type <> 'booking.rescheduled' or v_e.entity_table <> 'bookings' then
    return 0;
  end if;
  select * into v_b from public.bookings b
  where b.id = v_e.entity_id and b.organization_id = v_e.organization_id
  for share;
  if not found or v_b.status <> 'confirmed' or v_b.confirmed_event_id is null then
    return 0;
  end if;
  for v_t in
    select * from public.tasks t
    where t.organization_id = v_b.organization_id and t.source_event_id = v_b.confirmed_event_id
      and t.status in ('open', 'in_progress')
    order by t.id
    for update
  loop
    if v_t.source_rule_id is null then
      select case bt.anchor when 'before_start' then v_b.start_at - make_interval(mins => bt.offset_minutes)
                            else v_b.end_at + make_interval(mins => bt.offset_minutes) end
      into v_due
      from public.booking_task_templates bt
      where bt.organization_id = v_b.organization_id and bt.location_id = v_b.location_id
        and bt.booking_kind = v_b.kind and bt.task_template_id = v_t.task_template_id
      order by bt.archived_at is null desc, bt.archived_at desc nulls first, bt.created_at desc
      limit 1;
      if not found then
        v_due := v_t.due_at;
      end if;
    else
      select case when t.due_offset_minutes is not null
                  then v_b.start_at + make_interval(mins => t.due_offset_minutes) end
      into v_due
      from public.task_templates t where t.id = v_t.task_template_id;
    end if;
    update public.tasks t set due_at = v_due, space_id = v_b.space_id
    where t.id = v_t.id and (t.due_at, t.space_id) is distinct from (v_due, v_b.space_id);
    if found then
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end;
$$;

-- booking.cancelled -> cancel the booking's open and in-progress tasks (booking-template and
-- workflow-rule tasks keyed on its booking.confirmed event). Each gets a 'cancelled' history row
-- caused by this event (system actor). Run again, it finds nothing open. Returns the number cancelled.
create function public.cancel_booking_tasks(p_event_id uuid)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_e public.outbox_events%rowtype;
  v_b public.bookings%rowtype;
  v_t public.tasks%rowtype;
  v_from text;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  select * into v_e from public.outbox_events e where e.id = p_event_id;
  if not found or v_e.type <> 'booking.cancelled' or v_e.entity_table <> 'bookings' then
    return 0;
  end if;
  select * into v_b from public.bookings b
  where b.id = v_e.entity_id and b.organization_id = v_e.organization_id;
  if not found or v_b.status <> 'cancelled' or v_b.confirmed_event_id is null then
    return 0;
  end if;
  for v_t in
    select * from public.tasks t
    where t.organization_id = v_b.organization_id and t.source_event_id = v_b.confirmed_event_id
      and t.status in ('open', 'in_progress')
    order by t.id
    for update
  loop
    v_from := v_t.status;
    update public.tasks t set status = 'cancelled', cancelled_at = now() where t.id = v_t.id
    returning * into v_t;
    perform private.record_task_change(v_t, 'cancelled', v_from, null, v_e.id, v_e.correlation_id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

-- The coverage sweep (/api/cron/coverage, every 15 minutes). First clears the open alerts whose gap
-- is gone (covered, the booking cancelled or moved, the rule archived). Then emits
-- booking.coverage_gap for each gap of a confirmed booking starting within p_within (1 minute to 14
-- days; default 48 hours) that has no open alert: once per booking and position until it is
-- covered, at most 30 per location per clock hour (a gap over the cap is not recorded, so a later
-- run announces it), at most p_limit per run, round-robin by organization (each organization's
-- soonest first). Safe to run concurrently and repeatedly. Returns the number of events emitted.
create function public.emit_coverage_gap_events(p_within interval default interval '48 hours', p_limit integer default 500)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_g record;
  v_a public.booking_coverage_alerts%rowtype;
  v_ev uuid;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  if p_within is null or p_within < interval '1 minute' or p_within > interval '14 days' then
    raise exception 'invalid window' using errcode = 'invalid_parameter_value';
  end if;
  if p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;

  -- 1. Clear the alerts whose gap is gone.
  update public.booking_coverage_alerts a set cleared_at = now()
  from public.bookings b
  where a.cleared_at is null and b.id = a.booking_id and b.organization_id = a.organization_id
    and (b.status <> 'confirmed' or b.start_at <> a.booking_start_at
         or not exists (select 1 from private.booking_coverage(b.id) c
                        where c.position_id = a.position_id and c.scheduled < c.required));

  -- 2. Announce the new gaps.
  for v_g in
    select g.* from (
      select b.organization_id, b.location_id, b.id as booking_id, b.space_id, b.start_at, b.end_at,
             c.position_id, c.required, c.scheduled,
             row_number() over (partition by b.organization_id order by b.start_at, b.id, c.position_id) as rn
      from public.bookings b
      cross join lateral private.booking_coverage(b.id) c
      where b.status = 'confirmed' and b.start_at > now() and b.start_at <= now() + p_within
        and c.scheduled < c.required
        and not exists (select 1 from public.booking_coverage_alerts a
                        where a.booking_id = b.id and a.position_id = c.position_id and a.cleared_at is null)) g
    order by g.rn, g.start_at
    limit p_limit
  loop
    -- Another run may have announced it since.
    continue when exists (select 1 from public.booking_coverage_alerts a
                          where a.booking_id = v_g.booking_id and a.position_id = v_g.position_id and a.cleared_at is null);
    continue when not public.consume_rate_limit('facility.coverage_gap',
                                                v_g.organization_id::text || ':' || v_g.location_id::text,
                                                private.max_coverage_gap_per_hour(), 3600);
    begin
      v_ev := private.emit_event(
        v_g.organization_id, v_g.location_id, 'booking.coverage_gap', 'bookings', v_g.booking_id,
        jsonb_build_object('booking_id', v_g.booking_id, 'location_id', v_g.location_id, 'space_id', v_g.space_id,
                           'position_id', v_g.position_id, 'required', v_g.required, 'scheduled', v_g.scheduled,
                           'start_at', v_g.start_at, 'end_at', v_g.end_at, 'anchor_at', v_g.start_at));
      insert into public.booking_coverage_alerts (organization_id, location_id, booking_id, position_id,
                                                  booking_start_at, required, scheduled, event_id)
      values (v_g.organization_id, v_g.location_id, v_g.booking_id, v_g.position_id, v_g.start_at,
              v_g.required, v_g.scheduled, v_ev);
      v_n := v_n + 1;
    exception when unique_violation then
      -- A concurrent run recorded it first; its event stands, this one is rolled back.
      null;
    end;
  end loop;
  return v_n;
end;
$$;

-- The booking a booking.* event is about (same organization as the event): location and space names
-- for a notification title. Never the contact name or note.
create function public.worker_booking_for_event(p_event_id uuid)
returns table (booking_id uuid, organization_id uuid, location_id uuid, location_name text, location_timezone text,
               space_id uuid, space_name text, title text, kind text, start_at timestamptz, end_at timestamptz,
               status text, series_id uuid)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select b.id, b.organization_id, b.location_id, l.name, l.timezone, s.id, s.name, b.title, b.kind, b.start_at,
         b.end_at, b.status, b.series_id
  from public.outbox_events e
  join public.bookings b on b.id = e.entity_id and b.organization_id = e.organization_id
  join public.locations l on l.id = b.location_id and l.organization_id = b.organization_id
  join public.spaces s on s.id = b.space_id and s.organization_id = b.organization_id
  where e.id = p_event_id and e.entity_table = 'bookings' and e.type like 'booking.%';
end;
$$;

-- Who to tell about a booking.coverage_gap event (one row per person; active, non-archived members of
-- the event's organization): people with staff_schedule >= edit at the location ('scheduler'), then
-- facility_schedule admins there ('facility_admin'). Only while the gap's alert is still open (a
-- covered, moved or cancelled booking tells nobody).
create function public.worker_coverage_gap_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_a public.booking_coverage_alerts%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.type <> 'booking.coverage_gap' then
    return;
  end if;
  select * into v_a from public.booking_coverage_alerts a
  where a.event_id = v_ev.id and a.organization_id = v_ev.organization_id and a.cleared_at is null;
  if not found then
    return;
  end if;
  return query
  with candidates as (
    select x as pid, 'scheduler'::text as why, 1 as rank
    from private.staffing_location_people(v_a.organization_id, v_a.location_id, 'staff_schedule', 'edit') x
    union all
    select x, 'facility_admin', 2
    from private.staffing_location_people(v_a.organization_id, v_a.location_id, 'facility_schedule', 'admin') x)
  select distinct on (c.pid) c.pid, c.why
  from candidates c
  join public.people p on p.id = c.pid and p.organization_id = v_a.organization_id and p.archived_at is null
  order by c.pid, c.rank;
end;
$$;

revoke all on function
  public.create_booking_tasks(uuid),
  public.move_booking_tasks(uuid),
  public.cancel_booking_tasks(uuid),
  public.emit_coverage_gap_events(interval, integer),
  public.worker_booking_for_event(uuid),
  public.worker_coverage_gap_recipients(uuid)
from public, anon, authenticated;
grant execute on function
  public.create_booking_tasks(uuid),
  public.move_booking_tasks(uuid),
  public.cancel_booking_tasks(uuid),
  public.emit_coverage_gap_events(interval, integer),
  public.worker_booking_for_event(uuid),
  public.worker_coverage_gap_recipients(uuid)
to service_role;

-- ===========================================================================
-- Job schedule (20261207000100, ADR-0007): a sixth job for /api/cron/coverage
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
    jsonb_build_object('name', 'rec-reports-coverage',              'schedule', '9-59/15 * * * *', 'path', '/api/cron/coverage')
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
