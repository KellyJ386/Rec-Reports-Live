-- Phase 4 slice 4b: incidents and accidents (modules 17 and 18; docs/plans/phase-4.md).
--
--   incident_lookups            per-organization choices: incident types, severity levels, activities
--   incidents                   one report: kind incident or accident; the facts never change after submit
--   incident_parties            witnesses and other people involved (never the injured person of an accident)
--   incident_sensitive_details  exactly one per accident (none for an incident): injury and medical details.
--                               RESTRICTED: readable only by an accidents admin at the location (and platform
--                               admins). The reporter cannot read it back. Every detail column is redacted in
--                               the audit log. Never in an event, a notification or an error message.
--   incident_history            append-only status changes, reviews and follow-up notes
--
-- Modules (keys seeded in 20261111000200; defaults staff / manager / admin):
--   incidents  (edit / admin / admin)
--     edit   report an incident at the location; read your own reports (and their status history)
--     admin  read every incident at the location; review, resolve, archive, add notes
--   accidents  (edit / view / admin; was none / none / admin)
--     edit   report an accident at the location; read your own report (the facts you typed, never the
--            injury details, which only an accidents admin reads)
--     view   see that an accident happened (time, place, status) through accident_summaries(); nothing else
--     admin  everything at the location: reports, injury details, review, notes
--   Choices (incident_lookups) are managed by an incidents admin at organization scope.
--
-- Writes: no tenant and no service_role has INSERT / UPDATE / DELETE (or SELECT, for service_role) on
-- any table here; every write is an RPC below. There are no drafts: a report is written once, whole.
-- Corrections are notes in incident_history.
--
-- Events (schema_version 1; ids and times only):
--   incident.submitted, incident.reviewed  workflow triggers (already in private.workflow_trigger_types())
--   accident.submitted, accident.reviewed  NOT workflow triggers (accidents never feed the task engine);
--                                          payload incident_id and location_id only
--   incident.submitted is capped at 60 and accident.submitted at 30 per location per clock hour (the
--   report always saves; incidents.events_capped says an event was withheld).
--
-- Incidents and accidents never create or link to maintenance requests or work orders.

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261208000200, every earlier row kept, Phase 4b rows added.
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
    ('incident_note',   60,   600)    -- add_incident_note: 60 per 10 minutes
$$;

-- At most this many incident.submitted / accident.submitted events per location per clock hour.
create function private.max_incident_submitted_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 60 $$;
create function private.max_accident_submitted_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 30 $$;
-- At most this many witnesses / people involved per report.
create function private.max_incident_parties()
returns integer language sql immutable set search_path = '' as $$ select 20 $$;
-- At most this many choices (active and archived) per organization and kind.
create function private.max_incident_lookups_per_kind()
returns integer language sql immutable set search_path = '' as $$ select 100 $$;

-- Fixed allowlists for the injury details (the app shows plain labels for each code).
create function private.incident_body_parts()
returns text[] language sql immutable set search_path = ''
as $$
  select array['head', 'face', 'eye_left', 'eye_right', 'mouth_teeth', 'neck',
               'shoulder_left', 'shoulder_right', 'arm_left', 'arm_right', 'elbow_left', 'elbow_right',
               'wrist_left', 'wrist_right', 'hand_left', 'hand_right', 'chest', 'abdomen', 'back',
               'hip_left', 'hip_right', 'leg_left', 'leg_right', 'knee_left', 'knee_right',
               'ankle_left', 'ankle_right', 'foot_left', 'foot_right', 'other']
$$;
create function private.incident_injury_types()
returns text[] language sql immutable set search_path = ''
as $$
  select array['cut', 'scrape', 'bruise', 'sprain', 'fracture_suspected', 'head_injury', 'burn',
               'drowning_near_miss', 'allergic_reaction', 'breathing_problem', 'other']
$$;
create function private.incident_treatment_levels()
returns text[] language sql immutable set search_path = ''
as $$ select array['none', 'first_aid', 'referred_to_doctor', 'ems_called', 'hospital'] $$;

-- p_codes is a list of 1 to p_max distinct codes from p_allowed (no nulls).
create function private.valid_code_list(p_codes text[], p_allowed text[], p_max integer)
returns boolean language sql immutable set search_path = ''
as $$
  select p_codes is not null and cardinality(p_codes) between 1 and p_max
     and array_position(p_codes, null) is null
     and p_codes <@ p_allowed
     and cardinality(p_codes) = (select count(distinct c) from unnest(p_codes) c)
$$;

-- The module that governs a report of this kind.
create function private.incident_module(p_kind text)
returns text language sql immutable set search_path = ''
as $$ select case p_kind when 'accident' then 'accidents' when 'incident' then 'incidents' end $$;

revoke all on function
  private.max_incident_submitted_per_hour(),
  private.max_accident_submitted_per_hour(),
  private.max_incident_parties(),
  private.max_incident_lookups_per_kind(),
  private.incident_body_parts(),
  private.incident_injury_types(),
  private.incident_treatment_levels(),
  private.valid_code_list(text[], text[], integer),
  private.incident_module(text)
from public, anon, authenticated;

-- ===========================================================================
-- Input validation (pure; messages name a key or a position, never a value)
-- ===========================================================================

