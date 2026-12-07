-- Phase 4 slice 4a: module switches, forms, checklists (docs/plans/phase-4.md).
--
--   location_modules        a module turned off (or back on) at one location; no row = on
--   form_templates          a form: organization-wide or one location; kind checklist / incident / daily_log
--   form_template_versions  numbered versions of a form's fields; one draft per form; published = immutable
--   checklist_assignments   a published checklist due at a location on some weekdays at a local time
--   checklist_runs          one filling-in of a checklist: scheduled (from an assignment) or on the spot
--
-- Modules (keys seeded in 20261111000200; defaults staff / manager / admin):
--   forms       (none / view / admin; staff and manager changed here from view / admin)
--     view   read form templates and their versions (drafts included) in scope
--     admin  create, rename, edit the draft, publish, archive
--   checklists  (edit / admin / admin; unchanged)
--     view   see assignments and runs at the location; read published checklist forms
--     edit   also fill in runs at the location (scheduled or on the spot)
--     admin  also create, change and archive assignments at the location
--   Module switches are set by an organization-scope admin or a locations_spaces admin at
--   the location. A module that is off at a location gives every tenant 'none' for it there
--   (private.person_effective_level, so effective_permission, has_permission and
--   person_effective_permission agree). Platform admins keep 'admin'. Organization-scope
--   reads (location null) are unchanged. locations_spaces, people_roles and audit_log
--   cannot be turned off. Turning a module off hides data and refuses writes; it deletes nothing.
--
-- Writes: tenants and service_role have no INSERT / UPDATE / DELETE on any table here;
-- every change goes through the RPCs below.
-- Events: checklist.completed (once per run) and checklist.item_failed (once per failed
-- pass_fail field marked fail_creates_task, at most 20 per run). Payloads carry ids and
-- times only, never answers, labels or names.

-- ===========================================================================
-- Limits
-- ===========================================================================

-- Same signature as 000600, every earlier row kept, Phase 4a rows added.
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
    ('checklist_submit', 120, 600)    -- submit_checklist_run: 120 per 10 minutes
$$;

-- Most checklist.item_failed events one run may emit.
create function private.max_failed_item_events()
returns integer
language sql
immutable
set search_path = ''
as $$ select 20 $$;

-- Modules that can never be turned off at a location.
create function private.core_module_keys()
returns text[]
language sql
immutable
set search_path = ''
as $$ select array['locations_spaces', 'people_roles', 'audit_log'] $$;

revoke all on function private.max_failed_item_events(), private.core_module_keys() from public, anon, authenticated;

-- ===========================================================================
-- Form field and answer validation (pure; back a CHECK and the RPCs)
-- ===========================================================================

