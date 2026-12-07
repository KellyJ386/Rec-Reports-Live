-- Phase 4a security review fixes (forms and checklists). 20261208000100 may already be
-- shared, so it is not edited; everything here replaces or adds to it. See docs/SECURITY.md
-- "Phase 4a review fixes (20261208000200)" for the behaviour each item gives.
--
--   M1  task-engine flood: checklist.item_failed is capped at 60 and checklist.completed at
--       200 per location per clock hour (same mechanism as shift.opened in 20261113000200).
--       The run still saves; an event over the cap is simply not emitted and the run says so
--       (checklist_runs.events_capped). Ad hoc submissions also have their own lower write
--       limit, checklist_adhoc: 30 per 10 minutes per person (on top of checklist_submit).
--   M2  a location-level admin could hide a module's data at their location: only an
--       organization-scope locations_spaces admin (or a platform admin) may turn a module
--       OFF; a locations_spaces admin at the location may only turn one back ON.
--   M3  unbounded generator: at most 300 active checklist assignments per location (counted
--       under a per-location advisory lock when one is created or restored);
--       generate_checklist_runs works in batches of 200 assignments and writes at most 5,000
--       runs per call (the next call carries on); it skips archived spaces (L6), archived
--       assignments, archived forms and archived locations.
--   L1  duplicate runs: a change of locations.timezone deletes that location's runs that
--       have not opened yet (trigger); save_checklist_assignment locks the assignment row
--       FOR UPDATE before it reads anything; the generator takes FOR SHARE SKIP LOCKED on
--       each batch of assignments (and their location and form) before it reads their
--       schedule, so a concurrent save, time zone change or publish cannot leave runs on
--       the old schedule or version.
--   L2  stale versions: publish_form_draft deletes the form's runs that have not opened yet,
--       so the generator recreates them on the new version.
--   L3  retries: a concurrent retry with the same client_submission_id by the same person for
--       the same target returns the existing run id instead of an error; a
--       client_submission_id is required for a checklist filled in on the spot.
--   L4  item keys are admin-chosen (pattern-limited) and appear in events: documented only.
--   L5  service_role loses SELECT on the five Phase 4a tables (the cron calls only the two
--       worker RPCs, which are SECURITY DEFINER; nothing in src/ reads them as service_role).
--   L6  see M3 (archived spaces get no runs).
--   NEW late submissions (product decision): a scheduled run may be submitted up to 60
--       minutes after due_at; it is saved with completed_late = true. The missed sweep marks
--       a run missed only after due_at + 60 minutes. The window before due_at is unchanged.

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261208000100, every earlier row kept, checklist_adhoc added (M1).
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
    ('checklist_adhoc', 30,   600)    -- submit_checklist_run on the spot: 30 per 10 minutes (on top of checklist_submit)
$$;

-- At most this many checklist.item_failed events per location per clock hour (M1).
create function private.max_checklist_item_failed_per_hour()
returns integer
language sql
immutable
set search_path = ''
as $$ select 60 $$;

-- At most this many checklist.completed events per location per clock hour (M1).
create function private.max_checklist_completed_per_hour()
returns integer
language sql
immutable
set search_path = ''
as $$ select 200 $$;

-- At most this many active (not archived) checklist assignments per location (M3).
create function private.max_checklist_assignments_per_location()
returns integer
language sql
immutable
set search_path = ''
as $$ select 300 $$;

-- Assignments the generator reads per batch, and the most runs it writes per call (M3).
create function private.checklist_generator_batch()
returns integer
language sql
immutable
set search_path = ''
as $$ select 200 $$;

create function private.max_generated_checklist_runs()
returns integer
language sql
immutable
set search_path = ''
as $$ select 5000 $$;

-- Minutes after due_at a scheduled run can still be submitted (late); then it is missed.
create function private.checklist_late_minutes()
returns integer
language sql
immutable
set search_path = ''
as $$ select 60 $$;

revoke all on function
  private.max_checklist_item_failed_per_hour(),
  private.max_checklist_completed_per_hour(),
  private.max_checklist_assignments_per_location(),
  private.checklist_generator_batch(),
  private.max_generated_checklist_runs(),
  private.checklist_late_minutes()
