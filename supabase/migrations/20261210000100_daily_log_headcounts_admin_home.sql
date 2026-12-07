-- Phase 4 slice 4c: daily log and handoffs, headcounts, admin home, starter checklists
-- (modules 4, 19 and 20; docs/plans/phase-4.md). Built with the lessons of the 4a and 4b
-- reviews from the start (20261208000200, 20261209000200):
--   * every write is a SECURITY DEFINER RPC (search_path '', in-body checks); tenants get SELECT
--     policies only and service_role gets no SELECT on any table here (workers call the
--     worker_* functions);
--   * every submission takes a required client_submission_id: the same person sending it again
--     for the same location gets the first row's id back and nothing is written;
--   * per-person write limits (PT429) below the per-location / per-space event caps, and the
--     caps themselves are silent (the row saves, events_capped = true);
--   * events and notifications carry ids, counts, dates and times only, never free text;
--   * free text (entry bodies, headcount notes) is redacted in the audit log;
--   * every loop is bounded; every level check goes through has_permission /
--     person_effective_level, so a module switched off at a location refuses there.
--
--   daily_log_categories   per-organization choices for daily log entries (seeded for every org)
--   daily_log_entries      append-only log lines at a location, on its local business date; a
--                          handoff is an entry with is_handoff; a correction is a new entry that
--                          points at the earlier one (the original stays)
--   daily_log_reads        who read which handoff, once per person (mark_handoff_read)
--   headcount_points       named counting points of a space, optional times of day to count
--   headcounts             append-only counts entered by staff; a wrong count is fixed by entering
--                          a new one
--   form_templates.starter_key   which starter checklist a location form was made from
--
-- Modules (keys seeded in 20261111000200; defaults staff / manager / admin):
--   daily_log   (edit / admin / admin)  view: read the log at the location and mark handoffs read;
--                                       edit: also write entries; admin: also manage categories
--                                       (organization scope) and get every handoff notification
--   headcounts  (edit / admin / admin)  view: read counts; edit: also enter counts; admin: also
--                                       manage counting points; managers on shift get the
--                                       over-capacity alert
--
-- Events (schema_version 1; ids, counts and times only; neither is a workflow trigger):
--   handoff.posted          entry_id, location_id, business_date, anchor_at
--                           at most 20 per location per clock hour
--   headcount.over_capacity headcount_id, location_id, space_id, count, capacity, anchor_at
--                           at most 4 per space per clock hour, and at most 2 per person per hour

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261209000200, every earlier row kept, Phase 4c rows added.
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
    ('starter_apply',   10,   3600)   -- apply_starter_checklists: 10 per hour
$$;

