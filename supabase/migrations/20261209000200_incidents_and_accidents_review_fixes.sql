-- Phase 4b security review fixes (incidents and accidents). 20261209000100 may already be
-- shared, so it is not edited; everything here replaces or adds to it. See docs/SECURITY.md
-- "Phase 4b review fixes (20261209000200)" for the behaviour each item gives.
--
--   M1  the reporter of an accident could read the admin's review note: transition_incident
--       refuses a note on an accident ("an accident status change has no note: add a note
--       instead"); admin commentary on an accident goes into note rows, which its reporter never
--       reads. A trigger refuses a body on any status / review row of an accident, the rows
--       written before this migration have their body moved into a note row, and the history
--       policy (can_read_incident_history, now with a "has a body" argument) gives the reporter
--       of an accident only status / review rows without a body.
--   M2  one person could use up a location's hourly event cap: per-person hourly write limits
--       below the caps, accident_hourly 3 per hour and incident_hourly 6 per hour (the 10-minute
--       limits stay). Reports saved with events_capped = true stay visible: accident_summaries
--       now returns events_capped (re-created: its result type changed).
--   M3  managers could not report accidents: the seeded manager default for accidents is edit.
--       accident_summaries still needs only view, so staff and managers at a location see the
--       time, place and status of every accident there (intended; L1).
--   M4  reads of injury details were not audited: authenticated loses SELECT on
--       incident_sensitive_details; public.get_accident_details(p_incident_id) returns the row
--       to an accidents admin at the location (aal2, through has_permission) or a platform
--       admin, and writes one audit_log row per call (action 'view', table incidents, row the
--       report, no values). audit_log.action now allows 'view'. Every other caller gets 42501
--       and no row is written.
--   L1  see M3 (documented).
--   L2  audit metadata of accidents: the audit rows of incidents, incident_history and
--       incident_parties that belong to an accident are visible only to an accidents admin at
--       the row's location (and platform admins), on top of the audit_log >= view rule.
--   L3  input: reported_to_supervisor_at must lie between a day before the accident and now
--       (+ 5 minutes); injured_age is stored through numeric, so 17.0 is accepted (17.5 is
--       refused as before, "injured_age: a whole number from 0 to 120"). employee_person_id
--       may name any non-archived person of the organization (documented).
--   L4  status churn: incident.reviewed / accident.reviewed are capped at 10 per report per
--       hour (bucket incidents.reviewed, key the report). The status change always saves.
--   L6  a wrong comment in the 070 test (test file only).
--   Messages: "nothing to change" becomes "the report already has that status"; "the note is
--       too long" becomes "a note can have at most 2,000 characters".

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261209000100, every earlier row kept, the two hourly limits added (M2).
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
    ('accident_hourly', 3,    3600)   -- submit_accident: 3 per hour (on top of incident_submit and accident_submit)
$$;

-- At most this many incident.reviewed / accident.reviewed events per report per clock hour (L4).
create function private.max_reviewed_events_per_report_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 10 $$;
revoke all on function private.max_reviewed_events_per_report_per_hour() from public, anon, authenticated;

-- ===========================================================================
-- M3: managers report accidents (seeded default view -> edit)
-- ===========================================================================
update public.role_default_permissions d set level = 'edit'::public.permission_level
from public.roles r
where d.role_id = r.id and r.organization_id is null and r.key = 'manager' and d.module_key = 'accidents'
  and d.level is distinct from 'edit'::public.permission_level;

-- ===========================================================================
-- M1: no body on a status / review row of an accident
-- ===========================================================================

-- Rows written before this migration: the body moves to a note row (which only accidents admins
-- read) and the status row keeps no body. History is append-only, so its guard is lifted for
-- this one update (no tenant can write here; the audit trigger records the change, body redacted).
insert into public.incident_history (organization_id, location_id, incident_id, kind, actor_person_id, body)
select h.organization_id, h.location_id, h.incident_id, 'note', h.actor_person_id, h.body
from public.incident_history h
join public.incidents i on i.id = h.incident_id and i.organization_id = h.organization_id
where i.kind = 'accident' and h.kind <> 'note' and h.body is not null
order by h.created_at, h.id;
alter table public.incident_history disable trigger incident_history_append_only;
update public.incident_history h set body = null
from public.incidents i
where i.id = h.incident_id and i.organization_id = h.organization_id
  and i.kind = 'accident' and h.kind <> 'note' and h.body is not null;
alter table public.incident_history enable trigger incident_history_append_only;

create function private.tg_incident_history_accident_body()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.kind <> 'note' and new.body is not null and exists (
       select 1 from public.incidents i where i.id = new.incident_id and i.kind = 'accident') then
    raise exception 'an accident status change has no note: add a note instead' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;
revoke all on function private.tg_incident_history_accident_body() from public, anon, authenticated;
create trigger incident_history_accident_body before insert on public.incident_history
  for each row execute function private.tg_incident_history_accident_body();

-- History of a report: the module's admin reads all of it. The reporter (module >= edit) reads:
--   an incident: the status changes and reviews (with the reviewer's note) and their own notes;
--   an accident: the status changes and reviews only, and only rows without a body (there are
--   none with one since this migration; the check keeps the body out of their reach regardless).
create function private.can_read_incident_history(p_incident_id uuid, p_kind text, p_actor_person_id uuid, p_has_body boolean)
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
            and case i.kind
                  when 'incident' then p_kind <> 'note' or p_actor_person_id in (select private.my_person_ids())
                  else p_kind <> 'note' and p_has_body is false
                end)
    from public.incidents i where i.id = p_incident_id), false)