-- Witnesses and people involved: a list of at most 20 objects with
--   role      "witness" | "involved" (required)
--   name      1 to 200 characters (required)
--   phone     up to 40 characters (optional)
--   email     3 to 254 characters with an @ (optional)
--   is_minor  true or false (optional, default false)
-- Nothing else.
create function private.incident_parties_problem(p_parties jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  p jsonb;
  i integer := 0;
begin
  if p_parties is null or jsonb_typeof(p_parties) <> 'array' then
    return 'people must be a list';
  end if;
  if jsonb_array_length(p_parties) > private.max_incident_parties() then
    return 'at most 20 people';
  end if;
  for p in select e.value from jsonb_array_elements(p_parties) e loop
    i := i + 1;
    if jsonb_typeof(p) <> 'object' then
      return format('person %s: not an object', i);
    end if;
    if exists (select 1 from jsonb_object_keys(p) k where k not in ('role', 'name', 'phone', 'email', 'is_minor')) then
      return format('person %s: unknown property', i);
    end if;
    if jsonb_typeof(p -> 'role') is distinct from 'string' or (p ->> 'role') not in ('witness', 'involved') then
      return format('person %s: role is witness or involved', i);
    end if;
    if jsonb_typeof(p -> 'name') is distinct from 'string' or char_length(btrim(p ->> 'name')) not between 1 and 200 then
      return format('person %s: a name needs 1 to 200 characters', i);
    end if;
    if p ? 'phone' and jsonb_typeof(p -> 'phone') <> 'null'
       and (jsonb_typeof(p -> 'phone') <> 'string' or char_length(btrim(p ->> 'phone')) > 40) then
      return format('person %s: a phone number is at most 40 characters', i);
    end if;
    if p ? 'email' and jsonb_typeof(p -> 'email') <> 'null'
       and (jsonb_typeof(p -> 'email') <> 'string'
            or (btrim(p ->> 'email') <> '' and (char_length(btrim(p ->> 'email')) not between 3 and 254
                                                 or btrim(p ->> 'email') !~ '^[^@[:space:]]+@[^@[:space:]]+$'))) then
      return format('person %s: an email address is not valid', i);
    end if;
    if p ? 'is_minor' and jsonb_typeof(p -> 'is_minor') not in ('boolean', 'null') then
      return format('person %s: is_minor is true or false', i);
    end if;
  end loop;
  return null;
end;
$$;

-- The injury details of an accident: an object with
--   injured_name        1 to 200 characters (required)
--   injured_age         a whole number 0 to 120 (optional)
--   is_minor            true or false (required; must agree with injured_age when that is given)
--   guardian_name       1 to 200 characters (required when is_minor)
--   guardian_phone      1 to 40 characters (required when is_minor)
--   body_parts          1 to 30 distinct codes of private.incident_body_parts() (required)
--   injury_types        1 to 11 distinct codes of private.incident_injury_types() (required)
--   treatment_level     a code of private.incident_treatment_levels() (required)
--   ems_called, aed_used, care_refused   true or false (optional, default false; ems_called must be
--                       true when treatment_level is ems_called)
--   description         1 to 4000 characters (required)
--   is_staff_injury     true or false (optional, default false)
--   employee_person_id  a uuid (staff injury only, optional)
--   reported_to_supervisor_at  an ISO timestamp (staff injury only, optional)
--   lost_time           true or false (staff injury only, optional)
-- Nothing else. Messages name the key only.
create function private.accident_details_problem(p jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_age numeric;
  v_codes text[];
  v_ts timestamptz;
  v_staff boolean;
  v_minor boolean;
begin
  if p is null or jsonb_typeof(p) <> 'object' then
    return 'details must be an object';
  end if;
  if octet_length(p::text) > 65536 then
    return 'the details are too large';
  end if;
  if exists (select 1 from jsonb_object_keys(p) k
             where k not in ('injured_name', 'injured_age', 'is_minor', 'guardian_name', 'guardian_phone', 'body_parts',
                             'injury_types', 'treatment_level', 'ems_called', 'aed_used', 'care_refused', 'description',
                             'is_staff_injury', 'employee_person_id', 'reported_to_supervisor_at', 'lost_time')) then
    return 'unknown property';
  end if;
  if jsonb_typeof(p -> 'injured_name') is distinct from 'string' or char_length(btrim(p ->> 'injured_name')) not between 1 and 200 then
    return 'injured_name: 1 to 200 characters';
  end if;
  if p ? 'injured_age' and jsonb_typeof(p -> 'injured_age') <> 'null' then
    if jsonb_typeof(p -> 'injured_age') <> 'number' then
      return 'injured_age: a whole number from 0 to 120';
    end if;
    v_age := (p ->> 'injured_age')::numeric;
    if v_age <> trunc(v_age) or v_age not between 0 and 120 then
      return 'injured_age: a whole number from 0 to 120';
    end if;
  end if;
  if jsonb_typeof(p -> 'is_minor') is distinct from 'boolean' then
    return 'is_minor: true or false';
  end if;
  v_minor := (p ->> 'is_minor')::boolean;
  if v_age is not null and (v_age < 18) <> v_minor then
    return 'is_minor: does not match injured_age';
  end if;
  if p ? 'guardian_name' and jsonb_typeof(p -> 'guardian_name') <> 'null'
     and (jsonb_typeof(p -> 'guardian_name') <> 'string' or char_length(btrim(p ->> 'guardian_name')) not between 1 and 200) then
    return 'guardian_name: 1 to 200 characters';
  end if;
  if p ? 'guardian_phone' and jsonb_typeof(p -> 'guardian_phone') <> 'null'
     and (jsonb_typeof(p -> 'guardian_phone') <> 'string' or char_length(btrim(p ->> 'guardian_phone')) not between 1 and 40) then
    return 'guardian_phone: 1 to 40 characters';
  end if;
  if v_minor and (jsonb_typeof(p -> 'guardian_name') is distinct from 'string'
                  or jsonb_typeof(p -> 'guardian_phone') is distinct from 'string') then
    return 'guardian_name, guardian_phone: required for a minor';
  end if;
  if jsonb_typeof(p -> 'body_parts') is distinct from 'array'
     or exists (select 1 from jsonb_array_elements(p -> 'body_parts') x where jsonb_typeof(x) <> 'string') then
    return 'body_parts: a list of body parts';
  end if;
  select array_agg(x) into v_codes from jsonb_array_elements_text(p -> 'body_parts') x;
  if not private.valid_code_list(v_codes, private.incident_body_parts(), cardinality(private.incident_body_parts())) then
    return 'body_parts: 1 or more distinct body parts from the list';
  end if;
  if jsonb_typeof(p -> 'injury_types') is distinct from 'array'
     or exists (select 1 from jsonb_array_elements(p -> 'injury_types') x where jsonb_typeof(x) <> 'string') then
    return 'injury_types: a list of injury types';
  end if;
  select array_agg(x) into v_codes from jsonb_array_elements_text(p -> 'injury_types') x;
  if not private.valid_code_list(v_codes, private.incident_injury_types(), cardinality(private.incident_injury_types())) then
    return 'injury_types: 1 or more distinct injury types from the list';
  end if;
  if jsonb_typeof(p -> 'treatment_level') is distinct from 'string'
     or not ((p ->> 'treatment_level') = any (private.incident_treatment_levels())) then
    return 'treatment_level: one of the levels';
  end if;
  if (p ? 'ems_called' and jsonb_typeof(p -> 'ems_called') not in ('boolean', 'null'))
     or (p ? 'aed_used' and jsonb_typeof(p -> 'aed_used') not in ('boolean', 'null'))
     or (p ? 'care_refused' and jsonb_typeof(p -> 'care_refused') not in ('boolean', 'null')) then
    return 'ems_called, aed_used, care_refused: true or false';
  end if;
  if (p ->> 'treatment_level') = 'ems_called' and coalesce((p ->> 'ems_called')::boolean, false) is not true then
    return 'ems_called: must be true when EMS was called';
  end if;
  if jsonb_typeof(p -> 'description') is distinct from 'string' or char_length(btrim(p ->> 'description')) not between 1 and 4000 then
    return 'description: 1 to 4000 characters';
  end if;
  if p ? 'is_staff_injury' and jsonb_typeof(p -> 'is_staff_injury') not in ('boolean', 'null') then
    return 'is_staff_injury: true or false';
  end if;
  v_staff := coalesce((p ->> 'is_staff_injury')::boolean, false);
  if not v_staff and ((p ? 'employee_person_id' and jsonb_typeof(p -> 'employee_person_id') <> 'null')
                      or (p ? 'reported_to_supervisor_at' and jsonb_typeof(p -> 'reported_to_supervisor_at') <> 'null')
                      or (p ? 'lost_time' and jsonb_typeof(p -> 'lost_time') <> 'null')) then
    return 'employee_person_id, reported_to_supervisor_at, lost_time: only for a staff injury';
  end if;
  if p ? 'employee_person_id' and jsonb_typeof(p -> 'employee_person_id') <> 'null'
     and (jsonb_typeof(p -> 'employee_person_id') <> 'string'
          or (p ->> 'employee_person_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
    return 'employee_person_id: a person id';
  end if;
  if p ? 'reported_to_supervisor_at' and jsonb_typeof(p -> 'reported_to_supervisor_at') <> 'null' then
    if jsonb_typeof(p -> 'reported_to_supervisor_at') <> 'string'
       or (p ->> 'reported_to_supervisor_at') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}[T ][0-9]{2}:[0-9]{2}' then
      return 'reported_to_supervisor_at: a date and time';
    end if;
    begin
      v_ts := (p ->> 'reported_to_supervisor_at')::timestamptz;
    exception when others then
      return 'reported_to_supervisor_at: a date and time';
    end;
    if not isfinite(v_ts) then
      return 'reported_to_supervisor_at: a date and time';
    end if;
  end if;
  if p ? 'lost_time' and jsonb_typeof(p -> 'lost_time') not in ('boolean', 'null') then
    return 'lost_time: true or false';
  end if;
  return null;
end;
$$;

revoke all on function
  private.incident_parties_problem(jsonb),
  private.accident_details_problem(jsonb)
from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- incident_lookups ------------------------------------------------------------------
create table public.incident_lookups (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  kind text not null check (kind in ('incident_type', 'severity', 'activity')),
  key text not null check (key ~ '^[a-z][a-z0-9_]{0,62}$'),
  label text not null check (char_length(label) between 1 and 100 and label = btrim(label)),
  sort_order integer not null default 0 check (sort_order between 0 and 100000),
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (organization_id, kind, key)
);
create unique index incident_lookups_active_label_key on public.incident_lookups (organization_id, kind, lower(label))
  where archived_at is null;

-- incidents ---------------------------------------------------------------------------
create table public.incidents (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  kind text not null check (kind in ('incident', 'accident')),
  space_id uuid,
  occurred_at timestamptz not null,
  reported_by_person_id uuid not null,
  incident_type_id uuid,                -- incidents only (required there)
  severity_id uuid,                     -- required for an incident, optional for an accident
  activity_id uuid,
  summary text not null check (char_length(btrim(summary)) between 1 and 4000),
  form_template_version_id uuid,        -- an incident form version, with answers
  answers jsonb,
  status text not null default 'submitted' check (status in ('submitted', 'in_review', 'resolved', 'archived')),
  status_changed_at timestamptz,
  status_changed_by_person_id uuid,
  client_submission_id uuid not null,   -- the app's id for a retry; unique per reporter
  events_capped boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (id, organization_id, location_id, kind),
  unique (reported_by_person_id, client_submission_id),
  constraint incidents_form_with_answers check ((form_template_version_id is null) = (answers is null)),
  constraint incidents_answers_object
    check (answers is null or (jsonb_typeof(answers) = 'object' and octet_length(answers::text) <= 262144)),
  constraint incidents_incident_needs_type check (kind = 'accident' or (incident_type_id is not null and severity_id is not null)),
  constraint incidents_accident_has_no_type check (kind = 'incident' or incident_type_id is null),
  constraint incidents_not_future check (occurred_at <= created_at + interval '5 minutes'),
  constraint incidents_status_change check ((status = 'submitted') = (status_changed_at is null)),
  constraint incidents_status_changed_by check (status_changed_at is not null or status_changed_by_person_id is null),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (reported_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (incident_type_id, organization_id) references public.incident_lookups (id, organization_id),
  foreign key (severity_id, organization_id) references public.incident_lookups (id, organization_id),
  foreign key (activity_id, organization_id) references public.incident_lookups (id, organization_id),
  foreign key (form_template_version_id, organization_id) references public.form_template_versions (id, organization_id),
  foreign key (status_changed_by_person_id, organization_id) references public.people (id, organization_id)
);
create index incidents_location_idx on public.incidents (organization_id, location_id, kind, occurred_at);
create index incidents_space_idx on public.incidents (space_id, organization_id, location_id) where space_id is not null;
create index incidents_reporter_idx on public.incidents (reported_by_person_id, organization_id);
create index incidents_type_idx on public.incidents (incident_type_id, organization_id) where incident_type_id is not null;
create index incidents_severity_idx on public.incidents (severity_id, organization_id) where severity_id is not null;
create index incidents_activity_idx on public.incidents (activity_id, organization_id) where activity_id is not null;
create index incidents_form_version_idx on public.incidents (form_template_version_id, organization_id)
  where form_template_version_id is not null;
create index incidents_status_changed_by_idx on public.incidents (status_changed_by_person_id, organization_id)
  where status_changed_by_person_id is not null;

-- incident_parties --------------------------------------------------------------------
create table public.incident_parties (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  incident_id uuid not null,
  position smallint not null check (position between 1 and 20),   -- order of entry
  role text not null check (role in ('witness', 'involved')),
  name text not null check (char_length(name) between 1 and 200 and name = btrim(name)),
  phone text check (phone is null or (char_length(phone) between 1 and 40 and phone = btrim(phone))),
  email text check (email is null or (char_length(email) between 3 and 254 and email = btrim(email))),
  is_minor boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (incident_id, position),
  foreign key (incident_id, organization_id, location_id)
    references public.incidents (id, organization_id, location_id) on delete cascade,
  foreign key (location_id, organization_id) references public.locations (id, organization_id)
);
create index incident_parties_incident_idx on public.incident_parties (incident_id, organization_id, location_id);
create index incident_parties_location_idx on public.incident_parties (organization_id, location_id);

-- incident_sensitive_details ------------------------------------------------------------
-- incident_kind is always 'accident' and is part of the foreign key to incidents
-- (id, organization_id, location_id, kind): an incident of kind 'incident' can never have a row here.
create table public.incident_sensitive_details (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  incident_id uuid not null unique,
  incident_kind text not null default 'accident' check (incident_kind = 'accident'),
  injured_name text not null check (char_length(injured_name) between 1 and 200 and injured_name = btrim(injured_name)),
  injured_age smallint check (injured_age between 0 and 120),
  is_minor boolean not null,
  guardian_name text check (guardian_name is null or char_length(guardian_name) between 1 and 200),
  guardian_phone text check (guardian_phone is null or char_length(guardian_phone) between 1 and 40),
  body_parts text[] not null
    check (private.valid_code_list(body_parts, private.incident_body_parts(), cardinality(private.incident_body_parts()))),
  injury_types text[] not null
    check (private.valid_code_list(injury_types, private.incident_injury_types(), cardinality(private.incident_injury_types()))),
  treatment_level text not null check (treatment_level = any (private.incident_treatment_levels())),
  ems_called boolean not null default false,
  aed_used boolean not null default false,
  care_refused boolean not null default false,
  description text not null check (char_length(btrim(description)) between 1 and 4000),
  is_staff_injury boolean not null default false,
  employee_person_id uuid,              -- workers' comp: the injured employee (staff injury only)
  reported_to_supervisor_at timestamptz,
  lost_time boolean,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint incident_sensitive_details_minor_guardian
    check (not is_minor or (guardian_name is not null and guardian_phone is not null)),
  constraint incident_sensitive_details_age_minor check (injured_age is null or (injured_age < 18) = is_minor),
  constraint incident_sensitive_details_ems check (treatment_level <> 'ems_called' or ems_called),
  constraint incident_sensitive_details_staff_only
    check (is_staff_injury or (employee_person_id is null and reported_to_supervisor_at is null and lost_time is null)),
  foreign key (incident_id, organization_id, location_id, incident_kind)
    references public.incidents (id, organization_id, location_id, kind) on delete cascade,
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (employee_person_id, organization_id) references public.people (id, organization_id)
);
create index incident_sensitive_details_incident_idx
  on public.incident_sensitive_details (incident_id, organization_id, location_id, incident_kind);
create index incident_sensitive_details_location_idx on public.incident_sensitive_details (organization_id, location_id);
create index incident_sensitive_details_employee_idx on public.incident_sensitive_details (employee_person_id, organization_id)
  where employee_person_id is not null;

-- incident_history ------------------------------------------------------------------------
create table public.incident_history (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  incident_id uuid not null,
  kind text not null check (kind in ('status_change', 'review', 'note')),
  actor_person_id uuid,                 -- null = a platform admin without an account here
  from_status text check (from_status in ('submitted', 'in_review', 'resolved', 'archived')),
  to_status text check (to_status in ('submitted', 'in_review', 'resolved', 'archived')),
  body text check (body is null or char_length(btrim(body)) between 1 and 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint incident_history_shape check (
    (kind = 'note' and from_status is null and to_status is null and body is not null)
    or (kind <> 'note' and from_status is not null and to_status is not null and from_status <> to_status)),
  foreign key (incident_id, organization_id, location_id)
    references public.incidents (id, organization_id, location_id) on delete cascade,
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (actor_person_id, organization_id) references public.people (id, organization_id)
);
create index incident_history_incident_idx on public.incident_history (incident_id, organization_id, location_id, created_at);
create index incident_history_location_idx on public.incident_history (organization_id, location_id);
create index incident_history_actor_idx on public.incident_history (actor_person_id, organization_id)
  where actor_person_id is not null;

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
      and c.relname in ('incident_lookups', 'incidents', 'incident_parties', 'incident_sensitive_details',
                        'incident_history')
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
-- Triggers: timestamps, immutable columns, append-only rows, validation, audit
-- ===========================================================================
create trigger incident_lookups_timestamps before insert or update on public.incident_lookups
  for each row execute function private.tg_set_timestamps();
create trigger incident_lookups_immutable before update on public.incident_lookups
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'kind', 'key');
create trigger incidents_timestamps before insert or update on public.incidents
  for each row execute function private.tg_set_timestamps();
-- The reported facts never change: only the status columns do.
create trigger incidents_immutable before update on public.incidents
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'kind', 'space_id', 'occurred_at', 'reported_by_person_id',
    'incident_type_id', 'severity_id', 'activity_id', 'summary', 'form_template_version_id', 'answers',
    'client_submission_id', 'events_capped');
create trigger incident_parties_timestamps before insert on public.incident_parties
  for each row execute function private.tg_set_timestamps();
create trigger incident_sensitive_details_timestamps before insert on public.incident_sensitive_details
  for each row execute function private.tg_set_timestamps();
create trigger incident_history_timestamps before insert on public.incident_history
  for each row execute function private.tg_set_timestamps();
-- immutable-organization_id triggers (catalog guard), on top of append-only below
create trigger incident_parties_immutable before update on public.incident_parties
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'incident_id');
create trigger incident_sensitive_details_immutable before update on public.incident_sensitive_details
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'incident_id');
create trigger incident_history_immutable before update on public.incident_history
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'incident_id');