-- At most this many handoff.posted events per location per clock hour.
create function private.max_handoff_posted_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 20 $$;
-- At most this many headcount.over_capacity events per space per clock hour ...
create function private.max_over_capacity_per_space_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 4 $$;
-- ... and per person per clock hour (so one person cannot use up a space's alerts).
create function private.max_over_capacity_per_person_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 2 $$;
-- At most this many daily log categories (active and archived) per organization.
create function private.max_daily_log_categories()
returns integer language sql immutable set search_path = '' as $$ select 50 $$;
-- At most this many active counting points per location.
create function private.max_headcount_points_per_location()
returns integer language sql immutable set search_path = '' as $$ select 100 $$;
-- The starter checklists apply_starter_checklists knows.
create function private.starter_checklist_keys()
returns text[] language sql immutable set search_path = ''
as $$ select array['pool_opening', 'pool_closing', 'gym_opening', 'gym_closing', 'fitness_floor_walk', 'building_close'] $$;

-- Times of day to count at a counting point: null, or 1 to 24 distinct times (no nulls).
create function private.valid_count_times(p_times time[])
returns boolean language sql immutable set search_path = ''
as $$
  select p_times is null
      or (cardinality(p_times) between 1 and 24
          and array_position(p_times, null) is null
          and cardinality(p_times) = (select count(distinct t) from unnest(p_times) t))
$$;

revoke all on function
  private.max_handoff_posted_per_hour(),
  private.max_over_capacity_per_space_per_hour(),
  private.max_over_capacity_per_person_per_hour(),
  private.max_daily_log_categories(),
  private.max_headcount_points_per_location(),
  private.starter_checklist_keys(),
  private.valid_count_times(time[])
from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- daily_log_categories --------------------------------------------------------------
create table public.daily_log_categories (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  key text not null check (key ~ '^[a-z][a-z0-9_]{0,62}$'),
  label text not null check (char_length(label) between 1 and 100 and label = btrim(label)),
  sort_order integer not null default 0 check (sort_order between 0 and 100000),
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (organization_id, key)
);
create unique index daily_log_categories_active_label_key on public.daily_log_categories (organization_id, lower(label))
  where archived_at is null;

-- daily_log_entries ---------------------------------------------------------------
create table public.daily_log_entries (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  business_date date not null,          -- the local date at the location when it was written
  space_id uuid,
  author_person_id uuid not null,
  category_id uuid not null,
  body text not null check (char_length(body) between 1 and 2000 and body = btrim(body)),
  is_handoff boolean not null default false,
  corrects_entry_id uuid,               -- an earlier entry of the same location that this one corrects
  client_submission_id uuid not null,   -- the app's id for a retry; unique per author
  events_capped boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (author_person_id, client_submission_id),
  constraint daily_log_entries_not_self check (corrects_entry_id is distinct from id),
  constraint daily_log_entries_capped_handoff check (is_handoff or not events_capped),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (author_person_id, organization_id) references public.people (id, organization_id),
  foreign key (category_id, organization_id) references public.daily_log_categories (id, organization_id),
  foreign key (corrects_entry_id, organization_id, location_id)
    references public.daily_log_entries (id, organization_id, location_id)
);
create index daily_log_entries_location_idx on public.daily_log_entries (organization_id, location_id, business_date);
create index daily_log_entries_handoff_idx on public.daily_log_entries (organization_id, location_id, created_at)
  where is_handoff;
create index daily_log_entries_space_idx on public.daily_log_entries (space_id, organization_id, location_id)
  where space_id is not null;
create index daily_log_entries_author_idx on public.daily_log_entries (author_person_id, organization_id);
create index daily_log_entries_category_idx on public.daily_log_entries (category_id, organization_id);
create index daily_log_entries_corrects_idx on public.daily_log_entries (corrects_entry_id, organization_id, location_id)
  where corrects_entry_id is not null;

-- daily_log_reads -----------------------------------------------------------------
create table public.daily_log_reads (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  entry_id uuid not null,
  person_id uuid not null,
  read_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (entry_id, person_id),
  foreign key (entry_id, organization_id, location_id)
    references public.daily_log_entries (id, organization_id, location_id) on delete cascade,
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (person_id, organization_id) references public.people (id, organization_id)
);
create index daily_log_reads_entry_idx on public.daily_log_reads (entry_id, organization_id, location_id);
create index daily_log_reads_location_idx on public.daily_log_reads (organization_id, location_id);
create index daily_log_reads_person_idx on public.daily_log_reads (person_id, organization_id);

-- headcount_points ------------------------------------------------------------------
create table public.headcount_points (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  space_id uuid not null,
  label text not null check (char_length(label) between 1 and 100 and label = btrim(label)),
  times time[] check (private.valid_count_times(times)),   -- times of day to count (local); null = any time
  archived_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (id, organization_id, location_id, space_id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create unique index headcount_points_active_label_key on public.headcount_points (location_id, lower(label))
  where archived_at is null;
create index headcount_points_location_idx on public.headcount_points (organization_id, location_id);
create index headcount_points_space_idx on public.headcount_points (space_id, organization_id, location_id);
create index headcount_points_created_by_idx on public.headcount_points (created_by_person_id, organization_id)
  where created_by_person_id is not null;

-- headcounts ------------------------------------------------------------------------
create table public.headcounts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  space_id uuid not null,
  point_id uuid,                        -- the counting point (of this space), if any
  counted_at timestamptz not null,      -- when the count was taken (entered by staff)
  count integer not null check (count between 0 and 100000),
  capacity integer check (capacity >= 0),   -- the space's capacity when the count was entered
  over_capacity boolean not null default false,
  entered_by_person_id uuid not null,
  note text check (note is null or (char_length(note) between 1 and 500 and note = btrim(note))),
  client_submission_id uuid not null,   -- the app's id for a retry; unique per person
  events_capped boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (entered_by_person_id, client_submission_id),
  constraint headcounts_over_capacity check (over_capacity = (capacity is not null and count > capacity)),
  constraint headcounts_capped_only_over check (over_capacity or not events_capped),
  constraint headcounts_counted_at_window
    check (counted_at <= created_at + interval '5 minutes' and counted_at >= created_at - interval '7 days'),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (point_id, organization_id, location_id, space_id)
    references public.headcount_points (id, organization_id, location_id, space_id),
  foreign key (entered_by_person_id, organization_id) references public.people (id, organization_id)
);
create index headcounts_location_idx on public.headcounts (organization_id, location_id, counted_at);
create index headcounts_space_idx on public.headcounts (space_id, organization_id, location_id, counted_at);
create index headcounts_point_idx on public.headcounts (point_id, organization_id, location_id, space_id)
  where point_id is not null;
create index headcounts_entered_by_idx on public.headcounts (entered_by_person_id, organization_id);

-- form_templates.starter_key ------------------------------------------------------
-- Which starter checklist a location form was made from (apply_starter_checklists). One per
-- location and key, ever: a second call skips keys already applied, even when that form was
-- renamed or archived since.
alter table public.form_templates add column starter_key text;
alter table public.form_templates add constraint form_templates_starter_key
  check (starter_key is null
         or (starter_key = any (private.starter_checklist_keys()) and location_id is not null and kind = 'checklist'));
create unique index form_templates_starter_key on public.form_templates (location_id, starter_key)
  where starter_key is not null;
drop trigger form_templates_immutable on public.form_templates;
create trigger form_templates_immutable before update on public.form_templates
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'kind',
                                                            'created_by_person_id', 'starter_key');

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
      and c.relname in ('daily_log_categories', 'daily_log_entries', 'daily_log_reads', 'headcount_points', 'headcounts')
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
create trigger daily_log_categories_timestamps before insert or update on public.daily_log_categories
  for each row execute function private.tg_set_timestamps();
create trigger daily_log_categories_immutable before update on public.daily_log_categories
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'key');
create trigger daily_log_entries_timestamps before insert on public.daily_log_entries
  for each row execute function private.tg_set_timestamps();
create trigger daily_log_entries_immutable before update on public.daily_log_entries
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id');
create trigger daily_log_reads_timestamps before insert on public.daily_log_reads
  for each row execute function private.tg_set_timestamps();
create trigger daily_log_reads_immutable before update on public.daily_log_reads
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'entry_id');
create trigger headcount_points_timestamps before insert or update on public.headcount_points
  for each row execute function private.tg_set_timestamps();
create trigger headcount_points_immutable before update on public.headcount_points
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'space_id',
                                                            'created_by_person_id');
create trigger headcounts_timestamps before insert on public.headcounts
  for each row execute function private.tg_set_timestamps();
create trigger headcounts_immutable before update on public.headcounts
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id');

-- Daily log entries, reads and headcounts are written once, inside the RPCs. UPDATE, DELETE and
-- TRUNCATE raise for every role, the owner included; a DELETE passes only as the cascade of
-- deleting the organization (or, for a read, its entry).
create trigger daily_log_entries_append_only before update or delete on public.daily_log_entries
  for each row execute function private.tg_append_only('public.organizations', 'organization_id');
create trigger daily_log_entries_append_only_truncate before truncate on public.daily_log_entries
  for each statement execute function private.tg_append_only();
create trigger daily_log_reads_append_only before update or delete on public.daily_log_reads
  for each row execute function private.tg_append_only('public.daily_log_entries', 'entry_id');
create trigger daily_log_reads_append_only_truncate before truncate on public.daily_log_reads
  for each statement execute function private.tg_append_only();
create trigger headcounts_append_only before update or delete on public.headcounts
  for each row execute function private.tg_append_only('public.organizations', 'organization_id');