-- The first problem with a form's fields, or null when they are valid.
--   an array of 1 to 200 objects (at most 256 kB), each with
--   key       ^[a-z][a-z0-9_]{0,62}$, unique in the form
--   label     1 to 200 characters
--   type      text | long_text | number | yes_no | pass_fail | choice | multi_choice | date | time
--   required  boolean (optional, default false)
--   options   choice / multi_choice only, and required there: 1 to 50 distinct strings of 1 to 200
--   min, max  number only (optional numbers, min <= max)
--   help      up to 500 characters (optional)
--   fail_creates_task  pass_fail only (optional boolean)
-- Nothing else is accepted. Messages name the field by position, never echo text.
create function private.form_fields_problem(p_fields jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  f jsonb;
  i integer := 0;
  v_type text;
  v_keys text[] := '{}';
  v_opts text[];
begin
  if p_fields is null or jsonb_typeof(p_fields) <> 'array' then
    return 'fields must be a list';
  end if;
  if jsonb_array_length(p_fields) not between 1 and 200 then
    return 'a form has 1 to 200 fields';
  end if;
  if octet_length(p_fields::text) > 262144 then
    return 'the form is too large';
  end if;
  for f in select e.value from jsonb_array_elements(p_fields) e loop
    i := i + 1;
    if jsonb_typeof(f) <> 'object' then
      return format('field %s: not an object', i);
    end if;
    if exists (select 1 from jsonb_object_keys(f) k
               where k not in ('key', 'label', 'type', 'required', 'options', 'min', 'max', 'help', 'fail_creates_task')) then
      return format('field %s: unknown property', i);
    end if;
    if jsonb_typeof(f -> 'key') is distinct from 'string' or (f ->> 'key') !~ '^[a-z][a-z0-9_]{0,62}$' then
      return format('field %s: invalid key', i);
    end if;
    if (f ->> 'key') = any (v_keys) then
      return format('field %s: duplicate key', i);
    end if;
    v_keys := v_keys || (f ->> 'key');
    if jsonb_typeof(f -> 'label') is distinct from 'string' or char_length(btrim(f ->> 'label')) not between 1 and 200 then
      return format('field %s: a label needs 1 to 200 characters', i);
    end if;
    v_type := case when jsonb_typeof(f -> 'type') = 'string' then f ->> 'type' end;
    if v_type is null or v_type not in ('text', 'long_text', 'number', 'yes_no', 'pass_fail', 'choice',
                                        'multi_choice', 'date', 'time') then
      return format('field %s: unknown type', i);
    end if;
    if f ? 'required' and jsonb_typeof(f -> 'required') <> 'boolean' then
      return format('field %s: required must be true or false', i);
    end if;
    if f ? 'help' and (jsonb_typeof(f -> 'help') <> 'string' or char_length(f ->> 'help') > 500) then
      return format('field %s: help is at most 500 characters', i);
    end if;
    if v_type in ('choice', 'multi_choice') then
      if jsonb_typeof(f -> 'options') is distinct from 'array' or jsonb_array_length(f -> 'options') not between 1 and 50 then
        return format('field %s: a choice needs 1 to 50 options', i);
      end if;
      if exists (select 1 from jsonb_array_elements(f -> 'options') o
                 where jsonb_typeof(o) <> 'string' or char_length(btrim(o #>> '{}')) not between 1 and 200) then
        return format('field %s: an option needs 1 to 200 characters', i);
      end if;
      select array_agg(o #>> '{}') into v_opts from jsonb_array_elements(f -> 'options') o;
      if cardinality(v_opts) <> (select count(distinct x) from unnest(v_opts) x) then
        return format('field %s: options must differ', i);
      end if;
    elsif f ? 'options' then
      return format('field %s: options are only for choice fields', i);
    end if;
    if v_type = 'number' then
      if (f ? 'min' and jsonb_typeof(f -> 'min') not in ('number', 'null'))
         or (f ? 'max' and jsonb_typeof(f -> 'max') not in ('number', 'null')) then
        return format('field %s: min and max must be numbers', i);
      end if;
      if jsonb_typeof(f -> 'min') = 'number' and jsonb_typeof(f -> 'max') = 'number'
         and (f ->> 'min')::numeric > (f ->> 'max')::numeric then
        return format('field %s: min is above max', i);
      end if;
    elsif f ? 'min' or f ? 'max' then
      return format('field %s: min and max are only for number fields', i);
    end if;
    if f ? 'fail_creates_task' and (v_type <> 'pass_fail' or jsonb_typeof(f -> 'fail_creates_task') <> 'boolean') then
      return format('field %s: fail_creates_task is only for pass_fail fields (true or false)', i);
    end if;
  end loop;
  return null;
end;
$$;

create function private.validate_form_fields(p_fields jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$ select private.form_fields_problem(p_fields) is null $$;

-- The first problem with answers to (valid) fields, or null when they are valid.
-- answers is an object keyed by field key (at most 256 kB). A key the form does not
-- have is refused. A required field needs an answer (null, a blank string and an empty
-- list count as no answer). text / long_text: a string of at most 4000 characters;
-- number: a number within min / max; yes_no: true or false; pass_fail: "pass" or
-- "fail"; choice: one of the options; multi_choice: a list of distinct options;
-- date: "YYYY-MM-DD"; time: "HH:MM" or "HH:MM:SS" (24-hour). Messages name the
-- field key (the form's own key), never an answer.
create function private.form_answers_problem(p_fields jsonb, p_answers jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  f jsonb;
  a jsonb;
  k text;
  v_type text;
  v_unknown text;
  v_n numeric;
  v_d date;
begin
  if p_answers is null or jsonb_typeof(p_answers) <> 'object' then
    return 'answers must be an object';
  end if;
  if octet_length(p_answers::text) > 262144 then
    return 'the answers are too large';
  end if;
  select left(x, 63) into v_unknown from jsonb_object_keys(p_answers) x
  where not exists (select 1 from jsonb_array_elements(p_fields) e where e.value ->> 'key' = x)
  limit 1;
  if v_unknown is not null then
    return 'unknown field';
  end if;
  for f in select e.value from jsonb_array_elements(p_fields) e loop
    k := f ->> 'key';
    v_type := f ->> 'type';
    a := p_answers -> k;
    if a is null or jsonb_typeof(a) = 'null'
       or (jsonb_typeof(a) = 'string' and btrim(a #>> '{}') = '')
       or (jsonb_typeof(a) = 'array' and jsonb_array_length(a) = 0) then
      if coalesce((f ->> 'required')::boolean, false) then
        return k || ': an answer is required';
      end if;
      continue;
    end if;
    if v_type in ('text', 'long_text') then
      if jsonb_typeof(a) <> 'string' or char_length(a #>> '{}') > 4000 then
        return k || ': text of at most 4000 characters';
      end if;
    elsif v_type = 'number' then
      if jsonb_typeof(a) <> 'number' then
        return k || ': a number';
      end if;
      v_n := (a #>> '{}')::numeric;
      if (jsonb_typeof(f -> 'min') = 'number' and v_n < (f ->> 'min')::numeric)
         or (jsonb_typeof(f -> 'max') = 'number' and v_n > (f ->> 'max')::numeric) then
        return k || ': out of range';
      end if;
    elsif v_type = 'yes_no' then
      if jsonb_typeof(a) <> 'boolean' then
        return k || ': yes or no';
      end if;
    elsif v_type = 'pass_fail' then
      if jsonb_typeof(a) <> 'string' or (a #>> '{}') not in ('pass', 'fail') then
        return k || ': pass or fail';
      end if;
    elsif v_type = 'choice' then
      if jsonb_typeof(a) <> 'string' or not exists (select 1 from jsonb_array_elements(f -> 'options') o where o = a) then
        return k || ': one of the options';
      end if;
    elsif v_type = 'multi_choice' then
      if jsonb_typeof(a) <> 'array'
         or exists (select 1 from jsonb_array_elements(a) x
                    where not exists (select 1 from jsonb_array_elements(f -> 'options') o where o = x))
         or jsonb_array_length(a) <> (select count(distinct x) from jsonb_array_elements(a) x) then
        return k || ': distinct options from the list';
      end if;
    elsif v_type = 'date' then
      if jsonb_typeof(a) <> 'string' or (a #>> '{}') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        return k || ': a date (YYYY-MM-DD)';
      end if;
      begin
        v_d := (a #>> '{}')::date;
      exception when others then
        return k || ': a date (YYYY-MM-DD)';
      end;
    elsif v_type = 'time' then
      if jsonb_typeof(a) <> 'string' or (a #>> '{}') !~ '^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$' then
        return k || ': a time (HH:MM)';
      end if;
    end if;
  end loop;
  return null;
end;
$$;

create function private.validate_form_answers(p_fields jsonb, p_answers jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$ select private.form_answers_problem(p_fields, p_answers) is null $$;

revoke all on function
  private.form_fields_problem(jsonb),
  private.validate_form_fields(jsonb),
  private.form_answers_problem(jsonb, jsonb),
  private.validate_form_answers(jsonb, jsonb)
from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- location_modules --------------------------------------------------------------
create table public.location_modules (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  module_key text not null references public.modules (key),
  enabled boolean not null,
  updated_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (location_id, module_key),
  constraint location_modules_core_always_on
    check (enabled or module_key not in ('locations_spaces', 'people_roles', 'audit_log')),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (updated_by_person_id, organization_id) references public.people (id, organization_id)
);
create index location_modules_location_idx on public.location_modules (organization_id, location_id);
create index location_modules_module_idx on public.location_modules (module_key);
create index location_modules_updated_by_idx on public.location_modules (updated_by_person_id, organization_id)
  where updated_by_person_id is not null;

-- form_templates ------------------------------------------------------------------
create table public.form_templates (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid,   -- null = usable at every location of the organization
  kind text not null check (kind in ('checklist', 'incident', 'daily_log')),
  name text not null check (char_length(btrim(name)) between 1 and 100),
  archived_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create unique index form_templates_active_name_key on public.form_templates (organization_id, location_id, kind, lower(name))
  nulls not distinct where archived_at is null;
create index form_templates_location_idx on public.form_templates (location_id, organization_id) where location_id is not null;
create index form_templates_created_by_idx on public.form_templates (created_by_person_id, organization_id)
  where created_by_person_id is not null;

-- form_template_versions ------------------------------------------------------------
-- No location_id: a version belongs to its form, whose location_id (null = every
-- location) decides who reads it (private.can_read_form_version).
create table public.form_template_versions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  template_id uuid not null,
  version integer not null check (version >= 1),
  fields jsonb not null default '[]'::jsonb,
  status text not null default 'draft' check (status in ('draft', 'published')),
  published_at timestamptz,
  published_by_person_id uuid,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (template_id, version),
  check ((status = 'published') = (published_at is not null)),
  check (status = 'published' or published_by_person_id is null),
  -- A draft may be empty while it is being built; a published version has 1 to 200 valid fields.
  constraint form_template_versions_fields_valid
    check ((status = 'draft' and fields = '[]'::jsonb) or private.validate_form_fields(fields)),
  foreign key (template_id, organization_id) references public.form_templates (id, organization_id),
  foreign key (published_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
-- One draft per form.
create unique index form_template_versions_one_draft_key on public.form_template_versions (template_id) where status = 'draft';
create index form_template_versions_template_idx on public.form_template_versions (organization_id, template_id, version);
create index form_template_versions_published_by_idx on public.form_template_versions (published_by_person_id, organization_id)
  where published_by_person_id is not null;
create index form_template_versions_created_by_idx on public.form_template_versions (created_by_person_id, organization_id)
  where created_by_person_id is not null;

-- ISO weekdays: 1 to 7 distinct values from 1 (Monday) to 7 (Sunday).
create function private.valid_iso_days(p_days smallint[])
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p_days is not null and cardinality(p_days) between 1 and 7
     and p_days <@ array[1, 2, 3, 4, 5, 6, 7]::smallint[]
     and cardinality(p_days) = (select count(distinct d) from unnest(p_days) d)
$$;
revoke all on function private.valid_iso_days(smallint[]) from public, anon, authenticated;

-- checklist_assignments -------------------------------------------------------------
create table public.checklist_assignments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  template_id uuid not null,            -- a checklist form, organization-wide or at this location
  space_id uuid,
  days_of_week smallint[] not null check (private.valid_iso_days(days_of_week)),   -- ISO: 1 = Monday
  due_time time not null,               -- local wall time at the location
  window_minutes integer not null check (window_minutes between 15 and 1440),   -- open this long before due
  job_title_id uuid,                    -- routing only (who is meant to do it); grants nothing
  archived_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (template_id, organization_id) references public.form_templates (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (job_title_id, organization_id) references public.job_titles (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create index checklist_assignments_location_idx on public.checklist_assignments (organization_id, location_id);
create index checklist_assignments_template_idx on public.checklist_assignments (template_id, organization_id);
create index checklist_assignments_space_idx on public.checklist_assignments (space_id, organization_id, location_id)
  where space_id is not null;
create index checklist_assignments_job_title_idx on public.checklist_assignments (job_title_id, organization_id)
  where job_title_id is not null;
create index checklist_assignments_created_by_idx on public.checklist_assignments (created_by_person_id, organization_id)
  where created_by_person_id is not null;

-- checklist_runs ------------------------------------------------------------------------
create table public.checklist_runs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  assignment_id uuid,                   -- null = filled in on the spot (ad hoc)
  template_version_id uuid not null,    -- the exact version it is filled in on
  space_id uuid,
  due_at timestamptz,                   -- scheduled runs only
  opens_at timestamptz,                 -- scheduled runs only: due_at - the assignment's window
  status text not null default 'open' check (status in ('open', 'completed', 'missed')),
  answers jsonb,
  failed_keys text[] not null default '{}',
  completed_by_person_id uuid,
  completed_at timestamptz,
  missed_at timestamptz,
  client_submission_id uuid,            -- the app's id for an offline retry; unique per person
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (assignment_id, due_at),
  unique (completed_by_person_id, client_submission_id),
  check ((assignment_id is null) = (due_at is null)),
  check ((due_at is null) = (opens_at is null)),
  check (opens_at is null or opens_at < due_at),
  check (assignment_id is not null or status = 'completed'),
  check ((status = 'completed') = (completed_at is not null)),
  check ((status = 'completed') = (completed_by_person_id is not null)),
  check ((status = 'completed') = (answers is not null)),
  check ((status = 'missed') = (missed_at is not null)),
  check (status = 'completed' or (cardinality(failed_keys) = 0 and client_submission_id is null)),
  check (cardinality(failed_keys) <= 200),
  check (answers is null or (jsonb_typeof(answers) = 'object' and octet_length(answers::text) <= 262144)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (assignment_id, organization_id, location_id)
    references public.checklist_assignments (id, organization_id, location_id),
  foreign key (template_version_id, organization_id) references public.form_template_versions (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (completed_by_person_id, organization_id) references public.people (id, organization_id)
);
create index checklist_runs_location_idx on public.checklist_runs (organization_id, location_id, due_at);
create index checklist_runs_assignment_idx on public.checklist_runs (assignment_id, organization_id, location_id)
  where assignment_id is not null;
create index checklist_runs_version_idx on public.checklist_runs (template_version_id, organization_id);
create index checklist_runs_space_idx on public.checklist_runs (space_id, organization_id, location_id) where space_id is not null;
create index checklist_runs_completed_by_idx on public.checklist_runs (completed_by_person_id, organization_id)
  where completed_by_person_id is not null;
create index checklist_runs_open_idx on public.checklist_runs (due_at) where status = 'open';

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
      and c.relname in ('location_modules', 'form_templates', 'form_template_versions', 'checklist_assignments',
                        'checklist_runs')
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
-- Triggers: timestamps, immutable columns, frozen rows, audit
-- ===========================================================================
create trigger location_modules_timestamps before insert or update on public.location_modules
  for each row execute function private.tg_set_timestamps();
create trigger location_modules_immutable before update on public.location_modules
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'module_key');
create trigger form_templates_timestamps before insert or update on public.form_templates
  for each row execute function private.tg_set_timestamps();
create trigger form_templates_immutable before update on public.form_templates
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'kind',
                                                            'created_by_person_id');
create trigger form_template_versions_timestamps before insert or update on public.form_template_versions
  for each row execute function private.tg_set_timestamps();
create trigger form_template_versions_immutable before update on public.form_template_versions
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'template_id', 'version',
                                                            'created_by_person_id');
create trigger checklist_assignments_timestamps before insert or update on public.checklist_assignments
  for each row execute function private.tg_set_timestamps();
create trigger checklist_assignments_immutable before update on public.checklist_assignments
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id',
                                                            'created_by_person_id');
create trigger checklist_runs_timestamps before insert or update on public.checklist_runs
  for each row execute function private.tg_set_timestamps();
create trigger checklist_runs_immutable before update on public.checklist_runs
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'assignment_id',
                                                            'template_version_id', 'space_id', 'due_at', 'opens_at');

-- A published version never changes; a submitted or missed run never changes.
-- Every role, the owner included. (Rows are only ever deleted with their organization.)
create function private.tg_form_version_frozen()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.status = 'published' then
    raise exception 'a published form cannot be changed' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;
create function private.tg_checklist_run_frozen()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.status <> 'open' then
    raise exception 'a submitted or missed checklist cannot be changed' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;
revoke all on function private.tg_form_version_frozen(), private.tg_checklist_run_frozen() from public, anon, authenticated;
create trigger form_template_versions_frozen before update on public.form_template_versions
  for each row execute function private.tg_form_version_frozen();
create trigger checklist_runs_frozen before update on public.checklist_runs
  for each row execute function private.tg_checklist_run_frozen();

-- Audit. Free text (form names, field labels and help, answers) is redacted.
do $$
begin
  perform private.enable_audit('public.location_modules');
  perform private.enable_audit('public.form_templates', 'id', array['name']);
  perform private.enable_audit('public.form_template_versions', 'id', array['fields']);
  perform private.enable_audit('public.checklist_assignments');
  perform private.enable_audit('public.checklist_runs', 'id', array['answers']);
end;
$$;

-- ===========================================================================
-- Module switches in the permission core
-- ===========================================================================

-- Is a module on at a location? No row = on.
create function private.module_enabled_at(p_location_id uuid, p_module_key text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (select 1 from public.location_modules lm
                     where lm.location_id = p_location_id and lm.module_key = p_module_key and not lm.enabled)
$$;
revoke all on function private.module_enabled_at(uuid, text) from public, anon, authenticated;

-- Same signature and behaviour as 20261112000600, plus one rule: for a location
-- where the module is turned off, a covered member gets 'none' (still a member, so
-- has_permission(..., 'none') stays true). A person who is a platform admin keeps
-- 'admin', and organization scope (location null) is unchanged. effective_permission,
-- has_permission and person_effective_permission all read this one function.
create or replace function private.person_effective_level(
  p_organization_id uuid, p_person_id uuid, p_location_id uuid, p_module_key text)
returns public.permission_level
language sql
stable
security definer
set search_path = ''
as $$
  with covering as (
    select ra.role_id
    from public.role_assignments ra
    join public.people p on p.id = ra.person_id and p.organization_id = ra.organization_id
    join public.accounts a on a.person_id = p.id and a.organization_id = p.organization_id
    join public.roles r on r.id = ra.role_id
    left join public.locations l on l.id = ra.location_id and l.organization_id = ra.organization_id
    where ra.person_id = p_person_id
      and ra.organization_id = p_organization_id
      and a.disabled_at is null
      and p.archived_at is null
      and r.archived_at is null
      and (ra.location_id is null or (ra.location_id = p_location_id and l.archived_at is null))
      and (a.user_id is distinct from (select auth.uid())
           or private.session_is_aal2()
           or (r.rank + case when ra.location_id is null then 10 else 0 end < private.admin_tier_min_rank()
               and not private.user_has_verified_mfa(a.user_id)))
  )
  select case
    when p_person_id is null or not private.scope_exists(p_organization_id, p_location_id) then null
    when exists (
      select 1 from public.accounts a
      join public.platform_admins pa on pa.user_id = a.user_id
      join public.people p on p.id = a.person_id and p.organization_id = a.organization_id
      where a.person_id = p_person_id and a.organization_id = p_organization_id
        and a.disabled_at is null and p.archived_at is null
        and (a.user_id is distinct from (select auth.uid()) or private.session_is_aal2())
    ) then 'admin'::public.permission_level
    when not exists (select 1 from covering) then null
    when p_location_id is not null and not private.module_enabled_at(p_location_id, p_module_key)
      then 'none'::public.permission_level
    else coalesce(
      (select up.level from public.user_permissions up
        where up.organization_id = p_organization_id and up.person_id = p_person_id
          and up.module_key = p_module_key and up.location_id = p_location_id),
      (select up.level from public.user_permissions up
        where up.organization_id = p_organization_id and up.person_id = p_person_id
          and up.module_key = p_module_key and up.location_id is null),
      (select max(d.level) from public.role_default_permissions d
        where d.module_key = p_module_key and d.role_id in (select c.role_id from covering c)),
      'none'::public.permission_level)
  end
$$;
revoke all on function private.person_effective_level(uuid, uuid, uuid, text) from public, anon, authenticated;

-- Seeded defaults of the plan: forms none / view / admin (staff / manager / admin);
-- checklists edit / admin / admin (already so).
update public.role_default_permissions d set level = v.level::public.permission_level
from public.roles r, (values ('staff', 'forms', 'none'), ('manager', 'forms', 'view'),
                             ('staff', 'checklists', 'edit'), ('manager', 'checklists', 'admin')) v (role_key, module_key, level)
where d.role_id = r.id and r.organization_id is null and r.key = v.role_key and d.module_key = v.module_key
  and d.level is distinct from v.level::public.permission_level;

-- ===========================================================================
-- Read helpers (policies)
-- ===========================================================================

-- A form template row: forms >= view in its scope (an organization-wide form: at
-- organization scope or any location); a checklist form also for checklists >= view
-- in its scope (people who fill it in).
create function private.can_read_form_template(p_organization_id uuid, p_location_id uuid, p_kind text)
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
                 else public.has_permission(p_organization_id, p_location_id, 'checklists', 'view') end),
    false)
$$;

-- A version: forms >= view in its form's scope (drafts too); a published version of a
-- checklist form also for checklists >= view in that scope.
create function private.can_read_form_version(p_organization_id uuid, p_template_id uuid, p_status text)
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
    from public.form_templates t
    where t.id = p_template_id and t.organization_id = p_organization_id), false)
$$;

revoke all on function
  private.can_read_form_template(uuid, uuid, text),
  private.can_read_form_version(uuid, uuid, text)
from public, anon, authenticated;
grant execute on function
  private.can_read_form_template(uuid, uuid, text),
  private.can_read_form_version(uuid, uuid, text)
to authenticated, service_role;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.location_modules enable row level security;
alter table public.form_templates enable row level security;
alter table public.form_template_versions enable row level security;
alter table public.checklist_assignments enable row level security;
alter table public.checklist_runs enable row level security;

-- Which modules are off: everyone who reaches the location (the app hides what is off).
create policy location_modules_select on public.location_modules for select to authenticated
  using (location_id in (select public.auth_location_ids()));
create policy form_templates_select on public.form_templates for select to authenticated
  using (private.can_read_form_template(organization_id, location_id, kind));
create policy form_template_versions_select on public.form_template_versions for select to authenticated
  using (private.can_read_form_version(organization_id, template_id, status));
create policy checklist_assignments_select on public.checklist_assignments for select to authenticated
  using (public.has_permission(organization_id, location_id, 'checklists', 'view'));
create policy checklist_runs_select on public.checklist_runs for select to authenticated
  using (public.has_permission(organization_id, location_id, 'checklists', 'view'));

revoke all on table public.location_modules, public.form_templates, public.form_template_versions,
  public.checklist_assignments, public.checklist_runs
from public, anon, authenticated, service_role;
-- Reads only. Every write is an RPC below (tenants and service_role alike).
grant select on table public.location_modules, public.form_templates, public.form_template_versions,
  public.checklist_assignments, public.checklist_runs
to authenticated, service_role;

-- ===========================================================================
-- Module switches
-- ===========================================================================

-- Turn a module on or off at one location. An organization-scope locations_spaces
-- admin (the admin role at organization scope) or a locations_spaces admin at the
-- location. Core modules cannot be turned off. Audited through the table.
create function public.set_location_module(p_location_id uuid, p_module_key text, p_enabled boolean)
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
  if not found
     or (public.has_permission(v_l.organization_id, null, 'locations_spaces', 'admin') is not true
         and public.has_permission(v_l.organization_id, v_l.id, 'locations_spaces', 'admin') is not true) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('module_switch');
  if p_module_key is null or not exists (select 1 from public.modules m where m.key = p_module_key) then
    raise exception 'unknown module' using errcode = 'invalid_parameter_value';
  end if;
  if p_enabled is null then
    raise exception 'choose on or off' using errcode = 'invalid_parameter_value';
  end if;
  if not p_enabled and p_module_key = any (private.core_module_keys()) then
    raise exception 'this module cannot be turned off' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.location_modules (organization_id, location_id, module_key, enabled, updated_by_person_id)
  values (v_l.organization_id, v_l.id, p_module_key, p_enabled, public.current_person_id(v_l.organization_id))
  on conflict (location_id, module_key) do update
    set enabled = excluded.enabled, updated_by_person_id = excluded.updated_by_person_id
    where public.location_modules.enabled is distinct from excluded.enabled;
end;
$$;

-- ===========================================================================
-- Forms
-- ===========================================================================

-- Lock a form for a caller with forms = admin in its scope (check, then lock).
-- 42501 for missing / other organization / not permitted, without saying which.
create function private.lock_form_for_admin(p_template_id uuid)
returns public.form_templates
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t public.form_templates%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_t from public.form_templates t where t.id = p_template_id;
  if not found or public.has_permission(v_t.organization_id, v_t.location_id, 'forms', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_t from public.form_templates t where t.id = p_template_id for update;
  return v_t;
end;
$$;
revoke all on function private.lock_form_for_admin(uuid) from public, anon, authenticated;

-- Create a form (p_template_id null) or rename one. An organization-wide form
-- (p_location_id null) needs forms = admin at organization scope; a location form,
-- admin at that location. Location and kind never change.
create function public.save_form_template(
  p_organization_id uuid, p_location_id uuid, p_kind text, p_name text, p_template_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t public.form_templates%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_template_id is not null then
    select * into v_t from public.form_templates t where t.id = p_template_id;
    if not found or v_t.organization_id is distinct from p_organization_id
       or public.has_permission(v_t.organization_id, v_t.location_id, 'forms', 'admin') is not true then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    if v_t.location_id is distinct from p_location_id then
      raise exception 'the location of a form cannot change' using errcode = 'invalid_parameter_value';
    end if;
    if p_kind is not null and p_kind is distinct from v_t.kind then
      raise exception 'the kind of a form cannot change' using errcode = 'invalid_parameter_value';
    end if;
  elsif p_organization_id is null
        or public.has_permission(p_organization_id, p_location_id, 'forms', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('form_edit');
  if p_name is null or char_length(btrim(p_name)) not between 1 and 100 then
    raise exception 'a name needs 1 to 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  begin
    if p_template_id is null then
      if p_kind is null or p_kind not in ('checklist', 'incident', 'daily_log') then
        raise exception 'invalid kind' using errcode = 'invalid_parameter_value';
      end if;
      insert into public.form_templates (organization_id, location_id, kind, name, created_by_person_id)
      values (p_organization_id, p_location_id, p_kind, btrim(p_name), public.current_person_id(p_organization_id))
      returning * into v_t;
    else
      select * into v_t from public.form_templates t where t.id = p_template_id for update;
      if v_t.name is distinct from btrim(p_name) then
        update public.form_templates t set name = btrim(p_name) where t.id = v_t.id returning * into v_t;
      end if;
    end if;
  exception when unique_violation then
    raise exception 'a form with that name already exists' using errcode = 'invalid_parameter_value';
  end;
  return v_t.id;
end;
$$;

-- Save the fields of a form's draft: update the draft, or start a new one (next
-- version number) when the form has none. p_fields may be '[]' (an empty draft);
-- otherwise it must pass private.validate_form_fields. Returns the draft's id.
create function public.save_form_draft(p_template_id uuid, p_fields jsonb)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t public.form_templates%rowtype;
  v_v public.form_template_versions%rowtype;
  v_problem text;
begin
  v_t := private.lock_form_for_admin(p_template_id);
  perform private.enforce_write_limit('form_edit');
  if v_t.archived_at is not null then
    raise exception 'this form is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_fields is null then
    raise exception 'invalid form fields' using errcode = 'invalid_parameter_value', detail = 'fields must be a list';
  end if;
  if p_fields <> '[]'::jsonb then
    v_problem := private.form_fields_problem(p_fields);
    if v_problem is not null then
      raise exception 'invalid form fields' using errcode = 'invalid_parameter_value', detail = v_problem;
    end if;
  end if;
  select * into v_v from public.form_template_versions v
  where v.template_id = v_t.id and v.organization_id = v_t.organization_id and v.status = 'draft'
  for update;
  if found then
    if v_v.fields is distinct from p_fields then
      update public.form_template_versions v set fields = p_fields where v.id = v_v.id;
    end if;
    return v_v.id;
  end if;
  insert into public.form_template_versions (organization_id, template_id, version, fields, created_by_person_id)
  values (v_t.organization_id, v_t.id,
          coalesce((select max(v.version) from public.form_template_versions v where v.template_id = v_t.id), 0) + 1,
          p_fields, public.current_person_id(v_t.organization_id))
  returning * into v_v;
  return v_v.id;
end;
$$;

-- Publish the form's draft. It becomes immutable; the next save starts a new draft.
-- Returns the published version's id.
create function public.publish_form_draft(p_template_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t public.form_templates%rowtype;
  v_v public.form_template_versions%rowtype;
begin
  v_t := private.lock_form_for_admin(p_template_id);
  perform private.enforce_write_limit('form_publish');
  if v_t.archived_at is not null then
    raise exception 'this form is archived' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_v from public.form_template_versions v
  where v.template_id = v_t.id and v.organization_id = v_t.organization_id and v.status = 'draft'
  for update;
  if not found then
    raise exception 'there is no draft to publish' using errcode = 'invalid_parameter_value';
  end if;
  if v_v.fields = '[]'::jsonb then
    raise exception 'a form needs at least one field' using errcode = 'invalid_parameter_value';
  end if;
  update public.form_template_versions v
  set status = 'published', published_at = now(), published_by_person_id = public.current_person_id(v_t.organization_id)
  where v.id = v_v.id;
  return v_v.id;
end;
$$;

-- Archive (or restore) a form. An archived form gets no new runs, drafts or
-- assignments; what was filled in on it stays.
create function public.archive_form_template(p_template_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t public.form_templates%rowtype;
begin
  v_t := private.lock_form_for_admin(p_template_id);
  perform private.enforce_write_limit('form_edit');
  begin
    update public.form_templates t
    set archived_at = case when coalesce(p_archived, true) then coalesce(t.archived_at, now()) end
    where t.id = v_t.id;
  exception when unique_violation then
    raise exception 'a form with that name already exists' using errcode = 'invalid_parameter_value';
  end;
end;
$$;

-- ===========================================================================
-- Checklists
-- ===========================================================================

-- The newest published version of a checklist form that is not archived, or null.
create function private.current_checklist_version(p_organization_id uuid, p_template_id uuid)
returns public.form_template_versions
language sql
stable
security definer
set search_path = ''
as $$
  select v.* from public.form_template_versions v
  join public.form_templates t on t.id = v.template_id and t.organization_id = v.organization_id
  where v.template_id = p_template_id and v.organization_id = p_organization_id and v.status = 'published'
    and t.kind = 'checklist' and t.archived_at is null
  order by v.version desc
  limit 1
$$;
revoke all on function private.current_checklist_version(uuid, uuid) from public, anon, authenticated;

-- Create (p_assignment_id null) or change an assignment. checklists = admin at the
-- location. The form must be a checklist of the organization, organization-wide or at
-- this location, not archived, with a published version. The space must be an active
-- space of the location; the job title an active title of the organization. The
-- location never changes. When the form, space, days, time or window change, runs
-- that have not opened yet are removed (the generator makes new ones); runs already
-- open stay as they were.
create function public.save_checklist_assignment(
  p_organization_id uuid, p_location_id uuid, p_template_id uuid, p_days_of_week integer[], p_due_time time,
  p_window_minutes integer, p_space_id uuid default null, p_job_title_id uuid default null,
  p_assignment_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_a public.checklist_assignments%rowtype;
  v_t public.form_templates%rowtype;
  v_days smallint[];
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_assignment_id is not null then
    select * into v_a from public.checklist_assignments a where a.id = p_assignment_id;
    if not found or v_a.organization_id is distinct from p_organization_id
       or public.has_permission(v_a.organization_id, v_a.location_id, 'checklists', 'admin') is not true then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    if v_a.location_id is distinct from p_location_id then
      raise exception 'the location of an assignment cannot change' using errcode = 'invalid_parameter_value';
    end if;
  elsif p_organization_id is null or p_location_id is null
        or public.has_permission(p_organization_id, p_location_id, 'checklists', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('checklist_config');
  select * into v_t from public.form_templates t
  where t.id = p_template_id and t.organization_id = p_organization_id
    and (t.location_id is null or t.location_id = p_location_id)
  for share;
  if not found or v_t.kind <> 'checklist' then
    raise exception 'unknown checklist at this location' using errcode = 'invalid_parameter_value';
  end if;
  if v_t.archived_at is not null then
    raise exception 'this form is archived' using errcode = 'invalid_parameter_value';
  end if;
  if (private.current_checklist_version(p_organization_id, v_t.id)).id is null then
    raise exception 'publish the checklist first' using errcode = 'invalid_parameter_value';
  end if;
  if p_days_of_week is null or exists (select 1 from unnest(p_days_of_week) d where d is null or d not between 1 and 7) then
    raise exception 'invalid days' using errcode = 'invalid_parameter_value';
  end if;
  select array_agg(distinct d::smallint order by d::smallint) into v_days from unnest(p_days_of_week) d;
  if v_days is null then
    raise exception 'invalid days' using errcode = 'invalid_parameter_value';
  end if;
  if p_due_time is null then
    raise exception 'a checklist needs a due time' using errcode = 'invalid_parameter_value';
  end if;
  if p_window_minutes is null or p_window_minutes not between 15 and 1440 then
    raise exception 'the window is 15 minutes to 24 hours' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is not null and not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = p_organization_id and s.location_id = p_location_id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_job_title_id is not null and not exists (
       select 1 from public.job_titles j
       where j.id = p_job_title_id and j.organization_id = p_organization_id and j.archived_at is null) then
    raise exception 'unknown job title' using errcode = 'invalid_parameter_value';
  end if;
  if p_assignment_id is null then
    insert into public.checklist_assignments (organization_id, location_id, template_id, space_id, days_of_week, due_time,
                                              window_minutes, job_title_id, created_by_person_id)
    values (p_organization_id, p_location_id, v_t.id, p_space_id, v_days, p_due_time, p_window_minutes, p_job_title_id,
            public.current_person_id(p_organization_id))
    returning * into v_a;
    return v_a.id;
  end if;
  select * into v_a from public.checklist_assignments a where a.id = p_assignment_id for update;
  if v_a.archived_at is not null then
    raise exception 'this assignment is archived' using errcode = 'invalid_parameter_value';
  end if;
  if (v_a.template_id, v_a.space_id, v_a.days_of_week, v_a.due_time, v_a.window_minutes)
     is distinct from (v_t.id, p_space_id, v_days, p_due_time, p_window_minutes) then
    delete from public.checklist_runs r
    where r.assignment_id = v_a.id and r.organization_id = v_a.organization_id
      and r.status = 'open' and r.opens_at > now();
  end if;
  update public.checklist_assignments a
  set template_id = v_t.id, space_id = p_space_id, days_of_week = v_days, due_time = p_due_time,
      window_minutes = p_window_minutes, job_title_id = p_job_title_id
  where a.id = v_a.id
    and (a.template_id, a.space_id, a.days_of_week, a.due_time, a.window_minutes, a.job_title_id)
        is distinct from (v_t.id, p_space_id, v_days, p_due_time, p_window_minutes, p_job_title_id);
  return v_a.id;
end;
$$;

-- Archive (or restore) an assignment. Archiving removes its runs that have not
-- opened yet; runs already open stay (and are completed or missed as usual).
create function public.archive_checklist_assignment(p_assignment_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_a public.checklist_assignments%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_a from public.checklist_assignments a where a.id = p_assignment_id;
  if not found or public.has_permission(v_a.organization_id, v_a.location_id, 'checklists', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('checklist_config');
  select * into v_a from public.checklist_assignments a where a.id = p_assignment_id for update;
  update public.checklist_assignments a
  set archived_at = case when coalesce(p_archived, true) then coalesce(a.archived_at, now()) end
  where a.id = v_a.id;
  if coalesce(p_archived, true) then
    delete from public.checklist_runs r
    where r.assignment_id = v_a.id and r.organization_id = v_a.organization_id
      and r.status = 'open' and r.opens_at > now();
  end if;
end;
$$;

-- Fill in a checklist, once. Either a scheduled run (p_run_id) or on the spot
-- (p_template_id + p_location_id, optional p_space_id; uses the newest published
-- version). checklists >= edit at the location. Answers are checked against the
-- run's version (private.validate_form_answers). A scheduled run can be filled in
-- from opens_at until due_at; after that it is missed.
-- p_client_submission_id: the app's id for this submission. The same person
-- sending the same id again gets the run back (no second run, no second event).
-- Emits checklist.completed, and checklist.item_failed for each pass_fail field
-- answered "fail" whose fail_creates_task is true (in form order, at most 20).
create function public.submit_checklist_run(
  p_answers jsonb, p_run_id uuid default null, p_template_id uuid default null, p_location_id uuid default null,
  p_space_id uuid default null, p_client_submission_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.checklist_runs%rowtype;
  v_t public.form_templates%rowtype;
  v_v public.form_template_versions%rowtype;
  v_org uuid;
  v_loc uuid;
  v_me uuid;
  v_prev public.checklist_runs%rowtype;
  v_problem text;
  v_failed text[];
  v_task_keys text[];
  v_k text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if (p_run_id is null) = (p_template_id is null) then
    raise exception 'choose a scheduled checklist or a checklist form' using errcode = 'invalid_parameter_value';
  end if;
  if p_run_id is not null then
    select * into v_r from public.checklist_runs r where r.id = p_run_id;
    if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'checklists', 'edit') is not true then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    v_org := v_r.organization_id;
    v_loc := v_r.location_id;
  else
    select * into v_t from public.form_templates t where t.id = p_template_id;
    if not found or p_location_id is null
       or (v_t.location_id is not null and v_t.location_id <> p_location_id)
       or public.has_permission(v_t.organization_id, p_location_id, 'checklists', 'edit') is not true
       or (v_t.kind <> 'checklist'
           and public.has_permission(v_t.organization_id, p_location_id, 'forms', 'view') is not true) then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    v_org := v_t.organization_id;
    v_loc := p_location_id;
  end if;
  v_me := public.current_person_id(v_org);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;

  -- An offline retry: the same person and the same submission id.
  if p_client_submission_id is not null then
    select * into v_prev from public.checklist_runs r
    where r.completed_by_person_id = v_me and r.client_submission_id = p_client_submission_id;
    if found then
      if (p_run_id is not null and v_prev.id = p_run_id)
         or (p_run_id is null and v_prev.assignment_id is null and v_prev.location_id = v_loc
             and exists (select 1 from public.form_template_versions v
                         where v.id = v_prev.template_version_id and v.template_id = p_template_id)) then
        return v_prev.id;
      end if;
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
  end if;

  perform private.enforce_write_limit('checklist_submit');
  if p_run_id is not null then
    select * into v_r from public.checklist_runs r where r.id = p_run_id for update;
    if v_r.status = 'completed' then
      raise exception 'this checklist is already done' using errcode = 'invalid_parameter_value';
    elsif v_r.status = 'missed' then
      raise exception 'this checklist was missed' using errcode = 'invalid_parameter_value';
    end if;
    if now() < v_r.opens_at then
      raise exception 'this checklist is not open yet' using errcode = 'invalid_parameter_value';
    end if;
    if now() > v_r.due_at then
      raise exception 'this checklist is closed' using errcode = 'invalid_parameter_value';
    end if;
    select * into v_v from public.form_template_versions v where v.id = v_r.template_version_id;
  else
    if v_t.kind <> 'checklist' then
      raise exception 'that form is not a checklist' using errcode = 'invalid_parameter_value';
    end if;
    if v_t.archived_at is not null then
      raise exception 'this form is archived' using errcode = 'invalid_parameter_value';
    end if;
    v_v := private.current_checklist_version(v_org, v_t.id);
    if v_v.id is null then
      raise exception 'this checklist is not published yet' using errcode = 'invalid_parameter_value';
    end if;
    if p_space_id is not null and not exists (
         select 1 from public.spaces s
         where s.id = p_space_id and s.organization_id = v_org and s.location_id = v_loc and s.archived_at is null) then
      raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
    end if;
  end if;

  v_problem := private.form_answers_problem(v_v.fields, p_answers);
  if v_problem is not null then
    raise exception 'some answers are not valid' using errcode = 'invalid_parameter_value', detail = v_problem;
  end if;
  select coalesce(array_agg(e.f ->> 'key' order by e.ord), '{}'),
         coalesce(array_agg(e.f ->> 'key' order by e.ord)
                    filter (where coalesce((e.f ->> 'fail_creates_task')::boolean, false)), '{}')
    into v_failed, v_task_keys
  from jsonb_array_elements(v_v.fields) with ordinality e (f, ord)
  where e.f ->> 'type' = 'pass_fail' and p_answers ->> (e.f ->> 'key') = 'fail';

  begin
    if p_run_id is not null then
      update public.checklist_runs r
      set status = 'completed', answers = p_answers, failed_keys = v_failed, completed_by_person_id = v_me,
          completed_at = now(), client_submission_id = p_client_submission_id
      where r.id = v_r.id
      returning * into v_r;
    else
      insert into public.checklist_runs (organization_id, location_id, template_version_id, space_id, status, answers,
                                         failed_keys, completed_by_person_id, completed_at, client_submission_id)
      values (v_org, v_loc, v_v.id, p_space_id, 'completed', p_answers, v_failed, v_me, now(), p_client_submission_id)
      returning * into v_r;
    end if;
  exception when unique_violation then
    -- A concurrent retry with the same submission id won.
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  perform private.emit_event(
    v_r.organization_id, v_r.location_id, 'checklist.completed', 'checklist_runs', v_r.id,
    jsonb_build_object(
      'run_id', v_r.id, 'template_id', v_v.template_id, 'template_version_id', v_v.id,
      'assignment_id', v_r.assignment_id, 'location_id', v_r.location_id, 'space_id', v_r.space_id,
      'due_at', v_r.due_at, 'anchor_at', v_r.completed_at, 'failed_count', cardinality(v_failed),
      'completed_by_person_id', v_me));
  foreach v_k in array v_task_keys[1:private.max_failed_item_events()] loop
    perform private.emit_event(
      v_r.organization_id, v_r.location_id, 'checklist.item_failed', 'checklist_runs', v_r.id,
      jsonb_build_object(
        'run_id', v_r.id, 'template_id', v_v.template_id, 'location_id', v_r.location_id,
        'space_id', v_r.space_id, 'item_key', v_k, 'anchor_at', v_r.completed_at));
  end loop;
  return v_r.id;
end;
$$;

revoke all on function
  public.set_location_module(uuid, text, boolean),
  public.save_form_template(uuid, uuid, text, text, uuid),
  public.save_form_draft(uuid, jsonb),
  public.publish_form_draft(uuid),
  public.archive_form_template(uuid, boolean),
  public.save_checklist_assignment(uuid, uuid, uuid, integer[], time, integer, uuid, uuid, uuid),
  public.archive_checklist_assignment(uuid, boolean),
  public.submit_checklist_run(jsonb, uuid, uuid, uuid, uuid, uuid)
from public, anon, authenticated;
grant execute on function
  public.set_location_module(uuid, text, boolean),
  public.save_form_template(uuid, uuid, text, text, uuid),
  public.save_form_draft(uuid, jsonb),
  public.publish_form_draft(uuid),
  public.archive_form_template(uuid, boolean),
  public.save_checklist_assignment(uuid, uuid, uuid, integer[], time, integer, uuid, uuid, uuid),
  public.archive_checklist_assignment(uuid, boolean),
  public.submit_checklist_run(jsonb, uuid, uuid, uuid, uuid, uuid)
to authenticated, service_role;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a sub)
-- ===========================================================================

-- Make the scheduled runs due in (now, now + p_horizon_hours] (1 to 168 hours) for
-- every active assignment whose location is active, whose checklist form is active
-- and published, and where the checklists module is on. Due times are the local wall
-- time on each local date in the location's time zone (a time that does not exist on
-- a spring-forward day lands one hour later; an ambiguous one picks one instant, the
-- same every time). Each run uses the newest published version at that moment.
-- Idempotent: unique (assignment_id, due_at); safe to run concurrently. Returns the
-- number of runs made.
create function public.generate_checklist_runs(p_horizon_hours integer default 24)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_n integer;
  v_until timestamptz;
begin
  perform private.assert_service_caller();
  if p_horizon_hours is null or p_horizon_hours not between 1 and 168 then
    raise exception 'invalid horizon' using errcode = 'invalid_parameter_value';
  end if;
  v_until := now() + make_interval(hours => p_horizon_hours);
  insert into public.checklist_runs (organization_id, location_id, assignment_id, template_version_id, space_id, due_at,
                                     opens_at, status)
  select s.organization_id, s.location_id, s.id, s.version_id, s.space_id, s.due_at,
         s.due_at - make_interval(mins => s.window_minutes), 'open'
  from (
    select a.organization_id, a.location_id, a.id, a.space_id, a.window_minutes, v.id as version_id,
           ((d.d)::date::timestamp + a.due_time) at time zone l.timezone as due_at
    from public.checklist_assignments a
    join public.locations l on l.id = a.location_id and l.organization_id = a.organization_id and l.archived_at is null
    join public.form_templates t on t.id = a.template_id and t.organization_id = a.organization_id
      and t.kind = 'checklist' and t.archived_at is null
    cross join lateral (
      select x.id from public.form_template_versions x
      where x.template_id = t.id and x.organization_id = t.organization_id and x.status = 'published'
      order by x.version desc limit 1) v
    cross join lateral generate_series(((now() at time zone l.timezone)::date - 1)::timestamp,
                                       ((v_until at time zone l.timezone)::date + 1)::timestamp,
                                       interval '1 day') d (d)
    where a.archived_at is null
      and private.module_enabled_at(a.location_id, 'checklists')
      and extract(isodow from d.d)::smallint = any (a.days_of_week)
  ) s
  where s.due_at > now() and s.due_at <= v_until
  on conflict (assignment_id, due_at) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;

-- Mark open scheduled runs whose due time has passed as missed (at most 5,000 per
-- call, oldest first; SKIP LOCKED, so a submission in progress is left alone and
-- decides). Idempotent. No event. Returns the number marked.
create function public.mark_missed_checklist_runs()
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_n integer;
begin
  perform private.assert_service_caller();
  update public.checklist_runs r set status = 'missed', missed_at = now()
  where r.id in (select x.id from public.checklist_runs x
                 where x.status = 'open' and x.due_at < now()
                 order by x.due_at
                 limit 5000
                 for update skip locked)
    and r.status = 'open';
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;

revoke all on function
  public.generate_checklist_runs(integer),
  public.mark_missed_checklist_runs()
from public, anon, authenticated;
grant execute on function
  public.generate_checklist_runs(integer),
  public.mark_missed_checklist_runs()
to service_role;

-- ===========================================================================
-- Job schedule (20261207000100, ADR-0007): a fifth job for /api/cron/checklists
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
    jsonb_build_object('name', 'rec-reports-checklists',            'schedule', '4-59/15 * * * *', 'path', '/api/cron/checklists')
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