$$;
revoke all on function private.can_read_incident_history(uuid, text, uuid, boolean) from public, anon, authenticated;
grant execute on function private.can_read_incident_history(uuid, text, uuid, boolean) to authenticated;

drop policy incident_history_select on public.incident_history;
create policy incident_history_select on public.incident_history for select to authenticated
  using (private.can_read_incident_history(incident_id, kind, actor_person_id, body is not null));
drop function private.can_read_incident_history(uuid, text, uuid);

-- ===========================================================================
-- M2 + L3: submit_report (same signature as 20261209000100)
-- ===========================================================================
-- Changes: the hourly per-person limit of the kind (M2); reported_to_supervisor_at between a day
-- before the accident and now (L3); injured_age stored through numeric, so 17.0 is 17 (L3).
create or replace function private.submit_report(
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
  v_reported timestamptz;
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
    perform private.enforce_write_limit('accident_hourly');
  else
    perform private.enforce_write_limit('incident_hourly');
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
    -- employee_person_id: any non-archived person of the organization (documented, L3).
    if jsonb_typeof(p_details -> 'employee_person_id') = 'string' then
      v_employee := (p_details ->> 'employee_person_id')::uuid;
      if not exists (select 1 from public.people p
                     where p.id = v_employee and p.organization_id = v_l.organization_id and p.archived_at is null) then
        raise exception 'some injury details are not valid' using errcode = 'invalid_parameter_value',
          detail = 'employee_person_id: unknown person';
      end if;
    end if;
    -- L3: told to a supervisor no earlier than a day before it happened, and not in the future.
    if jsonb_typeof(p_details -> 'reported_to_supervisor_at') = 'string' then
      v_reported := (p_details ->> 'reported_to_supervisor_at')::timestamptz;
      if v_reported < p_occurred_at - interval '1 day' or v_reported > now() + interval '5 minutes' then
        raise exception 'some injury details are not valid' using errcode = 'invalid_parameter_value',
          detail = 'reported_to_supervisor_at: between a day before it happened and now';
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
          (p_details ->> 'injured_age')::numeric::smallint, (p_details ->> 'is_minor')::boolean,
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
          v_reported,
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

-- ===========================================================================
-- M1 + L4 + messages: transition_incident (same signature as 20261209000100)
-- ===========================================================================
-- Move a report along: submitted -> in_review (a review) -> resolved -> archived, or reopen
-- resolved -> in_review. The module's admin at the location. p_note (optional, <= 2000) is kept
-- with the change and shown to the reporter of an INCIDENT; an accident's status change takes no
-- note (its reporter would read it): add a note row instead. Emits incident.reviewed or
-- accident.reviewed, at most 10 per report per clock hour (the change always saves).
create or replace function public.transition_incident(p_incident_id uuid, p_status text, p_note text default null)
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
  if v_note is not null and v_i.kind = 'accident' then
    raise exception 'an accident status change has no note: add a note instead' using errcode = 'invalid_parameter_value';
  end if;
  if v_note is not null and char_length(v_note) > 2000 then
    raise exception 'a note can have at most 2,000 characters' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_i from public.incidents i where i.id = p_incident_id for update;
  v_from := v_i.status;
  if v_from = p_status then
    raise exception 'the report already has that status' using errcode = 'invalid_parameter_value';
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
  -- L4: at most 10 review events per report per clock hour; over that the change saves silently.
  if not public.consume_rate_limit('incidents.reviewed', v_i.id::text,
                                   private.max_reviewed_events_per_report_per_hour(), 3600) then
    return;
  end if;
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

-- ===========================================================================
-- M2: accident_summaries returns events_capped (result type changed: dropped and re-created)
-- ===========================================================================
-- That an accident happened, and nothing else: time, place, status, and whether its alert was
-- held back by the location's hourly cap. accidents >= view at the location (staff and managers
-- by default: they see every accident there, which is intended). Newest first; p_since /
-- p_before bound occurred_at ([p_since, p_before)); p_limit 1 to 500 (default 100).
drop function public.accident_summaries(uuid, timestamptz, timestamptz, integer);
create function public.accident_summaries(
  p_location_id uuid, p_since timestamptz default null, p_before timestamptz default null, p_limit integer default 100)
returns table (incident_id uuid, location_id uuid, space_id uuid, occurred_at timestamptz, status text,
               submitted_at timestamptz, events_capped boolean)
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
  select i.id, i.location_id, i.space_id, i.occurred_at, i.status, i.created_at, i.events_capped
  from public.incidents i
  where i.organization_id = v_l.organization_id and i.location_id = v_l.id and i.kind = 'accident'
    and (p_since is null or i.occurred_at >= p_since)
    and (p_before is null or i.occurred_at < p_before)
  order by i.occurred_at desc, i.id
  limit p_limit;