-- Parties, injury details and history are written once, inside the RPCs. UPDATE, DELETE and
-- TRUNCATE raise for every role, the owner included; a DELETE passes only as the cascade of
-- deleting the report (or its organization).
create trigger incident_parties_append_only before update or delete on public.incident_parties
  for each row execute function private.tg_append_only('public.incidents', 'incident_id');
create trigger incident_parties_append_only_truncate before truncate on public.incident_parties
  for each statement execute function private.tg_append_only();
create trigger incident_sensitive_details_append_only before update or delete on public.incident_sensitive_details
  for each row execute function private.tg_append_only('public.incidents', 'incident_id');
create trigger incident_sensitive_details_append_only_truncate before truncate on public.incident_sensitive_details
  for each statement execute function private.tg_append_only();
create trigger incident_history_append_only before update or delete on public.incident_history
  for each row execute function private.tg_append_only('public.incidents', 'incident_id');
create trigger incident_history_append_only_truncate before truncate on public.incident_history
  for each statement execute function private.tg_append_only();

-- A report's choices must be choices of the right kind in its organization, and its form an
-- incident form of the organization (organization-wide or at the report's location), published.
-- Messages name no row. (The RPCs check the same, plus "not archived", first.)
create function private.tg_incidents_validate()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (new.incident_type_id is not null and not exists (
        select 1 from public.incident_lookups k
        where k.id = new.incident_type_id and k.organization_id = new.organization_id and k.kind = 'incident_type'))
     or (new.severity_id is not null and not exists (
        select 1 from public.incident_lookups k
        where k.id = new.severity_id and k.organization_id = new.organization_id and k.kind = 'severity'))
     or (new.activity_id is not null and not exists (
        select 1 from public.incident_lookups k
        where k.id = new.activity_id and k.organization_id = new.organization_id and k.kind = 'activity')) then
    raise exception 'a choice of the wrong kind' using errcode = 'check_violation';
  end if;
  if new.form_template_version_id is not null and not exists (
       select 1 from public.form_template_versions v
       join public.form_templates t on t.id = v.template_id and t.organization_id = v.organization_id
       where v.id = new.form_template_version_id and v.organization_id = new.organization_id
         and v.status = 'published' and t.kind = 'incident'
         and (t.location_id is null or t.location_id = new.location_id)) then
    raise exception 'not an incident form of this location' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;
-- An accident always has its injury details (checked at commit).
create function private.tg_accident_has_details()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.kind = 'accident' and not exists (
       select 1 from public.incident_sensitive_details d where d.incident_id = new.id) then
    raise exception 'an accident needs its injury details' using errcode = 'check_violation';
  end if;
  return null;
end;
$$;
revoke all on function private.tg_incidents_validate(), private.tg_accident_has_details() from public, anon, authenticated;
create trigger incidents_validate before insert on public.incidents
  for each row execute function private.tg_incidents_validate();
create constraint trigger incidents_accident_details after insert on public.incidents
  deferrable initially deferred
  for each row execute function private.tg_accident_has_details();

-- Audit. Free text and personal details are redacted. Every injury-detail column is redacted
-- (only ids and timestamps stay readable), so the audit log can never be a way to read them.
do $$
begin
  perform private.enable_audit('public.incident_lookups');
  perform private.enable_audit('public.incidents', 'id', array['summary', 'answers']);
  perform private.enable_audit('public.incident_parties', 'id', array['name', 'phone', 'email', 'is_minor']);
  perform private.enable_audit('public.incident_sensitive_details', 'id', array[
    'injured_name', 'injured_age', 'is_minor', 'guardian_name', 'guardian_phone', 'body_parts', 'injury_types',
    'treatment_level', 'ems_called', 'aed_used', 'care_refused', 'description', 'is_staff_injury',
    'employee_person_id', 'reported_to_supervisor_at', 'lost_time']);
  perform private.enable_audit('public.incident_history', 'id', array['body']);
end;
$$;

-- The audit tracker keeps a null as null, so the audit rows of injury details would still show which
-- fields were filled in (a guardian = a minor, an employee = a staff injury). No tenant reads them at
-- all, platform admins included (same mechanism as private messages); service_role still can.
-- Same signature as 20261112000600, every earlier entry kept.
create or replace function private.audit_hidden_tables()
returns text[]
language sql
immutable
set search_path = ''
as $$
  select array['messages', 'message_recipients', 'notifications', 'notification_deliveries',
               'push_subscriptions', 'notification_preferences', 'outbox_event_handlers',
               'incident_sensitive_details']
$$;

-- ===========================================================================
-- Default choices (rec facilities), for every organization now and every new one
-- ===========================================================================
create function private.seed_incident_lookups(p_organization_id uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  insert into public.incident_lookups (organization_id, kind, key, label, sort_order)
  select p_organization_id, v.kind, v.key, v.label, v.sort_order
  from (values
    ('incident_type', 'property_damage',     'Property damage',     10),
    ('incident_type', 'disruptive_behavior', 'Disruptive behavior', 20),
    ('incident_type', 'theft',               'Theft',               30),
    ('incident_type', 'security_concern',    'Security concern',    40),
    ('incident_type', 'facility_problem',    'Facility problem',    50),
    ('incident_type', 'other',               'Other',               100),
    ('severity',      'low',                 'Low',                 10),
    ('severity',      'medium',              'Medium',              20),
    ('severity',      'high',                'High',                30),
    ('severity',      'critical',            'Critical',            40),
    ('activity',      'open_gym',            'Open gym',            10),
    ('activity',      'pickleball',          'Pickleball',          20),
    ('activity',      'lap_swim',            'Lap swim',            30),
    ('activity',      'open_swim',           'Open swim',           40),
    ('activity',      'fitness_class',       'Fitness class',       50),
    ('activity',      'weight_room',         'Weight room',         60),
    ('activity',      'youth_sports',        'Youth sports',        70),
    ('activity',      'camp',                'Camp',                80),
    ('activity',      'rental',              'Rental',              90),
    ('activity',      'other',               'Other',               100)) v (kind, key, label, sort_order)
  on conflict (organization_id, kind, key) do nothing
$$;
revoke all on function private.seed_incident_lookups(uuid) from public, anon, authenticated;

-- Same as 20261111000100, plus the default incident choices.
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
  return null;
end;
$$;

-- Backfill every organization that exists now (the two mock ones included).
select private.seed_incident_lookups(o.id) from public.organizations o;

-- ===========================================================================
-- Seeded module defaults (plan): incidents edit / admin / admin; accidents edit / view / admin
-- ===========================================================================
update public.role_default_permissions d set level = v.level::public.permission_level
from public.roles r, (values ('staff', 'incidents', 'edit'), ('manager', 'incidents', 'admin'), ('admin', 'incidents', 'admin'),
                             ('staff', 'accidents', 'edit'), ('manager', 'accidents', 'view'), ('admin', 'accidents', 'admin'))
                     v (role_key, module_key, level)
where d.role_id = r.id and r.organization_id is null and r.key = v.role_key and d.module_key = v.module_key
  and d.level is distinct from v.level::public.permission_level;

-- ===========================================================================
-- Read helpers (policies)
-- ===========================================================================

-- A report: the module's admin at the location reads every report of that kind there; a person
-- with the module >= edit at the location reads their own reports. (Accidents at view level: only
-- public.accident_summaries.)
create function private.can_read_incident(p_organization_id uuid, p_location_id uuid, p_kind text, p_reporter uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    public.has_permission(p_organization_id, p_location_id, private.incident_module(p_kind), 'admin')
    or (p_reporter in (select private.my_person_ids())
        and public.has_permission(p_organization_id, p_location_id, private.incident_module(p_kind), 'edit')),
    false)
$$;

-- Parties of a report: whoever reads the report.
create function private.can_read_incident_id(p_incident_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((select private.can_read_incident(i.organization_id, i.location_id, i.kind, i.reported_by_person_id)
                   from public.incidents i where i.id = p_incident_id), false)
$$;

-- History of a report: the module's admin reads all of it; the reporter (module >= edit) reads the
-- status changes and reviews (with the reviewer's note) and their own notes, not other people's notes.
create function private.can_read_incident_history(p_incident_id uuid, p_kind text, p_actor_person_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select public.has_permission(i.organization_id, i.location_id, private.incident_module(i.kind), 'admin')
        or (i.reported_by_person_id in (select private.my_person_ids())
            and public.has_permission(i.organization_id, i.location_id, private.incident_module(i.kind), 'edit')
            and (p_kind <> 'note' or p_actor_person_id in (select private.my_person_ids())))
    from public.incidents i where i.id = p_incident_id), false)
$$;

revoke all on function
  private.can_read_incident(uuid, uuid, text, uuid),
  private.can_read_incident_id(uuid),
  private.can_read_incident_history(uuid, text, uuid)
from public, anon, authenticated;
grant execute on function
  private.can_read_incident(uuid, uuid, text, uuid),
  private.can_read_incident_id(uuid),
  private.can_read_incident_history(uuid, text, uuid)
to authenticated;

-- Same signatures and rules as 20261208000100, plus: a published incident form (and the form row)
-- is readable by people who can report at that scope (incidents or accidents >= edit), so the app
-- can show the form to the reporter.
create or replace function private.can_read_form_template(p_organization_id uuid, p_location_id uuid, p_kind text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    case when p_location_id is null then private.has_permission_anywhere(p_organization_id, 'forms', 'view')
         else public.has_permission(p_organization_id, p_location_id, 'forms', 'view') end
    or (p_kind = 'checklist'
        and case when p_location_id is null then private.has_permission_anywhere(p_organization_id, 'checklists', 'view')
                 else public.has_permission(p_organization_id, p_location_id, 'checklists', 'view') end)
    or (p_kind = 'incident'
        and case when p_location_id is null
                 then private.has_permission_anywhere(p_organization_id, 'incidents', 'edit')
                      or private.has_permission_anywhere(p_organization_id, 'accidents', 'edit')
                 else public.has_permission(p_organization_id, p_location_id, 'incidents', 'edit')
                      or public.has_permission(p_organization_id, p_location_id, 'accidents', 'edit') end),
    false)
$$;

create or replace function private.can_read_form_version(p_organization_id uuid, p_template_id uuid, p_status text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select case when t.location_id is null then private.has_permission_anywhere(t.organization_id, 'forms', 'view')
                else public.has_permission(t.organization_id, t.location_id, 'forms', 'view') end
        or (t.kind = 'checklist' and p_status = 'published'
            and case when t.location_id is null then private.has_permission_anywhere(t.organization_id, 'checklists', 'view')
                     else public.has_permission(t.organization_id, t.location_id, 'checklists', 'view') end)
        or (t.kind = 'incident' and p_status = 'published'
            and case when t.location_id is null
                     then private.has_permission_anywhere(t.organization_id, 'incidents', 'edit')
                          or private.has_permission_anywhere(t.organization_id, 'accidents', 'edit')
                     else public.has_permission(t.organization_id, t.location_id, 'incidents', 'edit')
                          or public.has_permission(t.organization_id, t.location_id, 'accidents', 'edit') end)
    from public.form_templates t
    where t.id = p_template_id and t.organization_id = p_organization_id), false)
$$;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.incident_lookups enable row level security;
alter table public.incidents enable row level security;
alter table public.incident_parties enable row level security;
alter table public.incident_sensitive_details enable row level security;
alter table public.incident_history enable row level security;

-- Choices are configuration (Public class): every member of the organization.
create policy incident_lookups_select on public.incident_lookups for select to authenticated
  using (organization_id in (select public.auth_org_ids()));
create policy incidents_select on public.incidents for select to authenticated
  using (private.can_read_incident(organization_id, location_id, kind, reported_by_person_id));
create policy incident_parties_select on public.incident_parties for select to authenticated
  using (private.can_read_incident_id(incident_id));
-- RESTRICTED: accidents admin at the location (platform admins pass has_permission). Nobody else,
-- the reporter included.
create policy incident_sensitive_details_select on public.incident_sensitive_details for select to authenticated
  using (public.has_permission(organization_id, location_id, 'accidents', 'admin'));
create policy incident_history_select on public.incident_history for select to authenticated
  using (private.can_read_incident_history(incident_id, kind, actor_person_id));

revoke all on table public.incident_lookups, public.incidents, public.incident_parties,
  public.incident_sensitive_details, public.incident_history
from public, anon, authenticated, service_role;
-- Reads only, for signed-in people. service_role reads none of these tables; the worker calls the
-- SECURITY DEFINER worker functions below. Every write is an RPC.
grant select on table public.incident_lookups, public.incidents, public.incident_parties,
  public.incident_sensitive_details, public.incident_history
to authenticated;

-- ===========================================================================
-- Choices (incident_lookups): incidents admin at organization scope
-- ===========================================================================

-- Create (p_lookup_id null) or rename / move a choice. A new choice gets a key made from its
-- label (unique per organization and kind) and, without p_sort_order, goes last. At most 100 per
-- organization and kind (archived ones count). Kind and key never change.
create function public.save_incident_lookup(
  p_organization_id uuid, p_kind text, p_label text, p_sort_order integer default null, p_lookup_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k public.incident_lookups%rowtype;
  v_base text;
  v_key text;
  v_n integer;
  v_sort integer;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_lookup_id is not null then
    select * into v_k from public.incident_lookups k where k.id = p_lookup_id;
    if not found or v_k.organization_id is distinct from p_organization_id
       or public.has_permission(v_k.organization_id, null, 'incidents', 'admin') is not true then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  elsif p_organization_id is null
        or public.has_permission(p_organization_id, null, 'incidents', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('incident_config');
  if p_label is null or char_length(btrim(p_label)) not between 1 and 100 then
    raise exception 'a label needs 1 to 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_sort_order is not null and p_sort_order not between 0 and 100000 then
    raise exception 'invalid order' using errcode = 'invalid_parameter_value';
  end if;
  if p_lookup_id is not null then
    if p_kind is not null and p_kind is distinct from v_k.kind then
      raise exception 'the kind of a choice cannot change' using errcode = 'invalid_parameter_value';
    end if;
    select * into v_k from public.incident_lookups k where k.id = p_lookup_id for update;
    if v_k.archived_at is not null then
      raise exception 'this choice is archived' using errcode = 'invalid_parameter_value';
    end if;
    begin
      update public.incident_lookups k
      set label = btrim(p_label), sort_order = coalesce(p_sort_order, k.sort_order)
      where k.id = v_k.id and (k.label, k.sort_order) is distinct from (btrim(p_label), coalesce(p_sort_order, k.sort_order));
    exception when unique_violation then
      raise exception 'a choice with that label already exists' using errcode = 'invalid_parameter_value';
    end;
    return v_k.id;
  end if;
  if p_kind is null or p_kind not in ('incident_type', 'severity', 'activity') then
    raise exception 'invalid kind' using errcode = 'invalid_parameter_value';
  end if;
  -- One writer per organization and kind at a time: the count and the key stay right.
  perform pg_advisory_xact_lock(hashtextextended('incidents:lookups:' || p_organization_id::text || ':' || p_kind, 0));
  select count(*), coalesce(max(k.sort_order), 0) into v_n, v_sort from public.incident_lookups k
  where k.organization_id = p_organization_id and k.kind = p_kind;
  if v_n >= private.max_incident_lookups_per_kind() then
    raise exception 'at most 100 choices of each kind' using errcode = 'check_violation', detail = 'too_many_lookups';
  end if;
  v_base := left(btrim(regexp_replace(lower(btrim(p_label)), '[^a-z0-9]+', '_', 'g'), '_'), 50);
  if v_base !~ '^[a-z]' then
    v_base := left('c_' || v_base, 50);
  end if;
  v_base := rtrim(v_base, '_');
  v_key := v_base;
  -- At most 100 rows exist, so one of the first 101 keys is free.
  for i in 2 .. 102 loop
    exit when not exists (select 1 from public.incident_lookups k
                          where k.organization_id = p_organization_id and k.kind = p_kind and k.key = v_key);
    v_key := v_base || '_' || i;
  end loop;
  begin
    insert into public.incident_lookups (organization_id, kind, key, label, sort_order)
    values (p_organization_id, p_kind, v_key, btrim(p_label), coalesce(p_sort_order, least(v_sort + 10, 100000)))
    returning * into v_k;
  exception when unique_violation then
    raise exception 'a choice with that label already exists' using errcode = 'invalid_parameter_value';
  end;
  return v_k.id;
end;
$$;

-- Put the active choices of one kind in this order (sort_order 10, 20, ...). The list must name
-- every active choice of that kind exactly once.
create function public.reorder_incident_lookups(p_organization_id uuid, p_kind text, p_lookup_ids uuid[])
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_organization_id is null or public.has_permission(p_organization_id, null, 'incidents', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('incident_config');
  if p_kind is null or p_kind not in ('incident_type', 'severity', 'activity') then
    raise exception 'invalid kind' using errcode = 'invalid_parameter_value';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('incidents:lookups:' || p_organization_id::text || ':' || p_kind, 0));
  if p_lookup_ids is null or cardinality(p_lookup_ids) > private.max_incident_lookups_per_kind()
     or array_position(p_lookup_ids, null) is not null
     or cardinality(p_lookup_ids) <> (select count(distinct x) from unnest(p_lookup_ids) x)
     or (select array_agg(x order by x) from unnest(p_lookup_ids) x)
        is distinct from (select array_agg(k.id order by k.id) from public.incident_lookups k
                          where k.organization_id = p_organization_id and k.kind = p_kind and k.archived_at is null) then
    raise exception 'list every active choice once' using errcode = 'invalid_parameter_value';
  end if;
  update public.incident_lookups k set sort_order = (o.n * 10)::integer
  from unnest(p_lookup_ids) with ordinality o (id, n)
  where k.id = o.id and k.organization_id = p_organization_id and k.sort_order <> (o.n * 10)::integer;
end;
$$;

-- Archive (or restore) a choice. Reports keep the choices they were made with. The last active
-- incident type or severity cannot be archived (a report needs one).
create function public.archive_incident_lookup(p_lookup_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_k public.incident_lookups%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_k from public.incident_lookups k where k.id = p_lookup_id;
  if not found or public.has_permission(v_k.organization_id, null, 'incidents', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('incident_config');
  perform pg_advisory_xact_lock(hashtextextended('incidents:lookups:' || v_k.organization_id::text || ':' || v_k.kind, 0));
  select * into v_k from public.incident_lookups k where k.id = p_lookup_id for update;
  if coalesce(p_archived, true) and v_k.archived_at is null and v_k.kind in ('incident_type', 'severity')
     and not exists (select 1 from public.incident_lookups k
                     where k.organization_id = v_k.organization_id and k.kind = v_k.kind
                       and k.archived_at is null and k.id <> v_k.id) then
    raise exception 'keep at least one choice' using errcode = 'invalid_parameter_value';
  end if;
  begin
    update public.incident_lookups k
    set archived_at = case when coalesce(p_archived, true) then coalesce(k.archived_at, now()) end
    where k.id = v_k.id;
  exception when unique_violation then
    raise exception 'a choice with that label already exists' using errcode = 'invalid_parameter_value';
  end;
end;
$$;

-- ===========================================================================
-- Reports
-- ===========================================================================

-- The report an earlier submission by p_person with p_client_submission_id made, when it was for
-- the same target (same kind, same location). Null when there is none. Raises when the id was used
-- for another target. Reads only.
create function private.incident_submission_replay(
  p_person_id uuid, p_client_submission_id uuid, p_kind text, p_location_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.incidents%rowtype;
begin
  if p_person_id is null or p_client_submission_id is null then
    return null;
  end if;
  select * into v_prev from public.incidents i
  where i.reported_by_person_id = p_person_id and i.client_submission_id = p_client_submission_id;
  if not found then
    return null;
  end if;
  if v_prev.kind = p_kind and v_prev.location_id = p_location_id then
    return v_prev.id;
  end if;
  raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
end;
$$;

-- Is this an active choice of that kind in the organization?
create function private.incident_lookup_active(p_organization_id uuid, p_lookup_id uuid, p_kind text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.incident_lookups k
                 where k.id = p_lookup_id and k.organization_id = p_organization_id and k.kind = p_kind
                   and k.archived_at is null)
$$;

-- The one implementation behind submit_incident and submit_accident. Order: sign-in, permission
-- (module >= edit at the location), submission id and replay, write limits, input, then one
-- atomic write (report, people, injury details) and the event. Errors never echo a value.
create function private.submit_report(
  p_kind text, p_location_id uuid, p_occurred_at timestamptz, p_summary text, p_client_submission_id uuid,
  p_incident_type_id uuid, p_severity_id uuid, p_activity_id uuid, p_space_id uuid, p_parties jsonb,
  p_form_version_id uuid, p_answers jsonb, p_details jsonb)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_module text := private.incident_module(p_kind);
  v_me uuid;
  v_prev uuid;
  v_problem text;
  v_fields jsonb;
  v_parties jsonb := coalesce(p_parties, '[]'::jsonb);
  v_i public.incidents%rowtype;
  v_emit boolean;
  v_employee uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or v_module is null
     or public.has_permission(v_l.organization_id, v_l.id, v_module, 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a report needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  -- A retry: the same person and the same submission id, for the same kind and location.
  v_prev := private.incident_submission_replay(v_me, p_client_submission_id, p_kind, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('incident_submit');
  if p_kind = 'accident' then
    perform private.enforce_write_limit('accident_submit');
  end if;

  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_occurred_at is null or not isfinite(p_occurred_at) then
    raise exception 'a report needs the time it happened' using errcode = 'invalid_parameter_value';
  end if;
  if p_occurred_at > now() + interval '5 minutes' then
    raise exception 'the time it happened is in the future' using errcode = 'invalid_parameter_value';
  end if;
  if p_occurred_at < now() - interval '1 year' then
    raise exception 'the time it happened is more than a year ago' using errcode = 'invalid_parameter_value';
  end if;
  if p_summary is null or char_length(btrim(p_summary)) not between 1 and 4000 then
    raise exception 'a summary needs 1 to 4000 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is not null and not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_kind = 'incident' then
    if p_incident_type_id is null then
      raise exception 'choose a type' using errcode = 'invalid_parameter_value';
    end if;
    if not private.incident_lookup_active(v_l.organization_id, p_incident_type_id, 'incident_type') then
      raise exception 'unknown incident type' using errcode = 'invalid_parameter_value';
    end if;
    if p_severity_id is null then
      raise exception 'choose a severity' using errcode = 'invalid_parameter_value';
    end if;
  elsif p_incident_type_id is not null then
    raise exception 'an accident has no incident type' using errcode = 'invalid_parameter_value';
  end if;
  if p_severity_id is not null and not private.incident_lookup_active(v_l.organization_id, p_severity_id, 'severity') then
    raise exception 'unknown severity' using errcode = 'invalid_parameter_value';
  end if;
  if p_activity_id is not null and not private.incident_lookup_active(v_l.organization_id, p_activity_id, 'activity') then
    raise exception 'unknown activity' using errcode = 'invalid_parameter_value';
  end if;
  v_problem := private.incident_parties_problem(v_parties);
  if v_problem is not null then
    raise exception 'some people are not valid' using errcode = 'invalid_parameter_value', detail = v_problem;
  end if;
  if (p_form_version_id is null) <> (p_answers is null) then
    raise exception 'send a form and its answers together' using errcode = 'invalid_parameter_value';
  end if;
  if p_form_version_id is not null then
    select v.fields into v_fields
    from public.form_template_versions v
    join public.form_templates t on t.id = v.template_id and t.organization_id = v.organization_id
    where v.id = p_form_version_id and v.organization_id = v_l.organization_id and v.status = 'published'
      and t.kind = 'incident' and t.archived_at is null and (t.location_id is null or t.location_id = v_l.id);
    if v_fields is null then
      raise exception 'unknown incident form at this location' using errcode = 'invalid_parameter_value';
    end if;
    v_problem := private.form_answers_problem(v_fields, p_answers);
    if v_problem is not null then
      raise exception 'some answers are not valid' using errcode = 'invalid_parameter_value', detail = v_problem;
    end if;
  end if;
  if p_kind = 'accident' then
    if p_details is null then
      raise exception 'an accident needs the injury details' using errcode = 'invalid_parameter_value';
    end if;
    v_problem := private.accident_details_problem(p_details);
    if v_problem is not null then
      raise exception 'some injury details are not valid' using errcode = 'invalid_parameter_value', detail = v_problem;
    end if;
    if jsonb_typeof(p_details -> 'employee_person_id') = 'string' then
      v_employee := (p_details ->> 'employee_person_id')::uuid;
      if not exists (select 1 from public.people p
                     where p.id = v_employee and p.organization_id = v_l.organization_id and p.archived_at is null) then
        raise exception 'some injury details are not valid' using errcode = 'invalid_parameter_value',
          detail = 'employee_person_id: unknown person';
      end if;
    end if;
  elsif p_details is not null then
    raise exception 'an incident has no injury details' using errcode = 'invalid_parameter_value';
  end if;

  begin
    -- The location's hourly event cap. Counted here so that a write that fails below rolls the
    -- counter back with it. Over the cap the report still saves, without the event.
    v_emit := public.consume_rate_limit(
      case p_kind when 'accident' then 'incidents.accident_submitted' else 'incidents.incident_submitted' end,
      v_l.organization_id::text || ':' || v_l.id::text,
      case p_kind when 'accident' then private.max_accident_submitted_per_hour()
                  else private.max_incident_submitted_per_hour() end,
      3600);
    insert into public.incidents (organization_id, location_id, kind, space_id, occurred_at, reported_by_person_id,
                                  incident_type_id, severity_id, activity_id, summary, form_template_version_id, answers,
                                  client_submission_id, events_capped)
    values (v_l.organization_id, v_l.id, p_kind, p_space_id, p_occurred_at, v_me,
            p_incident_type_id, p_severity_id, p_activity_id, btrim(p_summary), p_form_version_id, p_answers,
            p_client_submission_id, not v_emit)
    returning * into v_i;
    -- Personal details never reach an error message: a constraint failure here is reported
    -- without its DETAIL (which would print the row).
    begin
      insert into public.incident_parties (organization_id, location_id, incident_id, position, role, name, phone, email, is_minor)
      select v_i.organization_id, v_i.location_id, v_i.id, e.n::smallint, e.p ->> 'role', btrim(e.p ->> 'name'),
             nullif(btrim(e.p ->> 'phone'), ''), nullif(btrim(e.p ->> 'email'), ''),
             coalesce((e.p ->> 'is_minor')::boolean, false)
      from jsonb_array_elements(v_parties) with ordinality e (p, n);
    exception when check_violation or not_null_violation or foreign_key_violation or invalid_text_representation then
      raise exception 'some people are not valid' using errcode = 'invalid_parameter_value';
    end;
    if p_kind = 'accident' then
      begin
        insert into public.incident_sensitive_details (
          organization_id, location_id, incident_id, injured_name, injured_age, is_minor, guardian_name, guardian_phone,
          body_parts, injury_types, treatment_level, ems_called, aed_used, care_refused, description, is_staff_injury,
          employee_person_id, reported_to_supervisor_at, lost_time)
        values (
          v_i.organization_id, v_i.location_id, v_i.id, btrim(p_details ->> 'injured_name'),
          (p_details ->> 'injured_age')::smallint, (p_details ->> 'is_minor')::boolean,
          nullif(btrim(p_details ->> 'guardian_name'), ''), nullif(btrim(p_details ->> 'guardian_phone'), ''),
          array(select jsonb_array_elements_text(p_details -> 'body_parts')),
          array(select jsonb_array_elements_text(p_details -> 'injury_types')),
          p_details ->> 'treatment_level',
          coalesce((p_details ->> 'ems_called')::boolean, false),
          coalesce((p_details ->> 'aed_used')::boolean, false),
          coalesce((p_details ->> 'care_refused')::boolean, false),
          btrim(p_details ->> 'description'),
          coalesce((p_details ->> 'is_staff_injury')::boolean, false),
          v_employee,
          (p_details ->> 'reported_to_supervisor_at')::timestamptz,
          (p_details ->> 'lost_time')::boolean);
      exception when check_violation or not_null_violation or foreign_key_violation or invalid_text_representation
                     or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then
        raise exception 'some injury details are not valid' using errcode = 'invalid_parameter_value';
      end;
    end if;
  exception when unique_violation then
    -- A concurrent retry with the same submission id won: answer with its report when it was for
    -- the same target; otherwise the id was used for something else.
    v_prev := private.incident_submission_replay(v_me, p_client_submission_id, p_kind, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  if v_emit then
    if p_kind = 'incident' then
      perform private.emit_event(
        v_i.organization_id, v_i.location_id, 'incident.submitted', 'incidents', v_i.id,
        jsonb_build_object(
          'incident_id', v_i.id, 'location_id', v_i.location_id, 'space_id', v_i.space_id,
          'incident_type_id', v_i.incident_type_id, 'severity_id', v_i.severity_id,
          'anchor_at', v_i.created_at, 'status', v_i.status));
    else
      perform private.emit_event(
        v_i.organization_id, v_i.location_id, 'accident.submitted', 'incidents', v_i.id,
        jsonb_build_object('incident_id', v_i.id, 'location_id', v_i.location_id));
    end if;
  end if;
  return v_i.id;
end;
$$;

revoke all on function
  private.incident_submission_replay(uuid, uuid, text, uuid),
  private.incident_lookup_active(uuid, uuid, text),
  private.submit_report(text, uuid, timestamptz, text, uuid, uuid, uuid, uuid, uuid, jsonb, uuid, jsonb, jsonb)
from public, anon, authenticated;

-- Report an incident (no injury). incidents >= edit at the location. p_parties: witnesses and
-- people involved (see private.incident_parties_problem). p_form_version_id + p_answers: optional,
-- a published incident form of the organization (organization-wide or at this location).
-- p_client_submission_id: required; the same person sending it again for the same kind and
-- location gets the first report's id back (no second report, no second event).
-- Emits incident.submitted (at most 60 per location per clock hour).
create function public.submit_incident(
  p_location_id uuid, p_occurred_at timestamptz, p_incident_type_id uuid, p_severity_id uuid, p_summary text,
  p_client_submission_id uuid, p_space_id uuid default null, p_activity_id uuid default null,
  p_parties jsonb default '[]'::jsonb, p_form_version_id uuid default null, p_answers jsonb default null)
returns uuid
language sql
volatile
security definer
set search_path = ''
as $$
  select private.submit_report('incident', p_location_id, p_occurred_at, p_summary, p_client_submission_id,
                               p_incident_type_id, p_severity_id, p_activity_id, p_space_id, p_parties,
                               p_form_version_id, p_answers, null)
$$;

-- Report an accident (someone was hurt). accidents >= edit at the location. p_details: the injury
-- details (see private.accident_details_problem), written to incident_sensitive_details, which the
-- reporter cannot read back. Same retry rule as submit_incident. Emits accident.submitted (payload
-- incident_id and location_id only; at most 30 per location per clock hour).
create function public.submit_accident(
  p_location_id uuid, p_occurred_at timestamptz, p_summary text, p_details jsonb, p_client_submission_id uuid,
  p_space_id uuid default null, p_activity_id uuid default null, p_severity_id uuid default null,
  p_parties jsonb default '[]'::jsonb, p_form_version_id uuid default null, p_answers jsonb default null)
returns uuid
language sql
volatile
security definer
set search_path = ''
as $$
  select private.submit_report('accident', p_location_id, p_occurred_at, p_summary, p_client_submission_id,
                               null, p_severity_id, p_activity_id, p_space_id, p_parties,
                               p_form_version_id, p_answers, p_details)
$$;

-- Move a report along: submitted -> in_review (a review) -> resolved -> archived, or reopen
-- resolved -> in_review. The module's admin at the location (incidents for an incident, accidents
-- for an accident). p_note (optional, <= 2000) is kept with the change and shown to the reporter.
-- Emits incident.reviewed (workflow trigger; payload as incident.submitted, status = the new one)
-- or accident.reviewed (incident_id, location_id), entity incident_history.
create function public.transition_incident(p_incident_id uuid, p_status text, p_note text default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.incidents%rowtype;
  v_from text;
  v_me uuid;
  v_note text := nullif(btrim(p_note), '');
  v_h public.incident_history%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.incidents i where i.id = p_incident_id;
  if not found
     or public.has_permission(v_i.organization_id, v_i.location_id, private.incident_module(v_i.kind), 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('incident_review');
  if p_status is null or p_status not in ('submitted', 'in_review', 'resolved', 'archived') then
    raise exception 'invalid status' using errcode = 'invalid_parameter_value';
  end if;
  if v_note is not null and char_length(v_note) > 2000 then
    raise exception 'the note is too long' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_i from public.incidents i where i.id = p_incident_id for update;
  v_from := v_i.status;
  if v_from = p_status then
    raise exception 'nothing to change' using errcode = 'invalid_parameter_value';
  end if;
  if (v_from, p_status) not in (('submitted', 'in_review'), ('in_review', 'resolved'), ('resolved', 'archived'),
                                ('resolved', 'in_review')) then
    raise exception 'that change is not allowed' using errcode = 'invalid_parameter_value',
      detail = v_from || ' -> ' || p_status;
  end if;
  v_me := public.current_person_id(v_i.organization_id);
  update public.incidents i
  set status = p_status, status_changed_at = now(), status_changed_by_person_id = v_me
  where i.id = v_i.id
  returning * into v_i;
  insert into public.incident_history (organization_id, location_id, incident_id, kind, actor_person_id, from_status,
                                       to_status, body)
  values (v_i.organization_id, v_i.location_id, v_i.id, case when v_from = 'submitted' then 'review' else 'status_change' end,
          v_me, v_from, p_status, v_note)
  returning * into v_h;
  if v_i.kind = 'incident' then
    perform private.emit_event(
      v_i.organization_id, v_i.location_id, 'incident.reviewed', 'incident_history', v_h.id,
      jsonb_build_object(
        'incident_id', v_i.id, 'location_id', v_i.location_id, 'space_id', v_i.space_id,
        'incident_type_id', v_i.incident_type_id, 'severity_id', v_i.severity_id,
        'anchor_at', v_h.created_at, 'status', v_i.status));
  else
    perform private.emit_event(
      v_i.organization_id, v_i.location_id, 'accident.reviewed', 'incident_history', v_h.id,
      jsonb_build_object('incident_id', v_i.id, 'location_id', v_i.location_id));
  end if;
end;
$$;

-- Add a follow-up note (a correction, what happened next). The module's admin at the location;
-- or the reporter of an INCIDENT (incidents >= edit), on their own report. The reporter of an
-- accident cannot add notes. Not on an archived report. No event. Returns the history row id.
create function public.add_incident_note(p_incident_id uuid, p_body text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.incidents%rowtype;
  v_me uuid;
  v_body text := btrim(p_body);
  v_h public.incident_history%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.incidents i where i.id = p_incident_id;
  if found then
    v_me := public.current_person_id(v_i.organization_id);
  end if;
  if not found
     or (public.has_permission(v_i.organization_id, v_i.location_id, private.incident_module(v_i.kind), 'admin') is not true
         and not (v_i.kind = 'incident' and v_me is not null and v_i.reported_by_person_id = v_me
                  and v_me in (select private.my_person_ids())
                  and coalesce(public.has_permission(v_i.organization_id, v_i.location_id, 'incidents', 'edit'), false))) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('incident_note');
  if v_body is null or char_length(v_body) not between 1 and 2000 then
    raise exception 'a note needs 1 to 2000 characters' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_i from public.incidents i where i.id = p_incident_id for share;
  if v_i.status = 'archived' then
    raise exception 'this report is archived' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.incident_history (organization_id, location_id, incident_id, kind, actor_person_id, body)
  values (v_i.organization_id, v_i.location_id, v_i.id, 'note', v_me, v_body)
  returning * into v_h;
  return v_h.id;
end;
$$;

-- That an accident happened, and nothing else: time, place, status. accidents >= view at the
-- location (view-level readers have no access to the incidents rows of accidents). Newest first;
-- p_since / p_before bound occurred_at ([p_since, p_before)); p_limit 1 to 500 (default 100).
create function public.accident_summaries(
  p_location_id uuid, p_since timestamptz default null, p_before timestamptz default null, p_limit integer default 100)
returns table (incident_id uuid, location_id uuid, space_id uuid, occurred_at timestamptz, status text,
               submitted_at timestamptz)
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
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'accidents', 'view') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_limit is null or p_limit not between 1 and 500 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  if (p_since is not null and not isfinite(p_since)) or (p_before is not null and not isfinite(p_before)) then
    raise exception 'invalid time' using errcode = 'invalid_parameter_value';
  end if;
  return query
  select i.id, i.location_id, i.space_id, i.occurred_at, i.status, i.created_at
  from public.incidents i
  where i.organization_id = v_l.organization_id and i.location_id = v_l.id and i.kind = 'accident'
    and (p_since is null or i.occurred_at >= p_since)
    and (p_before is null or i.occurred_at < p_before)
  order by i.occurred_at desc, i.id
  limit p_limit;
end;
$$;

revoke all on function
  public.save_incident_lookup(uuid, text, text, integer, uuid),
  public.reorder_incident_lookups(uuid, text, uuid[]),
  public.archive_incident_lookup(uuid, boolean),
  public.submit_incident(uuid, timestamptz, uuid, uuid, text, uuid, uuid, uuid, jsonb, uuid, jsonb),
  public.submit_accident(uuid, timestamptz, text, jsonb, uuid, uuid, uuid, uuid, jsonb, uuid, jsonb),
  public.transition_incident(uuid, text, text),
  public.add_incident_note(uuid, text),
  public.accident_summaries(uuid, timestamptz, timestamptz, integer)
from public, anon, authenticated;
grant execute on function
  public.save_incident_lookup(uuid, text, text, integer, uuid),
  public.reorder_incident_lookups(uuid, text, uuid[]),
  public.archive_incident_lookup(uuid, boolean),
  public.submit_incident(uuid, timestamptz, uuid, uuid, text, uuid, uuid, uuid, jsonb, uuid, jsonb),
  public.submit_accident(uuid, timestamptz, text, jsonb, uuid, uuid, uuid, uuid, jsonb, uuid, jsonb),
  public.transition_incident(uuid, text, text),
  public.add_incident_note(uuid, text),
  public.accident_summaries(uuid, timestamptz, timestamptz, integer)
to authenticated, service_role;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a sub)
-- ===========================================================================

-- The report an incident.* / accident.* event is about: where and when, and its status. No
-- summary, no names, no injury details (a notification never carries them).
create function public.worker_incident_for_event(p_event_id uuid)
returns table (incident_id uuid, kind text, organization_id uuid, location_id uuid, location_name text,
               location_timezone text, space_id uuid, space_name text, occurred_at timestamptz, status text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select i.id, i.kind, i.organization_id, i.location_id, l.name, l.timezone, i.space_id, s.name, i.occurred_at, i.status
  from public.outbox_events e
  join public.incidents i on i.organization_id = e.organization_id
   and i.id = case when e.payload ->> 'incident_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                   then (e.payload ->> 'incident_id')::uuid end
  join public.locations l on l.id = i.location_id and l.organization_id = i.organization_id
  left join public.spaces s on s.id = i.space_id and s.organization_id = i.organization_id
  where e.id = p_event_id and split_part(e.type, '.', 1) in ('incident', 'accident');
end;
$$;

-- Who to notify (one row per person; active, non-archived members of the event's organization):
--   incident.submitted  incidents admins at the location, the reporter excluded (incident_submitted)
--   accident.submitted  accidents admins at the location, the reporter excluded (accident_submitted)
--   accident.reviewed   accidents admins at the location, the person who made the change excluded
--                       (accident_reviewed)
--   incident.reviewed   nobody (workflow rules may follow it up)
create function public.worker_incident_event_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_e public.outbox_events%rowtype;
  v_i public.incidents%rowtype;
  v_actor uuid;
  v_module text;
begin
  perform private.assert_service_caller();
  select * into v_e from public.outbox_events e where e.id = p_event_id;
  if not found or v_e.type not in ('incident.submitted', 'accident.submitted', 'accident.reviewed') then
    return;
  end if;
  if v_e.payload ->> 'incident_id' !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return;
  end if;
  select * into v_i from public.incidents i
  where i.id = (v_e.payload ->> 'incident_id')::uuid and i.organization_id = v_e.organization_id;
  if not found or split_part(v_e.type, '.', 1) <> v_i.kind then
    return;
  end if;
  v_module := private.incident_module(v_i.kind);
  if v_e.type = 'accident.reviewed' then
    select h.actor_person_id into v_actor from public.incident_history h
    where h.id = v_e.entity_id and h.organization_id = v_e.organization_id and h.incident_id = v_i.id;
  else
    v_actor := v_i.reported_by_person_id;
  end if;
  return query
  select x, replace(v_e.type, '.', '_')
  from private.staffing_location_people(v_i.organization_id, v_i.location_id, v_module, 'admin') x
  join public.people p on p.id = x and p.organization_id = v_i.organization_id and p.archived_at is null
  where x is distinct from v_actor
  order by x;
end;
$$;

revoke all on function
  public.worker_incident_for_event(uuid),
  public.worker_incident_event_recipients(uuid)
from public, anon, authenticated;
grant execute on function
  public.worker_incident_for_event(uuid),
  public.worker_incident_event_recipients(uuid)
to service_role;