from public, anon, authenticated;

-- ===========================================================================
-- checklist_runs: late submissions and capped events
-- ===========================================================================
alter table public.checklist_runs
  add column completed_late boolean not null default false,
  add column events_capped boolean not null default false,
  add constraint checklist_runs_late_only_completed check (status = 'completed' or not completed_late),
  add constraint checklist_runs_late_only_scheduled check (not completed_late or assignment_id is not null),
  add constraint checklist_runs_capped_only_completed check (status = 'completed' or not events_capped);

comment on column public.checklist_runs.completed_late is
  'Submitted after due_at (within private.checklist_late_minutes()). Scheduled runs only.';
comment on column public.checklist_runs.events_capped is
  'At least one checklist event of this run was not emitted because the location reached its hourly cap.';

-- ===========================================================================
-- L5: service_role reads none of the Phase 4a tables directly
-- ===========================================================================
revoke select on table public.location_modules, public.form_templates, public.form_template_versions,
  public.checklist_assignments, public.checklist_runs
from service_role;

-- ===========================================================================
-- M2: only an organization-scope admin turns a module off
-- ===========================================================================

-- Same signature as 20261208000100. Who may call is unchanged (an organization-scope
-- locations_spaces admin, or a locations_spaces admin at the location; platform admins pass
-- has_permission). Turning a module OFF needs the organization-scope admin (or a platform
-- admin); a location admin may only turn one back ON.
create or replace function public.set_location_module(p_location_id uuid, p_module_key text, p_enabled boolean)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_org_admin boolean;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_org_admin := coalesce(public.has_permission(v_l.organization_id, null, 'locations_spaces', 'admin'), false);
  if not v_org_admin
     and public.has_permission(v_l.organization_id, v_l.id, 'locations_spaces', 'admin') is not true then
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
  if not p_enabled and not v_org_admin then
    raise exception 'only an organization admin can turn a module off' using errcode = 'insufficient_privilege';
  end if;
  insert into public.location_modules (organization_id, location_id, module_key, enabled, updated_by_person_id)
  values (v_l.organization_id, v_l.id, p_module_key, p_enabled, public.current_person_id(v_l.organization_id))
  on conflict (location_id, module_key) do update
    set enabled = excluded.enabled, updated_by_person_id = excluded.updated_by_person_id
    where public.location_modules.enabled is distinct from excluded.enabled;
end;
$$;

-- ===========================================================================
-- L2: publishing a new version moves the runs that have not opened yet onto it
-- ===========================================================================

-- Same signature as 20261208000100, plus: the form's scheduled runs that have not opened
-- yet are deleted, and the generator recreates them on the new version.
create or replace function public.publish_form_draft(p_template_id uuid)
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
  if v_t.kind = 'checklist' then
    delete from public.checklist_runs r
    where r.organization_id = v_t.organization_id
      and r.assignment_id is not null and r.status = 'open' and r.opens_at > now()
      and r.template_version_id in (select v.id from public.form_template_versions v
                                    where v.template_id = v_t.id and v.organization_id = v_t.organization_id);
  end if;
  return v_v.id;
end;
$$;

-- ===========================================================================
-- M3: at most 300 active assignments per location
-- ===========================================================================

-- Take the per-location assignment lock and refuse when p_adding more active assignments
-- would pass the cap. Returns the current count.
create function private.lock_location_checklist_assignments(p_location_id uuid, p_adding integer)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_n integer;
begin
  perform pg_advisory_xact_lock(hashtextextended('checklists:location:' || p_location_id::text, 0));
  select count(*) into v_n from public.checklist_assignments a
  where a.location_id = p_location_id and a.archived_at is null;
  if v_n + coalesce(p_adding, 0) > private.max_checklist_assignments_per_location() then
    raise exception 'a location holds at most 300 checklist assignments'
      using errcode = 'check_violation', detail = 'too_many_assignments';
  end if;
  return v_n;
end;
$$;
revoke all on function private.lock_location_checklist_assignments(uuid, integer) from public, anon, authenticated;