end;
$$;
revoke all on function public.accident_summaries(uuid, timestamptz, timestamptz, integer) from public, anon, authenticated;
grant execute on function public.accident_summaries(uuid, timestamptz, timestamptz, integer) to authenticated, service_role;

-- ===========================================================================
-- M4: injury details only through an audited read
-- ===========================================================================
revoke select on table public.incident_sensitive_details from authenticated;
-- The row policy stays (accidents admin at the location) as a second line should a grant ever
-- come back; no API role has any privilege on the table now.

-- audit_log rows may now record a read: action 'view' (written only by get_accident_details).
alter table public.audit_log drop constraint audit_log_action_check;
alter table public.audit_log add constraint audit_log_action_check
  check (action in ('insert', 'update', 'delete', 'view'));

-- The injury details of one accident, for an accidents admin at its location (aal2 through
-- has_permission) or a platform admin. Every call that returns the row writes one audit_log row:
-- action 'view', table incidents, row_id the report, new_row {"kind":"accident","viewed":
-- "incident_sensitive_details"}: who, when and which report, never a value. Anyone else (the
-- reporter, an incidents admin, another location, a report of kind incident, an unknown id)
-- gets 42501 and nothing is written.
create function public.get_accident_details(p_incident_id uuid)
returns table (id uuid, incident_id uuid, injured_name text, injured_age smallint, is_minor boolean,
               guardian_name text, guardian_phone text, body_parts text[], injury_types text[],
               treatment_level text, ems_called boolean, aed_used boolean, care_refused boolean,
               description text, is_staff_injury boolean, employee_person_id uuid,
               reported_to_supervisor_at timestamptz, lost_time boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_uid uuid := (select auth.uid());
  v_i public.incidents%rowtype;
  v_role text := current_setting('role', true);
begin
  if v_uid is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.incidents i where i.id = p_incident_id;
  if not found or v_i.kind <> 'accident'
     or public.has_permission(v_i.organization_id, v_i.location_id, 'accidents', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, new_row)
  values (v_i.organization_id, v_i.location_id, v_uid,
          (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = v_i.organization_id),
          v_role, 'view', 'public', 'incidents', v_i.id::text,
          jsonb_build_object('kind', 'accident', 'viewed', 'incident_sensitive_details'));
  return query
  select d.id, d.incident_id, d.injured_name, d.injured_age, d.is_minor, d.guardian_name, d.guardian_phone,
         d.body_parts, d.injury_types, d.treatment_level, d.ems_called, d.aed_used, d.care_refused,
         d.description, d.is_staff_injury, d.employee_person_id, d.reported_to_supervisor_at, d.lost_time
  from public.incident_sensitive_details d
  where d.incident_id = v_i.id and d.organization_id = v_i.organization_id;
end;
$$;
revoke all on function public.get_accident_details(uuid) from public, anon, authenticated, service_role;
grant execute on function public.get_accident_details(uuid) to authenticated;

-- ===========================================================================
-- L2: audit rows of an accident's report, people and history: accidents admins only
-- ===========================================================================
-- For an audit row of incidents / incident_history / incident_parties: true when the report is
-- an incident, otherwise (an accident, or a report that no longer exists) only for an accidents
-- admin at the row's location (platform admins pass has_permission).
create function private.audit_incident_row_visible(
  p_table text, p_organization_id uuid, p_location_id uuid, p_new jsonb, p_old jsonb)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_id text;
begin
  if p_table = 'incidents' then
    v_kind := coalesce(p_new ->> 'kind', p_old ->> 'kind');
  else
    v_id := coalesce(p_new ->> 'incident_id', p_old ->> 'incident_id');
    if v_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      select i.kind into v_kind from public.incidents i where i.id = v_id::uuid;
    end if;
  end if;
  if v_kind = 'incident' then
    return true;
  end if;
  return coalesce(public.has_permission(p_organization_id, p_location_id, 'accidents', 'admin'), false);
end;
$$;
revoke all on function private.audit_incident_row_visible(text, uuid, uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function private.audit_incident_row_visible(text, uuid, uuid, jsonb, jsonb) to authenticated;

-- Same as 20261112000600, plus the incident rule above (evaluated only for those three tables).
drop policy audit_log_select on public.audit_log;
create policy audit_log_select on public.audit_log for select to authenticated
  using (not (table_schema = 'public' and table_name = any (private.audit_hidden_tables()))
         and not (table_schema = 'public' and table_name = 'outbox_events'
                  and private.outbox_type_is_private(coalesce(new_row ->> 'type', old_row ->> 'type')))
         and (case when table_schema = 'public' and table_name in ('incidents', 'incident_history', 'incident_parties')
                   then private.audit_incident_row_visible(table_name, organization_id, location_id, new_row, old_row)
                   else true end)
         and ((select public.is_platform_admin())
              or organization_id in (select private.permitted_org_ids('audit_log', 'view'))
              or location_id in (select private.permitted_location_ids('audit_log', 'view'))));