create trigger headcounts_append_only_truncate before truncate on public.headcounts
  for each statement execute function private.tg_append_only();

-- A correction points at an EARLIER entry (the FK already keeps it in the same location).
create function private.tg_daily_log_correction()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.corrects_entry_id is not null and not exists (
       select 1 from public.daily_log_entries e
       where e.id = new.corrects_entry_id and e.organization_id = new.organization_id
         and e.location_id = new.location_id and e.created_at <= new.created_at) then
    raise exception 'a correction points at an earlier entry of this location' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;
revoke all on function private.tg_daily_log_correction() from public, anon, authenticated;
-- Named so it runs after daily_log_entries_timestamps (alphabetical), which sets created_at.
create trigger daily_log_entries_validate before insert on public.daily_log_entries
  for each row execute function private.tg_daily_log_correction();

-- Audit. Free text is redacted (bodies and notes); labels are configuration and stay readable.
do $$
begin
  perform private.enable_audit('public.daily_log_categories');
  perform private.enable_audit('public.daily_log_entries', 'id', array['body']);
  perform private.enable_audit('public.daily_log_reads');
  perform private.enable_audit('public.headcount_points');
  perform private.enable_audit('public.headcounts', 'id', array['note']);
end;
$$;

-- ===========================================================================
-- Default categories, for every organization now and every new one
-- ===========================================================================
create function private.seed_daily_log_categories(p_organization_id uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  insert into public.daily_log_categories (organization_id, key, label, sort_order)
  select p_organization_id, v.key, v.label, v.sort_order
  from (values
    ('general',          'General',          10),
    ('facility',         'Facility',         20),
    ('guest',            'Guest',            30),
    ('safety',           'Safety',           40),
    ('staffing',         'Staffing',         50),
    ('maintenance_note', 'Maintenance note', 60)) v (key, label, sort_order)
  on conflict (organization_id, key) do nothing
$$;
revoke all on function private.seed_daily_log_categories(uuid) from public, anon, authenticated;

-- Same as 20261209000100, plus the default daily log categories.
create or replace function private.tg_organization_bootstrap()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.organization_settings (organization_id) values (new.id);
  insert into public.space_kinds (organization_id, key, name, sort_order)
  values (new.id, 'pool', 'Pool', 10),
         (new.id, 'gym', 'Gym', 20),
         (new.id, 'court', 'Court', 30),
         (new.id, 'studio', 'Studio', 40),
         (new.id, 'rink', 'Rink', 50),
         (new.id, 'field', 'Field', 60),
         (new.id, 'room', 'Room', 70),
         (new.id, 'other', 'Other', 100);
  perform private.seed_incident_lookups(new.id);
  perform private.seed_daily_log_categories(new.id);
  return null;
end;
$$;

-- Backfill every organization that exists now (the two mock ones included).
select private.seed_daily_log_categories(o.id) from public.organizations o;

-- ===========================================================================
-- Seeded module defaults (plan): daily_log and headcounts edit / admin / admin
-- (already so since 20261111000200; restated so the plan's levels hold whatever happened since)
-- ===========================================================================
update public.role_default_permissions d set level = v.level::public.permission_level
from public.roles r, (values ('staff', 'daily_log', 'edit'), ('manager', 'daily_log', 'admin'), ('admin', 'daily_log', 'admin'),
                             ('staff', 'headcounts', 'edit'), ('manager', 'headcounts', 'admin'), ('admin', 'headcounts', 'admin'))
                     v (role_key, module_key, level)
where d.role_id = r.id and r.organization_id is null and r.key = v.role_key and d.module_key = v.module_key
  and d.level is distinct from v.level::public.permission_level;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.daily_log_categories enable row level security;
alter table public.daily_log_entries enable row level security;
alter table public.daily_log_reads enable row level security;
alter table public.headcount_points enable row level security;
alter table public.headcounts enable row level security;

-- Categories are configuration (Public class): every member of the organization.
create policy daily_log_categories_select on public.daily_log_categories for select to authenticated
  using (organization_id in (select public.auth_org_ids()));
create policy daily_log_entries_select on public.daily_log_entries for select to authenticated
  using (public.has_permission(organization_id, location_id, 'daily_log', 'view'));
-- Your own reads (daily_log >= view at the location); a daily_log admin there reads everyone's.
create policy daily_log_reads_select on public.daily_log_reads for select to authenticated
  using (public.has_permission(organization_id, location_id, 'daily_log', 'admin')
         or (person_id in (select private.my_person_ids())
             and public.has_permission(organization_id, location_id, 'daily_log', 'view')));
create policy headcount_points_select on public.headcount_points for select to authenticated
  using (public.has_permission(organization_id, location_id, 'headcounts', 'view'));
create policy headcounts_select on public.headcounts for select to authenticated
  using (public.has_permission(organization_id, location_id, 'headcounts', 'view'));

revoke all on table public.daily_log_categories, public.daily_log_entries, public.daily_log_reads,
  public.headcount_points, public.headcounts
from public, anon, authenticated, service_role;
-- Reads only, for signed-in people. service_role reads none of these tables; the worker calls the
-- SECURITY DEFINER worker functions below. Every write is an RPC.
grant select on table public.daily_log_categories, public.daily_log_entries, public.daily_log_reads,
  public.headcount_points, public.headcounts
to authenticated;

-- ===========================================================================
-- Daily log categories: daily_log admin at organization scope
-- ===========================================================================

-- Create (p_category_id null) or rename / move a category. A new category gets a key made from
-- its label (unique per organization) and, without p_sort_order, goes last. At most 50 per
-- organization (archived ones count). The key never changes.
create function public.save_daily_log_category(
  p_organization_id uuid, p_label text, p_sort_order integer default null, p_category_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_c public.daily_log_categories%rowtype;
  v_base text;
  v_key text;
  v_n integer;
  v_sort integer;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_category_id is not null then
    select * into v_c from public.daily_log_categories c where c.id = p_category_id;
    if not found or v_c.organization_id is distinct from p_organization_id
       or public.has_permission(v_c.organization_id, null, 'daily_log', 'admin') is not true then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  elsif p_organization_id is null
        or public.has_permission(p_organization_id, null, 'daily_log', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('daily_log_config');
  if p_label is null or char_length(btrim(p_label)) not between 1 and 100 then
    raise exception 'a label needs 1 to 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_sort_order is not null and p_sort_order not between 0 and 100000 then
    raise exception 'invalid order' using errcode = 'invalid_parameter_value';
  end if;
  if p_category_id is not null then
    select * into v_c from public.daily_log_categories c where c.id = p_category_id for update;
    if v_c.archived_at is not null then
      raise exception 'this category is archived' using errcode = 'invalid_parameter_value';
    end if;
    begin
      update public.daily_log_categories c
      set label = btrim(p_label), sort_order = coalesce(p_sort_order, c.sort_order)
      where c.id = v_c.id and (c.label, c.sort_order) is distinct from (btrim(p_label), coalesce(p_sort_order, c.sort_order));
    exception when unique_violation then
      raise exception 'a category with that label already exists' using errcode = 'invalid_parameter_value';
    end;
    return v_c.id;
  end if;
  -- One writer per organization at a time: the count and the key stay right.
  perform pg_advisory_xact_lock(hashtextextended('daily_log:categories:' || p_organization_id::text, 0));
  select count(*), coalesce(max(c.sort_order), 0) into v_n, v_sort from public.daily_log_categories c
  where c.organization_id = p_organization_id;
  if v_n >= private.max_daily_log_categories() then
    raise exception 'at most 50 categories' using errcode = 'check_violation', detail = 'too_many_categories';
  end if;
  v_base := left(btrim(regexp_replace(lower(btrim(p_label)), '[^a-z0-9]+', '_', 'g'), '_'), 50);
  if v_base !~ '^[a-z]' then
    v_base := left('c_' || v_base, 50);
  end if;
  v_base := rtrim(v_base, '_');
  v_key := v_base;
  -- At most 50 rows exist, so one of the first 51 keys is free.
  for i in 2 .. 52 loop
    exit when not exists (select 1 from public.daily_log_categories c
                          where c.organization_id = p_organization_id and c.key = v_key);
    v_key := v_base || '_' || i;
  end loop;
  begin
    insert into public.daily_log_categories (organization_id, key, label, sort_order)
    values (p_organization_id, v_key, btrim(p_label), coalesce(p_sort_order, least(v_sort + 10, 100000)))
    returning * into v_c;
  exception when unique_violation then
    raise exception 'a category with that label already exists' using errcode = 'invalid_parameter_value';
  end;
  return v_c.id;
end;
$$;

-- Archive (or restore) a category. Entries keep the category they were written with. The last
-- active category cannot be archived (an entry needs one).
create function public.archive_daily_log_category(p_category_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_c public.daily_log_categories%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_c from public.daily_log_categories c where c.id = p_category_id;
  if not found or public.has_permission(v_c.organization_id, null, 'daily_log', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('daily_log_config');
  perform pg_advisory_xact_lock(hashtextextended('daily_log:categories:' || v_c.organization_id::text, 0));
  select * into v_c from public.daily_log_categories c where c.id = p_category_id for update;
  if coalesce(p_archived, true) and v_c.archived_at is null
     and not exists (select 1 from public.daily_log_categories c
                     where c.organization_id = v_c.organization_id and c.archived_at is null and c.id <> v_c.id) then
    raise exception 'keep at least one category' using errcode = 'invalid_parameter_value';
  end if;
  begin
    update public.daily_log_categories c
    set archived_at = case when coalesce(p_archived, true) then coalesce(c.archived_at, now()) end
    where c.id = v_c.id;
  exception when unique_violation then
    raise exception 'a category with that label already exists' using errcode = 'invalid_parameter_value';
  end;
end;
$$;

-- ===========================================================================
-- Daily log entries and handoffs
-- ===========================================================================

-- The row an earlier submission by p_person with p_client_submission_id made, when it was for the
-- same location. Null when there is none. Raises when the id was used for another location.
create function private.daily_log_submission_replay(p_person_id uuid, p_client_submission_id uuid, p_location_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.daily_log_entries%rowtype;
begin
  if p_person_id is null or p_client_submission_id is null then
    return null;
  end if;
  select * into v_prev from public.daily_log_entries e
  where e.author_person_id = p_person_id and e.client_submission_id = p_client_submission_id;
  if not found then
    return null;
  end if;
  if v_prev.location_id = p_location_id then
    return v_prev.id;
  end if;
  raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
end;
$$;
revoke all on function private.daily_log_submission_replay(uuid, uuid, uuid) from public, anon, authenticated;

-- Write a daily log entry at a location. daily_log >= edit there. business_date is the local date
-- at the location now. p_is_handoff: a note for the next shift (emits handoff.posted, at most 20
-- per location per clock hour; over that the entry saves with events_capped). p_corrects_entry_id:
-- an earlier entry of the same location that this one corrects (the original stays).
-- p_client_submission_id: required; the same person sending it again for the same location gets
-- the first entry's id back (no second entry, no second event).
create function public.post_daily_log_entry(
  p_location_id uuid, p_category_id uuid, p_body text, p_client_submission_id uuid,
  p_space_id uuid default null, p_is_handoff boolean default false, p_corrects_entry_id uuid default null)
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
  v_body text := btrim(p_body);
  v_handoff boolean := coalesce(p_is_handoff, false);
  v_emit boolean := false;
  v_e public.daily_log_entries%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'daily_log', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'an entry needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  v_prev := private.daily_log_submission_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('daily_log_post');
  if v_handoff then
    perform private.enforce_write_limit('handoff_post');
  end if;

  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_category_id is null then
    raise exception 'choose a category' using errcode = 'invalid_parameter_value';
  end if;
  if not exists (select 1 from public.daily_log_categories c
                 where c.id = p_category_id and c.organization_id = v_l.organization_id and c.archived_at is null) then
    raise exception 'unknown category' using errcode = 'invalid_parameter_value';
  end if;
  if v_body is null or char_length(v_body) not between 1 and 2000 then
    raise exception 'an entry needs 1 to 2000 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is not null and not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_corrects_entry_id is not null and not exists (
       select 1 from public.daily_log_entries e
       where e.id = p_corrects_entry_id and e.organization_id = v_l.organization_id and e.location_id = v_l.id) then
    raise exception 'unknown entry at this location' using errcode = 'invalid_parameter_value';
  end if;

  begin
    if v_handoff then
      -- The location's hourly handoff cap, counted in the same block as the write so a failed
      -- write rolls it back. Over the cap the entry still saves, without the event.
      v_emit := public.consume_rate_limit('daily_log.handoff_posted', v_l.organization_id::text || ':' || v_l.id::text,
                                          private.max_handoff_posted_per_hour(), 3600);
    end if;
    insert into public.daily_log_entries (organization_id, location_id, business_date, space_id, author_person_id,
                                          category_id, body, is_handoff, corrects_entry_id, client_submission_id,
                                          events_capped)
    values (v_l.organization_id, v_l.id, (now() at time zone v_l.timezone)::date, p_space_id, v_me,
            p_category_id, v_body, v_handoff, p_corrects_entry_id, p_client_submission_id,
            v_handoff and not v_emit)
    returning * into v_e;
  exception when unique_violation then
    -- A concurrent retry with the same submission id won.
    v_prev := private.daily_log_submission_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  if v_emit then
    perform private.emit_event(
      v_e.organization_id, v_e.location_id, 'handoff.posted', 'daily_log_entries', v_e.id,
      jsonb_build_object('entry_id', v_e.id, 'location_id', v_e.location_id,
                         'business_date', to_char(v_e.business_date, 'YYYY-MM-DD'), 'anchor_at', v_e.created_at));
  end if;
  return v_e.id;
end;
$$;

-- Mark a handoff read by the caller. daily_log >= view at its location. Once per person: a
-- second call returns the same id and writes nothing (and uses no write limit). No event.
create function public.mark_handoff_read(p_entry_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_e public.daily_log_entries%rowtype;
  v_me uuid;
  v_id uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_e from public.daily_log_entries e where e.id = p_entry_id;
  if not found or public.has_permission(v_e.organization_id, v_e.location_id, 'daily_log', 'view') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_e.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not v_e.is_handoff then
    raise exception 'that entry is not a handoff' using errcode = 'invalid_parameter_value';
  end if;
  select r.id into v_id from public.daily_log_reads r where r.entry_id = v_e.id and r.person_id = v_me;
  if v_id is not null then
    return v_id;
  end if;
  perform private.enforce_write_limit('handoff_read');
  insert into public.daily_log_reads (organization_id, location_id, entry_id, person_id)
  values (v_e.organization_id, v_e.location_id, v_e.id, v_me)
  on conflict (entry_id, person_id) do nothing
  returning id into v_id;
  if v_id is null then
    select r.id into v_id from public.daily_log_reads r where r.entry_id = v_e.id and r.person_id = v_me;
  end if;
  return v_id;
end;
$$;

-- ===========================================================================
-- Counting points: headcounts admin at the location
-- ===========================================================================

-- Create (p_point_id null) or change a counting point of a space. The space never changes. At
-- most 100 active points per location (counted under a per-location lock).
create function public.save_headcount_point(
  p_location_id uuid, p_space_id uuid, p_label text, p_times time[] default null, p_point_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_p public.headcount_points%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'headcounts', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_point_id is not null then
    select * into v_p from public.headcount_points p where p.id = p_point_id;
    -- A point of another location (or organization) is refused like an unknown id.
    if not found or v_p.organization_id <> v_l.organization_id or v_p.location_id <> v_l.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('headcount_config');
  if p_label is null or char_length(btrim(p_label)) not between 1 and 100 then
    raise exception 'a label needs 1 to 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  if not private.valid_count_times(p_times) then
    raise exception 'times are 1 to 24 different times of day' using errcode = 'invalid_parameter_value';
  end if;
  if p_point_id is not null then
    if p_space_id is distinct from v_p.space_id then
      raise exception 'the space of a counting point cannot change' using errcode = 'invalid_parameter_value';
    end if;
    select * into v_p from public.headcount_points p where p.id = p_point_id for update;
    if v_p.archived_at is not null then
      raise exception 'this counting point is archived' using errcode = 'invalid_parameter_value';
    end if;
    begin
      update public.headcount_points p
      set label = btrim(p_label), times = p_times
      where p.id = v_p.id and (p.label, p.times) is distinct from (btrim(p_label), p_times);
    exception when unique_violation then
      raise exception 'a counting point with that label already exists' using errcode = 'invalid_parameter_value';
    end;
    return v_p.id;
  end if;
  if p_space_id is null or not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('headcounts:points:' || v_l.id::text, 0));
  if (select count(*) from public.headcount_points p where p.location_id = v_l.id and p.archived_at is null)
     >= private.max_headcount_points_per_location() then
    raise exception 'a location holds at most 100 counting points' using errcode = 'check_violation',
      detail = 'too_many_points';
  end if;
  begin
    insert into public.headcount_points (organization_id, location_id, space_id, label, times, created_by_person_id)
    values (v_l.organization_id, v_l.id, p_space_id, btrim(p_label), p_times, public.current_person_id(v_l.organization_id))
    returning * into v_p;
  exception when unique_violation then
    raise exception 'a counting point with that label already exists' using errcode = 'invalid_parameter_value';
  end;
  return v_p.id;
end;
$$;

-- Archive (or restore) a counting point. Counts keep the point they were entered on. A restore
-- counts against the 100 active points.
create function public.archive_headcount_point(p_point_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p public.headcount_points%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.headcount_points p where p.id = p_point_id;
  if not found or public.has_permission(v_p.organization_id, v_p.location_id, 'headcounts', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('headcount_config');
  perform pg_advisory_xact_lock(hashtextextended('headcounts:points:' || v_p.location_id::text, 0));
  select * into v_p from public.headcount_points p where p.id = p_point_id for update;
  if not coalesce(p_archived, true) and v_p.archived_at is not null
     and (select count(*) from public.headcount_points p where p.location_id = v_p.location_id and p.archived_at is null)
         >= private.max_headcount_points_per_location() then
    raise exception 'a location holds at most 100 counting points' using errcode = 'check_violation',
      detail = 'too_many_points';
  end if;
  begin
    update public.headcount_points p
    set archived_at = case when coalesce(p_archived, true) then coalesce(p.archived_at, now()) end
    where p.id = v_p.id;
  exception when unique_violation then
    raise exception 'a counting point with that label already exists' using errcode = 'invalid_parameter_value';
  end;
end;
$$;

-- ===========================================================================
-- Headcounts
-- ===========================================================================

create function private.headcount_submission_replay(p_person_id uuid, p_client_submission_id uuid, p_location_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.headcounts%rowtype;
begin
  if p_person_id is null or p_client_submission_id is null then
    return null;
  end if;
  select * into v_prev from public.headcounts h
  where h.entered_by_person_id = p_person_id and h.client_submission_id = p_client_submission_id;
  if not found then
    return null;
  end if;
  if v_prev.location_id = p_location_id then
    return v_prev.id;
  end if;
  raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
end;
$$;
revoke all on function private.headcount_submission_replay(uuid, uuid, uuid) from public, anon, authenticated;

-- Enter a headcount for a space. headcounts >= edit at the location. p_counted_at: when it was
-- counted (default now; at most 5 minutes ahead, at most 7 days back). p_point_id: a counting
-- point of that space (optional). p_note: up to 500 characters. When the space has a capacity and
-- the count is above it, emits headcount.over_capacity (at most 2 per person per hour and 4 per
-- space per hour; over that the count saves with events_capped). Same retry rule as the daily log.
create function public.record_headcount(
  p_location_id uuid, p_space_id uuid, p_count integer, p_client_submission_id uuid,
  p_counted_at timestamptz default null, p_point_id uuid default null, p_note text default null)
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
  v_capacity integer;
  v_counted timestamptz := coalesce(p_counted_at, now());
  v_note text := nullif(btrim(p_note), '');
  v_over boolean;
  v_emit boolean := false;
  v_h public.headcounts%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'headcounts', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a count needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  v_prev := private.headcount_submission_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('headcount_record');

  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  select s.capacity into v_capacity from public.spaces s
  where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.archived_at is null;
  if not found then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_count is null or p_count not between 0 and 100000 then
    raise exception 'a count is a whole number from 0 to 100000' using errcode = 'invalid_parameter_value';
  end if;
  if not isfinite(v_counted) then
    raise exception 'invalid time' using errcode = 'invalid_parameter_value';
  end if;
  if v_counted > now() + interval '5 minutes' then
    raise exception 'the count time is in the future' using errcode = 'invalid_parameter_value';
  end if;
  if v_counted < now() - interval '7 days' then
    raise exception 'the count time is more than 7 days ago' using errcode = 'invalid_parameter_value';
  end if;
  if p_point_id is not null then
    if not exists (select 1 from public.headcount_points p
                   where p.id = p_point_id and p.organization_id = v_l.organization_id and p.location_id = v_l.id
                     and p.archived_at is null) then
      raise exception 'unknown counting point at this location' using errcode = 'invalid_parameter_value';
    end if;
    if not exists (select 1 from public.headcount_points p where p.id = p_point_id and p.space_id = p_space_id) then
      raise exception 'that counting point belongs to another space' using errcode = 'invalid_parameter_value';
    end if;
  end if;
  if v_note is not null and char_length(v_note) > 500 then
    raise exception 'a note can have at most 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  v_over := v_capacity is not null and p_count > v_capacity;

  begin
    if v_over then
      -- Per person first, then per space, both counted with the write (a failed write rolls them back).
      v_emit := public.consume_rate_limit('headcounts.over_capacity_person', v_me::text,
                                          private.max_over_capacity_per_person_per_hour(), 3600)
                and public.consume_rate_limit('headcounts.over_capacity', p_space_id::text,
                                              private.max_over_capacity_per_space_per_hour(), 3600);
    end if;
    insert into public.headcounts (organization_id, location_id, space_id, point_id, counted_at, count, capacity,
                                   over_capacity, entered_by_person_id, note, client_submission_id, events_capped)
    values (v_l.organization_id, v_l.id, p_space_id, p_point_id, v_counted, p_count, v_capacity,
            v_over, v_me, v_note, p_client_submission_id, v_over and not v_emit)
    returning * into v_h;
  exception when unique_violation then
    v_prev := private.headcount_submission_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  if v_emit then
    perform private.emit_event(
      v_h.organization_id, v_h.location_id, 'headcount.over_capacity', 'headcounts', v_h.id,
      jsonb_build_object('headcount_id', v_h.id, 'location_id', v_h.location_id, 'space_id', v_h.space_id,
                         'count', v_h.count, 'capacity', v_h.capacity, 'anchor_at', v_h.counted_at));
  end if;
  return v_h.id;
end;
$$;

-- ===========================================================================
-- Admin home
-- ===========================================================================

-- What needs attention at one location, as one row of counts. Each count is null when the caller
-- lacks the level it needs there (a module turned off at the location counts as lacking it):
--   overdue_tasks             tasks = admin: open / in progress tasks past their due time
--   uncovered_shifts_48h      staff_schedule >= edit: open shifts of published schedules starting
--                             in the next 48 hours
--   missed_checklists_today   checklists = admin: runs marked missed, due today (local date)
--   open_checklists_now       checklists = admin: runs open now (opened, not yet past the late window)
--   incidents_waiting         incidents = admin: incidents still submitted (not reviewed)
--   accidents_waiting         accidents = admin: accidents still submitted
--   pending_time_off          availability_time_off = admin: pending requests of people assigned
--                             at the location, the caller's own excluded
--   pending_swaps_and_claims  shift_swaps = admin: drops waiting, swaps accepted and waiting, claims
--                             waiting, at the location
--   handoffs_unread_by_me     daily_log >= view: handoffs of the last 24 hours by someone else
--                             that the caller has not marked read (null without a person here)
--   over_capacity_today       headcounts >= view: counts above capacity counted today (local date)
-- The caller must reach the location (a member there, or a platform admin); otherwise 42501.
create function public.admin_attention(p_location_id uuid)
returns table (
  overdue_tasks bigint, uncovered_shifts_48h bigint, missed_checklists_today bigint, open_checklists_now bigint,
  incidents_waiting bigint, accidents_waiting bigint, pending_time_off bigint, pending_swaps_and_claims bigint,
  handoffs_unread_by_me bigint, over_capacity_today bigint)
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
         and h.counted_at < v_day_end and h.over_capacity) end;
end;
$$;

-- ===========================================================================
-- Starter checklists
-- ===========================================================================

-- The name of a starter checklist.
create function private.starter_checklist_name(p_key text)
returns text language sql immutable set search_path = ''
as $$
  select case p_key
    when 'pool_opening' then 'Pool opening'
    when 'pool_closing' then 'Pool closing'
    when 'gym_opening' then 'Gym opening'
    when 'gym_closing' then 'Gym closing'
    when 'fitness_floor_walk' then 'Fitness floor walk'
    when 'building_close' then 'Building close'
  end
$$;

-- The fields of a starter checklist (valid for private.validate_form_fields).
create function private.starter_checklist_fields(p_key text)
returns jsonb language sql immutable set search_path = ''
as $$
  select case p_key
    when 'pool_opening' then jsonb_build_array(
      jsonb_build_object('key', 'aed_ready', 'label', 'AED present and green light on', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'rescue_equipment', 'label', 'Rescue tube, backboard and first aid kit in place', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'pool_chemistry', 'label', 'Pool chemistry within range', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'free_chlorine', 'label', 'Free chlorine (ppm)', 'type', 'number', 'min', 0, 'max', 20),
      jsonb_build_object('key', 'ph', 'label', 'pH', 'type', 'number', 'min', 0, 'max', 14),
      jsonb_build_object('key', 'main_drain_visible', 'label', 'Main drain visible from the deck', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'deck_clear', 'label', 'Deck clear and dry', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'emergency_exits', 'label', 'Emergency exits clear', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'emergency_phone', 'label', 'Emergency phone works', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'pool_closing' then jsonb_build_array(
      jsonb_build_object('key', 'guests_out', 'label', 'Everyone out of the water and off the deck', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'pool_chemistry', 'label', 'Pool chemistry within range', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'equipment_stored', 'label', 'Lane lines and toys put away', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'first_aid_restocked', 'label', 'First aid kit restocked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'doors_locked', 'label', 'Doors and gates locked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'lights_off', 'label', 'Pool lights off', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'gym_opening' then jsonb_build_array(
      jsonb_build_object('key', 'aed_ready', 'label', 'AED present and green light on', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'floor_clear', 'label', 'Floor clean and dry', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'equipment_safe', 'label', 'Hoops, nets and equipment safe', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'emergency_exits', 'label', 'Emergency exits clear', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'lights_hvac_on', 'label', 'Lights and HVAC on', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'gym_closing' then jsonb_build_array(
      jsonb_build_object('key', 'guests_out', 'label', 'Everyone out of the gym', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'equipment_stored', 'label', 'Equipment put away', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'floor_clear', 'label', 'Floor clear, no spills', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'lights_hvac_off', 'label', 'Lights and HVAC off', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'doors_locked', 'label', 'Doors locked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'fitness_floor_walk' then jsonb_build_array(
      jsonb_build_object('key', 'machines_working', 'label', 'Machines working, broken ones signed out of order', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'cleaning_supplies', 'label', 'Wipes and spray stocked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'walkways_clear', 'label', 'Walkways clear, weights racked', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'aed_ready', 'label', 'AED present and green light on', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'emergency_exits', 'label', 'Emergency exits clear', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
    when 'building_close' then jsonb_build_array(
      jsonb_build_object('key', 'building_empty', 'label', 'Building empty: rooms, locker rooms, restrooms', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'emergency_exits', 'label', 'Emergency exits clear', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'lights_hvac_off', 'label', 'Lights and HVAC off', 'type', 'pass_fail', 'required', true),
      jsonb_build_object('key', 'doors_locked', 'label', 'All doors locked', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'alarm_set', 'label', 'Alarm set', 'type', 'pass_fail', 'required', true, 'fail_creates_task', true),
      jsonb_build_object('key', 'notes', 'label', 'Notes', 'type', 'long_text'))
  end
$$;
revoke all on function private.starter_checklist_name(text), private.starter_checklist_fields(text)
from public, anon, authenticated;

-- Add starter checklists to a location: for each key, a checklist form at the location with a
-- DRAFT version holding the starter fields (an admin reviews and publishes it). forms = admin at
-- the location. p_keys: 1 to 6 distinct keys of private.starter_checklist_keys(). Idempotent per
-- (location, key): a key already applied there is skipped (even if that form was renamed or
-- archived since). When the name is taken by another active form, " (starter)" is added, then a
-- number. Returns the ids of the forms created by this call (empty when all were applied before).
create function public.apply_starter_checklists(p_location_id uuid, p_keys text[])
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
  v_t public.form_templates%rowtype;
  v_ids uuid[] := '{}';
  v_try integer;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'forms', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('starter_apply');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_keys is null or cardinality(p_keys) not between 1 and cardinality(private.starter_checklist_keys())
     or array_position(p_keys, null) is not null
     or not (p_keys <@ private.starter_checklist_keys())
     or cardinality(p_keys) <> (select count(distinct k) from unnest(p_keys) k) then
    raise exception 'choose starter checklists from the list' using errcode = 'invalid_parameter_value';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  -- One caller per location at a time, so "already applied" and the names stay right.
  perform pg_advisory_xact_lock(hashtextextended('forms:starters:' || v_l.id::text, 0));
  -- At most 6 keys (checked above), each with at most 10 name tries.
  foreach v_key in array (select array_agg(k order by k) from unnest(p_keys) k) loop
    continue when exists (select 1 from public.form_templates t where t.location_id = v_l.id and t.starter_key = v_key);
    v_t := null;
    for v_try in 0 .. 9 loop
      v_name := private.starter_checklist_name(v_key)
                || case when v_try = 0 then '' when v_try = 1 then ' (starter)' else ' (starter ' || v_try || ')' end;
      continue when exists (select 1 from public.form_templates t
                            where t.organization_id = v_l.organization_id and t.location_id = v_l.id
                              and t.kind = 'checklist' and lower(t.name) = lower(v_name) and t.archived_at is null);
      insert into public.form_templates (organization_id, location_id, kind, name, created_by_person_id, starter_key)
      values (v_l.organization_id, v_l.id, 'checklist', v_name, v_me, v_key)
      returning * into v_t;
      exit;
    end loop;
    if v_t.id is null then
      raise exception 'a form with that name already exists' using errcode = 'invalid_parameter_value';
    end if;
    insert into public.form_template_versions (organization_id, template_id, version, fields, created_by_person_id)
    values (v_l.organization_id, v_t.id, 1, private.starter_checklist_fields(v_key), v_me);
    v_ids := v_ids || v_t.id;
  end loop;
  return v_ids;
end;
$$;

revoke all on function
  public.save_daily_log_category(uuid, text, integer, uuid),
  public.archive_daily_log_category(uuid, boolean),
  public.post_daily_log_entry(uuid, uuid, text, uuid, uuid, boolean, uuid),
  public.mark_handoff_read(uuid),
  public.save_headcount_point(uuid, uuid, text, time[], uuid),
  public.archive_headcount_point(uuid, boolean),
  public.record_headcount(uuid, uuid, integer, uuid, timestamptz, uuid, text),
  public.admin_attention(uuid),
  public.apply_starter_checklists(uuid, text[])
from public, anon, authenticated;
grant execute on function
  public.save_daily_log_category(uuid, text, integer, uuid),
  public.archive_daily_log_category(uuid, boolean),
  public.post_daily_log_entry(uuid, uuid, text, uuid, uuid, boolean, uuid),
  public.mark_handoff_read(uuid),
  public.save_headcount_point(uuid, uuid, text, time[], uuid),
  public.archive_headcount_point(uuid, boolean),
  public.record_headcount(uuid, uuid, integer, uuid, timestamptz, uuid, text),
  public.admin_attention(uuid),
  public.apply_starter_checklists(uuid, text[])
to authenticated, service_role;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a sub)
-- ===========================================================================

-- Who to tell about a handoff.posted event (one row per person; active, non-archived members of
-- the event's organization; the author excluded; each with daily_log >= view at the location, so
-- a module turned off there tells nobody):
--   next_shift       people with a scheduled shift of a published schedule at the location that
--                    starts between now and now + 12 hours
--   daily_log_admin  daily_log admins at the location (when not already on the list above)
create function public.worker_handoff_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_e public.daily_log_entries%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.type <> 'handoff.posted'
     or v_ev.payload ->> 'entry_id' !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return;
  end if;
  select * into v_e from public.daily_log_entries e
  where e.id = (v_ev.payload ->> 'entry_id')::uuid and e.organization_id = v_ev.organization_id and e.is_handoff;
  if not found then
    return;
  end if;
  return query
  with on_shift as (
    select distinct s.assigned_person_id as pid
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    where s.organization_id = v_e.organization_id and s.location_id = v_e.location_id
      and s.status = 'scheduled' and sc.status = 'published' and s.assigned_person_id is not null
      and s.starts_at >= now() and s.starts_at <= now() + interval '12 hours'),
  candidates as (
    select o.pid, 'next_shift'::text as why, 1 as rank from on_shift o
    union all
    select x, 'daily_log_admin', 2
    from private.staffing_location_people(v_e.organization_id, v_e.location_id, 'daily_log', 'admin') x)
  select distinct on (c.pid) c.pid, c.why
  from candidates c
  join public.people p on p.id = c.pid and p.organization_id = v_e.organization_id and p.archived_at is null
  where c.pid <> v_e.author_person_id
    and private.person_is_active_member(v_e.organization_id, c.pid)
    and coalesce(private.person_effective_level(v_e.organization_id, c.pid, v_e.location_id, 'daily_log') >= 'view', false)
  order by c.pid, c.rank;
end;
$$;

-- Who to tell about a headcount.over_capacity event (one row per person; active, non-archived
-- members; the person who entered the count excluded):
--   manager_on_shift  people on a scheduled shift of a published schedule at the location right
--                     now with headcounts = admin there
--   headcounts_admin  when nobody is: headcounts admins at the location
create function public.worker_over_capacity_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_h public.headcounts%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.type <> 'headcount.over_capacity'
     or v_ev.payload ->> 'headcount_id' !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return;
  end if;
  select * into v_h from public.headcounts h
  where h.id = (v_ev.payload ->> 'headcount_id')::uuid and h.organization_id = v_ev.organization_id;
  if not found then
    return;
  end if;
  return query
  select distinct s.assigned_person_id, 'manager_on_shift'::text
  from public.shifts s
  join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
  join public.people p on p.id = s.assigned_person_id and p.organization_id = s.organization_id and p.archived_at is null
  where s.organization_id = v_h.organization_id and s.location_id = v_h.location_id
    and s.status = 'scheduled' and sc.status = 'published'
    and s.starts_at <= now() and s.ends_at > now()
    and s.assigned_person_id <> v_h.entered_by_person_id
    and private.person_is_active_member(v_h.organization_id, s.assigned_person_id)
    and coalesce(private.person_effective_level(v_h.organization_id, s.assigned_person_id, v_h.location_id, 'headcounts')
                 = 'admin', false);
  if found then
    return;
  end if;
  return query
  select x, 'headcounts_admin'::text
  from private.staffing_location_people(v_h.organization_id, v_h.location_id, 'headcounts', 'admin') x
  join public.people p on p.id = x and p.organization_id = v_h.organization_id and p.archived_at is null
  where x <> v_h.entered_by_person_id
  order by x;
end;
$$;

revoke all on function
  public.worker_handoff_recipients(uuid),
  public.worker_over_capacity_recipients(uuid)
from public, anon, authenticated;
grant execute on function
  public.worker_handoff_recipients(uuid),
  public.worker_over_capacity_recipients(uuid)
to service_role;