-- Same signature and checks as 20261208000100, plus: an existing assignment is locked
-- FOR UPDATE before anything else is read (L1), and a new one counts against the
-- per-location cap (M3).
create or replace function public.save_checklist_assignment(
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
  if p_assignment_id is not null then
    -- L1: hold the row from here on; the generator skips it until this commits.
    select * into v_a from public.checklist_assignments a where a.id = p_assignment_id for update;
    if v_a.archived_at is not null then
      raise exception 'this assignment is archived' using errcode = 'invalid_parameter_value';
    end if;
  end if;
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
    perform private.lock_location_checklist_assignments(p_location_id, 1);
    insert into public.checklist_assignments (organization_id, location_id, template_id, space_id, days_of_week, due_time,
                                              window_minutes, job_title_id, created_by_person_id)
    values (p_organization_id, p_location_id, v_t.id, p_space_id, v_days, p_due_time, p_window_minutes, p_job_title_id,
            public.current_person_id(p_organization_id))
    returning * into v_a;
    return v_a.id;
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

-- Same signature as 20261208000100, plus: restoring an archived assignment counts against
-- the per-location cap (M3).
create or replace function public.archive_checklist_assignment(p_assignment_id uuid, p_archived boolean default true)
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
  if not coalesce(p_archived, true) and v_a.archived_at is not null then
    perform private.lock_location_checklist_assignments(v_a.location_id, 1);
  end if;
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

-- ===========================================================================
-- L1: a new time zone drops the runs that have not opened yet
-- ===========================================================================
create function private.tg_location_timezone_checklist_runs()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.timezone is distinct from old.timezone then
    delete from public.checklist_runs r
    where r.location_id = new.id and r.organization_id = new.organization_id
      and r.assignment_id is not null and r.status = 'open' and r.opens_at > now();
  end if;
  return null;
end;
$$;
revoke all on function private.tg_location_timezone_checklist_runs() from public, anon, authenticated;
create trigger locations_timezone_checklist_runs after update of timezone on public.locations
  for each row execute function private.tg_location_timezone_checklist_runs();

-- ===========================================================================
-- Submissions: late window, event caps, retries, ad hoc limit
-- ===========================================================================

-- The run an earlier submission by p_person with p_client_submission_id made, when that
-- submission was for the same target (the same scheduled run, or the same form on the spot
-- at the same location). Null when there is none. Raises when the id was used for another
-- target. Reads only.
create function private.checklist_submission_replay(
  p_person_id uuid, p_client_submission_id uuid, p_run_id uuid, p_template_id uuid, p_location_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.checklist_runs%rowtype;
begin
  if p_person_id is null or p_client_submission_id is null then
    return null;
  end if;
  select * into v_prev from public.checklist_runs r
  where r.completed_by_person_id = p_person_id and r.client_submission_id = p_client_submission_id;
  if not found then
    return null;
  end if;
  if (p_run_id is not null and v_prev.id = p_run_id)
     or (p_run_id is null and v_prev.assignment_id is null and v_prev.location_id = p_location_id
         and exists (select 1 from public.form_template_versions v
                     where v.id = v_prev.template_version_id and v.template_id = p_template_id)) then
    return v_prev.id;
  end if;
  raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
end;
$$;
revoke all on function private.checklist_submission_replay(uuid, uuid, uuid, uuid, uuid) from public, anon, authenticated;

-- Same signature as 20261208000100. Changes:
--   * on the spot (p_template_id) needs p_client_submission_id (L3) and also charges the
--     checklist_adhoc write limit (M1);
--   * a scheduled run can be submitted from opens_at until due_at + 60 minutes; after due_at
--     it is saved with completed_late = true (new decision);
--   * a concurrent retry (same person, same submission id, same target) returns the run the
--     first one made, also when it loses the race on the run lock or the unique key (L3);
--   * checklist.completed and checklist.item_failed are capped per location per clock hour;
--     an event over the cap is not emitted and the run gets events_capped = true (M1). The
--     cap counters are taken in the same block as the write, so a refused write uses none.
create or replace function public.submit_checklist_run(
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
  v_prev uuid;
  v_problem text;
  v_failed text[];
  v_task_keys text[];
  v_emit_keys text[] := '{}';
  v_emit_completed boolean := false;
  v_capped boolean := false;
  v_late boolean := false;
  v_cap_key text;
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
  if p_run_id is null and p_client_submission_id is null then
    raise exception 'a checklist filled in on the spot needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  -- An offline retry: the same person and the same submission id.
  v_prev := private.checklist_submission_replay(v_me, p_client_submission_id, p_run_id, p_template_id, v_loc);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('checklist_submit');
  if p_run_id is null then
    perform private.enforce_write_limit('checklist_adhoc');
  end if;
  if p_run_id is not null then
    select * into v_r from public.checklist_runs r where r.id = p_run_id for update;
    if v_r.status = 'completed' then
      -- A concurrent retry that waited for the lock: the first one is the answer (L3).
      if p_client_submission_id is not null and v_r.completed_by_person_id = v_me
         and v_r.client_submission_id = p_client_submission_id then
        return v_r.id;
      end if;
      raise exception 'this checklist is already done' using errcode = 'invalid_parameter_value';
    elsif v_r.status = 'missed' then
      raise exception 'this checklist was missed' using errcode = 'invalid_parameter_value';
    end if;
    if now() < v_r.opens_at then
      raise exception 'this checklist is not open yet' using errcode = 'invalid_parameter_value';
    end if;
    if now() > v_r.due_at + make_interval(mins => private.checklist_late_minutes()) then
      raise exception 'this checklist is closed' using errcode = 'invalid_parameter_value';
    end if;
    v_late := now() > v_r.due_at;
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

  v_cap_key := v_org::text || ':' || v_loc::text;
  begin
    -- M1: the hourly caps of the location. Counted here so that a write that fails below
    -- rolls the counters back with it.
    v_emit_completed := public.consume_rate_limit('checklists.completed', v_cap_key,
                                                  private.max_checklist_completed_per_hour(), 3600);
    foreach v_k in array v_task_keys[1:private.max_failed_item_events()] loop
      if public.consume_rate_limit('checklists.item_failed', v_cap_key,
                                   private.max_checklist_item_failed_per_hour(), 3600) then
        v_emit_keys := v_emit_keys || v_k;
      else
        v_capped := true;
        exit;
      end if;
    end loop;
    v_capped := v_capped or not v_emit_completed;

    if p_run_id is not null then
      update public.checklist_runs r
      set status = 'completed', answers = p_answers, failed_keys = v_failed, completed_by_person_id = v_me,
          completed_at = now(), client_submission_id = p_client_submission_id, completed_late = v_late,
          events_capped = v_capped
      where r.id = v_r.id
      returning * into v_r;
    else
      insert into public.checklist_runs (organization_id, location_id, template_version_id, space_id, status, answers,
                                         failed_keys, completed_by_person_id, completed_at, client_submission_id,
                                         events_capped)
      values (v_org, v_loc, v_v.id, p_space_id, 'completed', p_answers, v_failed, v_me, now(), p_client_submission_id,
              v_capped)
      returning * into v_r;
    end if;
  exception when unique_violation then
    -- A concurrent retry with the same submission id won: answer with its run when it was
    -- for the same target (L3); otherwise the id was used for something else.
    v_prev := private.checklist_submission_replay(v_me, p_client_submission_id, p_run_id, p_template_id, v_loc);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  if v_emit_completed then
    perform private.emit_event(
      v_r.organization_id, v_r.location_id, 'checklist.completed', 'checklist_runs', v_r.id,
      jsonb_build_object(
        'run_id', v_r.id, 'template_id', v_v.template_id, 'template_version_id', v_v.id,
        'assignment_id', v_r.assignment_id, 'location_id', v_r.location_id, 'space_id', v_r.space_id,
        'due_at', v_r.due_at, 'anchor_at', v_r.completed_at, 'failed_count', cardinality(v_failed),
        'completed_by_person_id', v_me));
  end if;
  foreach v_k in array v_emit_keys loop
    perform private.emit_event(
      v_r.organization_id, v_r.location_id, 'checklist.item_failed', 'checklist_runs', v_r.id,
      jsonb_build_object(
        'run_id', v_r.id, 'template_id', v_v.template_id, 'location_id', v_r.location_id,
        'space_id', v_r.space_id, 'item_key', v_k, 'anchor_at', v_r.completed_at));
  end loop;
  return v_r.id;
end;
$$;

-- ===========================================================================
-- Worker functions
-- ===========================================================================

-- Same signature and result as 20261208000100. Now (M3, L1, L6):
--   * assignments are read in batches of 200 (by id); each batch is locked FOR SHARE SKIP
--     LOCKED with its location and form before the runs are computed, so the runs follow
--     the committed schedule, time zone and version (one being changed is skipped and
--     picked up on the next call);
--   * at most 5,000 runs are written per call, soonest due first within a batch; runs that
--     already exist are left out before the limit, so the next call carries on;
--   * an assignment whose space is archived gets no runs (nor does an archived assignment,
--     form or location, or a location where checklists is off).
create or replace function public.generate_checklist_runs(p_horizon_hours integer default 24)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_n integer;
  v_total integer := 0;
  v_until timestamptz;
  v_last uuid := '00000000-0000-0000-0000-000000000000';
  v_ids uuid[];
  v_batch integer := private.checklist_generator_batch();
  v_cap integer := private.max_generated_checklist_runs();
  v_scan uuid[];
begin
  perform private.assert_service_caller();
  if p_horizon_hours is null or p_horizon_hours not between 1 and 168 then
    raise exception 'invalid horizon' using errcode = 'invalid_parameter_value';
  end if;
  v_until := now() + make_interval(hours => p_horizon_hours);
  loop
    exit when v_total >= v_cap;
    -- The next batch of active assignments by id, then lock the ones to work on (with their
    -- location and form); whatever a concurrent change holds is skipped until the next call.
    select array_agg(x.id order by x.id) into v_scan from (
      select a.id from public.checklist_assignments a
      where a.archived_at is null and a.id > v_last
      order by a.id
      limit v_batch) x;
    exit when v_scan is null;
    v_last := v_scan[cardinality(v_scan)];
    select array_agg(x.id) into v_ids from (
      select a.id
      from public.checklist_assignments a
      join public.locations l on l.id = a.location_id and l.organization_id = a.organization_id
      join public.form_templates t on t.id = a.template_id and t.organization_id = a.organization_id
      where a.id = any (v_scan)
        and a.archived_at is null and l.archived_at is null and t.kind = 'checklist' and t.archived_at is null
      for share of a, l, t skip locked) x;
    if v_ids is not null then
      insert into public.checklist_runs (organization_id, location_id, assignment_id, template_version_id, space_id,
                                         due_at, opens_at, status)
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
        where a.id = any (v_ids)
          and a.archived_at is null
          and (a.space_id is null or exists (
                 select 1 from public.spaces sp
                 where sp.id = a.space_id and sp.organization_id = a.organization_id and sp.archived_at is null))
          and private.module_enabled_at(a.location_id, 'checklists')
          and extract(isodow from d.d)::smallint = any (a.days_of_week)
      ) s
      where s.due_at > now() and s.due_at <= v_until
        and not exists (select 1 from public.checklist_runs r where r.assignment_id = s.id and r.due_at = s.due_at)
      order by s.due_at, s.id
      limit v_cap - v_total
      on conflict (assignment_id, due_at) do nothing;
      get diagnostics v_n = row_count;
      v_total := v_total + v_n;
    end if;
    exit when cardinality(v_scan) < v_batch;
  end loop;
  return v_total;
end;
$$;

-- Same signature as 20261208000100. A run is missed only once due_at + 60 minutes has
-- passed (late submissions); at most 5,000 per call, oldest first, SKIP LOCKED.
create or replace function public.mark_missed_checklist_runs()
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
                 where x.status = 'open'
                   and x.due_at < now() - make_interval(mins => private.checklist_late_minutes())
                 order by x.due_at
                 limit 5000
                 for update skip locked)
    and r.status = 'open';
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;
