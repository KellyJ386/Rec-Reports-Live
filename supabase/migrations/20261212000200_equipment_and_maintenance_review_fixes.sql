-- Phase 5b review fixes (equipment and maintenance). 20261212000100 may already be shared, so it is
-- not edited; everything here replaces or adds to it. See docs/SECURITY.md "Phase 5b review fixes
-- (20261212000200)" for the behaviour each item gives.
--
--   M1  assets.out_of_service_reason is admin free text: it is redacted in the audit log, and
--       booking_space_warnings (same signature and columns) returns no rows when the equipment
--       module is off at the location, and the reason only to a caller with equipment >= view
--       there (null otherwise; asset and space names stay, as the warning is the point).
--   M2  one person could use up a location's hourly event caps and silently suppress work orders
--       and urgent alerts:
--         * checklist.item_failed_maintenance: at most 15 per person per clock hour, counted
--           before the location's 60 (an item over either cap gets no event and the run says
--           events_capped). Suppressed items are recoverable: public.open_missed_checklist_work_orders
--           (service_role, called by the same hourly /api/cron/maintenance job) opens the missing
--           work order of every flagged failed item of a completed, events_capped run of the last
--           48 hours (bounded batch; idempotent through unique (run, item)).
--         * maintenance.requested: only an urgent request spends the location cap and emits the
--           event (nobody is told about the others); a low or normal request emits nothing and is
--           never events_capped. The per-person write limit is unchanged.
--         * admin_attention already counts open urgent requests from the table (events_capped or
--           not): unchanged, proven in 510.
--   L1  add_work_order_update takes an optional p_client_submission_id (new last parameter, so the
--       function is dropped and created again with the same grants): unique per author; the same
--       person sending it again for the same work order gets the first history row's id back and
--       nothing is written (also over the write limit); for another work order: 'that submission
--       id was already used'.
--   L2  monthly plans drifted after a short month (Jan 31 -> Feb 28 -> Mar 28): plans keep an
--       anchor_on date (set from next_due_on when a plan is made or its schedule changes;
--       backfilled), and the sweep steps from the anchor (monthly: the anchor's day of month,
--       clamped to the month's length: Jan 31 -> Feb 28 -> Mar 31).
--   L4  a form for every location (no location) cannot name an asset on a work order field:
--       'field N: a form for every location cannot name an asset' (save and publish).
--   L3 (notification wording) and L5 (tag clash, accepted) need no database change.

-- ===========================================================================
-- Constants
-- ===========================================================================
-- At most this many checklist.item_failed_maintenance events per person per clock hour (below the
-- location's 60).
create function private.max_checklist_work_orders_per_person_hour()
returns integer language sql immutable set search_path = '' as $$ select 15 $$;
-- How far back the recovery of suppressed checklist work orders looks.
create function private.checklist_work_order_recovery_hours()
returns integer language sql immutable set search_path = '' as $$ select 48 $$;
revoke all on function
  private.max_checklist_work_orders_per_person_hour(),
  private.checklist_work_order_recovery_hours()
from public, anon, authenticated;

-- ===========================================================================
-- M1: the out-of-service reason is free text
-- ===========================================================================
do $$
begin
  perform private.enable_audit('public.assets', 'id', array['out_of_service_reason']);
end;
$$;

-- Same signature, columns and refusals as 20261212000100. Changed: no rows at all while the
-- equipment module is off at the location; out_of_service_reason is null unless the caller has
-- equipment >= view at the location (the asset and space names, and since when, stay for every
-- facility_schedule viewer: the warning is the point).
create or replace function public.booking_space_warnings(
  p_location_id uuid, p_space_id uuid, p_start timestamptz, p_end timestamptz)
returns table (asset_id uuid, asset_name text, space_id uuid, space_name text, out_of_service_reason text,
               out_of_service_since timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_s public.spaces%rowtype;
  v_reason boolean;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'view') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.spaces s
  where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id;
  if not found then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end) or p_end <= p_start then
    raise exception 'invalid time' using errcode = 'invalid_parameter_value';
  end if;
  if not private.module_enabled_at(v_l.id, 'equipment') then
    return;
  end if;
  v_reason := coalesce(public.has_permission(v_l.organization_id, v_l.id, 'equipment', 'view'), false);
  return query
  select a.id, a.name, s.id, s.name, case when v_reason then a.out_of_service_reason end, a.status_changed_at
  from public.assets a
  join public.spaces s on s.id = a.space_id and s.organization_id = a.organization_id
  where a.organization_id = v_l.organization_id and a.location_id = v_l.id
    and a.status = 'out_of_service' and a.archived_at is null
    and (a.space_id = v_s.id or a.space_id = v_s.parent_space_id
         or a.space_id in (select k.id from public.spaces k
                           where k.parent_space_id = v_s.id and k.organization_id = v_s.organization_id
                             and k.archived_at is null))
  order by s.name, a.name, a.id
  limit 200;
end;
$$;

-- ===========================================================================
-- M2: maintenance.requested only for urgent requests
-- ===========================================================================
-- Same signature and behaviour as 20261212000100 (permission, replay, write limit, checks, the
-- concurrent-retry answer). Changed: only an urgent request spends the location's hourly cap (30) and
-- emits maintenance.requested; a low or normal request emits nothing (nobody is told about it) and
-- is never events_capped, so a flood of ordinary reports cannot hold back an urgent alert.
create or replace function public.report_maintenance_problem(
  p_location_id uuid, p_summary text, p_client_submission_id uuid, p_urgency text default 'normal',
  p_space_id uuid default null, p_asset_id uuid default null)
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
  v_summary text := btrim(p_summary);
  v_t record;
  v_emit boolean := false;
  v_r public.maintenance_requests%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'maintenance', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a report needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  v_prev := private.maintenance_submission_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('maintenance_report');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_summary is null or char_length(v_summary) not between 1 and 2000 then
    raise exception 'describe the problem in 1 to 2000 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_urgency is null or p_urgency not in ('low', 'normal', 'urgent') then
    raise exception 'choose low, normal or urgent' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_t from private.maintenance_target(v_l.organization_id, v_l.id, p_asset_id, p_space_id);

  begin
    -- An urgent request spends the location's hourly cap, counted in the same block as the write
    -- so a failed write rolls it back. Over the cap the request still saves, without the event.
    -- A low or normal request has no event and spends nothing.
    if p_urgency = 'urgent' then
      v_emit := public.consume_rate_limit('maintenance.requested', v_l.organization_id::text || ':' || v_l.id::text,
                                          private.max_maintenance_requested_per_hour(), 3600);
    end if;
    insert into public.maintenance_requests (organization_id, location_id, space_id, asset_id, summary, urgency,
                                             reported_by_person_id, client_submission_id, events_capped)
    values (v_l.organization_id, v_l.id, v_t.space_id, v_t.asset_id, v_summary, p_urgency, v_me,
            p_client_submission_id, p_urgency = 'urgent' and not v_emit)
    returning * into v_r;
  exception when unique_violation then
    -- A concurrent retry with the same submission id won.
    v_prev := private.maintenance_submission_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  if v_emit then
    perform private.emit_event(
      v_r.organization_id, v_r.location_id, 'maintenance.requested', 'maintenance_requests', v_r.id,
      jsonb_build_object('request_id', v_r.id, 'location_id', v_r.location_id, 'space_id', v_r.space_id,
                         'asset_id', v_r.asset_id, 'urgency', v_r.urgency, 'anchor_at', v_r.created_at));
  end if;
  return v_r.id;
end;
$$;


-- ===========================================================================
-- M2: checklist.item_failed_maintenance per person, and recovery of what a cap held back
-- ===========================================================================

-- Same signature and behaviour as 20261212000100. Changed: before the location's hourly cap, each
-- checklist.item_failed_maintenance also counts against the submitting person's hourly cap (15); an
-- item over either cap gets no event and the run is events_capped (the run itself always saves).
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
  v_wo_keys text[];
  v_emit_keys text[] := '{}';
  v_emit_wo_keys text[] := '{}';
  v_emit_completed boolean := false;
  v_capped boolean := false;
  v_late boolean := false;
  v_cap_key text;
  v_k text;
  v_asset text;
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
                    filter (where coalesce((e.f ->> 'fail_creates_task')::boolean, false)), '{}'),
         coalesce(array_agg(e.f ->> 'key' order by e.ord)
                    filter (where coalesce((e.f ->> 'fail_creates_work_order')::boolean, false)), '{}')
    into v_failed, v_task_keys, v_wo_keys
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
    -- 20261212000100: the work order events have their own per-run and per-location caps.
    -- 20261212000200 (M2): and a per-person cap, counted first, so that one person cannot use up the
    -- location's. An item held back by any cap is opened later by open_missed_checklist_work_orders.
    -- (Two IFs, not AND: the person's count must decide whether the location's is spent.)
    foreach v_k in array v_wo_keys[1:private.max_failed_item_events()] loop
      if not public.consume_rate_limit('checklists.item_failed_maintenance.person', v_org::text || ':' || v_me::text,
                                       private.max_checklist_work_orders_per_person_hour(), 3600) then
        v_capped := true;
        exit;
      end if;
      if not public.consume_rate_limit('checklists.item_failed_maintenance', v_cap_key,
                                       private.max_checklist_work_orders_per_hour(), 3600) then
        v_capped := true;
        exit;
      end if;
      v_emit_wo_keys := v_emit_wo_keys || v_k;
    end loop;
    v_capped := v_capped or not v_emit_completed or cardinality(v_wo_keys) > private.max_failed_item_events();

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
  foreach v_k in array v_emit_wo_keys loop
    select e.value ->> 'asset_id' into v_asset
    from jsonb_array_elements(v_v.fields) e where e.value ->> 'key' = v_k;
    perform private.emit_event(
      v_r.organization_id, v_r.location_id, 'checklist.item_failed_maintenance', 'checklist_runs', v_r.id,
      jsonb_build_object(
        'run_id', v_r.id, 'location_id', v_r.location_id, 'space_id', v_r.space_id, 'item_key', v_k,
        'asset_id', v_asset, 'anchor_at', v_r.completed_at));
  end loop;
  return v_r.id;
end;
$$;

-- The work order of one flagged failed item of a completed run: exactly one per (run, item) (unique
-- pair, on conflict do nothing), source 'checklist', at the run's location and space (or the
-- asset's), titled with the field's label (admin-written form text; never an answer), for the
-- field's asset while it is an active asset of the run's location, unassigned. Only while the run
-- is completed with the item failed, the field of its version still flagged fail_creates_work_order
-- and maintenance on at the location. work_order_id: the work order's id (new or existing), or null;
-- opened: whether this call made it. 20261212000100's create_work_order_from_checklist_event, moved
-- here so the recovery sweep shares it.
create function private.open_checklist_work_order(p_run_id uuid, p_organization_id uuid, p_key text,
                                                  out work_order_id uuid, out opened boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.checklist_runs%rowtype;
  v_f jsonb;
  v_asset public.assets%rowtype;
  v_w public.work_orders%rowtype;
begin
  opened := false;
  select * into v_r from public.checklist_runs r
  where r.id = p_run_id and r.organization_id = p_organization_id;
  if not found or v_r.status <> 'completed' or p_key is null or not (p_key = any (v_r.failed_keys)) then
    return;
  end if;
  select w.id into work_order_id from public.work_orders w
  where w.source_checklist_run_id = v_r.id and w.source_item_key = p_key;
  if work_order_id is not null then
    return;
  end if;
  select e.value into v_f
  from public.form_template_versions v cross join lateral jsonb_array_elements(v.fields) e
  where v.id = v_r.template_version_id and e.value ->> 'key' = p_key and e.value ->> 'type' = 'pass_fail'
    and coalesce((e.value ->> 'fail_creates_work_order')::boolean, false);
  if v_f is null or not private.module_enabled_at(v_r.location_id, 'maintenance') then
    return;
  end if;
  if (v_f ->> 'asset_id') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    select * into v_asset from public.assets a
    where a.id = (v_f ->> 'asset_id')::uuid and a.organization_id = v_r.organization_id
      and a.location_id = v_r.location_id and a.archived_at is null and a.status <> 'retired';
  end if;
  insert into public.work_orders (organization_id, location_id, asset_id, space_id, source, source_checklist_run_id,
                                  source_item_key, title, priority)
  values (v_r.organization_id, v_r.location_id, v_asset.id, coalesce(v_r.space_id, v_asset.space_id), 'checklist', v_r.id,
          p_key, left(btrim(v_f ->> 'label'), 200), 'normal')
  on conflict (source_checklist_run_id, source_item_key) do nothing
  returning * into v_w;
  if v_w.id is null then
    -- A concurrent handler or sweep made it first.
    select w.id into work_order_id from public.work_orders w
    where w.source_checklist_run_id = v_r.id and w.source_item_key = p_key;
    return;
  end if;
  perform private.record_work_order_update(v_w, 'created', null, null, null, 'open', null, null);
  work_order_id := v_w.id;
  opened := true;
end;
$$;
revoke all on function private.open_checklist_work_order(uuid, uuid, text) from public, anon, authenticated;

-- Same signature, behaviour and grants as 20261212000100 (service_role only; the event's run, of the
-- event's organization), through private.open_checklist_work_order.
create or replace function public.create_work_order_from_checklist_event(p_event_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_e public.outbox_events%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_e from public.outbox_events e where e.id = p_event_id;
  if not found or v_e.type <> 'checklist.item_failed_maintenance' or v_e.entity_table <> 'checklist_runs' then
    return null;
  end if;
  return (select o.work_order_id
          from private.open_checklist_work_order(v_e.entity_id, v_e.organization_id, v_e.payload ->> 'item_key') o);
end;
$$;

-- Finds the recovery candidates fast: completed runs that a cap held events back from.
create index checklist_runs_capped_idx on public.checklist_runs (completed_at)
  where events_capped and status = 'completed';

-- The recovery sweep (/api/cron/maintenance, hourly, after open_preventive_work_orders). For every
-- completed run with events_capped, completed in the last 48 hours, at an active location with
-- maintenance on: the work order of each flagged (fail_creates_work_order) failed item that has none
-- yet, through private.open_checklist_work_order (so the same rules as the event handler: one per
-- (run, item), the label as title, the field's asset). Opens at most p_limit (1 to 5000) work orders
-- per call, oldest runs first; SKIP LOCKED on the runs, so concurrent sweeps share the work. A cap
-- held back only events, never the run, so this makes what the events would have made. Idempotent.
-- Returns the number of work orders opened.
create function public.open_missed_checklist_work_orders(p_limit integer default 200)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_c record;
  v_opened boolean;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  for v_c in
    select r.id as run_id, r.organization_id, f.key
    from public.checklist_runs r
    join public.locations l on l.id = r.location_id and l.organization_id = r.organization_id
    join public.form_template_versions v on v.id = r.template_version_id and v.organization_id = r.organization_id
    cross join lateral (
      select e.value ->> 'key' as key, e.ord
      from jsonb_array_elements(v.fields) with ordinality e (value, ord)
      where e.value ->> 'type' = 'pass_fail' and coalesce((e.value ->> 'fail_creates_work_order')::boolean, false)
        and (e.value ->> 'key') = any (r.failed_keys)) f
    where r.events_capped and r.status = 'completed'
      and r.completed_at >= now() - make_interval(hours => private.checklist_work_order_recovery_hours())
      and l.archived_at is null
      and private.module_enabled_at(r.location_id, 'maintenance')
      and not exists (select 1 from public.work_orders w
                      where w.source_checklist_run_id = r.id and w.source_item_key = f.key)
    order by r.completed_at, r.id, f.ord
    limit p_limit
    for update of r skip locked
  loop
    select o.opened into v_opened from private.open_checklist_work_order(v_c.run_id, v_c.organization_id, v_c.key) o;
    if v_opened then
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end;
$$;
revoke all on function public.open_missed_checklist_work_orders(integer) from public, anon, authenticated;
grant execute on function public.open_missed_checklist_work_orders(integer) to service_role;


-- ===========================================================================
-- L1: add_work_order_update takes a submission id
-- ===========================================================================
alter table public.work_order_updates
  add column client_submission_id uuid,
  add constraint work_order_updates_submission_only_update check (client_submission_id is null or kind = 'update'),
  add constraint work_order_updates_author_submission_key unique (author_person_id, client_submission_id);

-- Same as 20261212000100, plus the submission id of an 'update' row (null for every other caller).
drop function private.record_work_order_update(public.work_orders, text, uuid, text, text, text, text, uuid);
create function private.record_work_order_update(
  p_w public.work_orders, p_kind text, p_author uuid, p_note text, p_from text, p_to text, p_parts text, p_assigned uuid,
  p_client_submission_id uuid default null)
returns uuid
language sql
volatile
security definer
set search_path = ''
as $$
  insert into public.work_order_updates (organization_id, location_id, work_order_id, kind, author_person_id, note,
                                         from_status, to_status, parts_used, assigned_person_id, client_submission_id)
  values (p_w.organization_id, p_w.location_id, p_w.id, p_kind, p_author, p_note, p_from, p_to, p_parts, p_assigned,
          p_client_submission_id)
  returning id
$$;

-- Same as 20261212000100, plus the submission id passed on to the history row.
drop function private.change_work_order(public.work_orders, text, text, text, uuid);
create function private.change_work_order(p_w public.work_orders, p_to text, p_note text, p_parts text, p_me uuid,
                                          p_client_submission_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_w public.work_orders%rowtype;
  v_from text;
  v_to text;
  v_ev uuid;
  v_id uuid;
begin
  if p_to is not null and not (p_to = any (private.work_order_working_statuses())) then
    raise exception 'choose open, in progress, on hold or done' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_note)) > 2000 then
    raise exception 'a note has at most 2000 characters' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_parts)) > 500 then
    raise exception 'parts used has at most 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_to is not null and p_to <> p_w.status then
    v_from := p_w.status;
    v_to := p_to;
  end if;
  if v_to is null and nullif(btrim(p_note), '') is null and nullif(btrim(p_parts), '') is null then
    raise exception 'add a note, a status or the parts used' using errcode = 'invalid_parameter_value';
  end if;
  v_w := p_w;
  if v_to is not null then
    update public.work_orders w
    set status = v_to,
        completed_at = case when v_to = 'done' then now() end,
        completed_by_person_id = case when v_to = 'done' then p_me end
    where w.id = p_w.id
    returning * into v_w;
  end if;
  v_id := private.record_work_order_update(v_w, 'update', p_me, nullif(btrim(p_note), ''), v_from, v_to,
                                           nullif(btrim(p_parts), ''), null, p_client_submission_id);
  if v_to = 'done' and v_w.completed_event_id is null then
    v_ev := private.emit_event(
      v_w.organization_id, v_w.location_id, 'work_order.completed', 'work_orders', v_w.id,
      jsonb_build_object('work_order_id', v_w.id, 'location_id', v_w.location_id, 'source', v_w.source,
                         'source_request_id', v_w.source_request_id, 'completed_at', v_w.completed_at,
                         'anchor_at', v_w.completed_at));
    update public.work_orders w set completed_event_id = v_ev where w.id = v_w.id;
  end if;
  return v_id;
end;
$$;

-- The history row an earlier add_work_order_update by p_person with p_client_submission_id wrote, when
-- it was for the same work order. Null when there is none (or no person, or no id). Raises when the id
-- was used for another work order.
create function private.work_order_update_replay(p_person_id uuid, p_client_submission_id uuid, p_work_order_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.work_order_updates%rowtype;
begin
  if p_person_id is null or p_client_submission_id is null then
    return null;
  end if;
  select * into v_prev from public.work_order_updates u
  where u.author_person_id = p_person_id and u.client_submission_id = p_client_submission_id;
  if not found then
    return null;
  end if;
  if v_prev.work_order_id = p_work_order_id then
    return v_prev.id;
  end if;
  raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
end;
$$;

revoke all on function
  private.record_work_order_update(public.work_orders, text, uuid, text, text, text, text, uuid, uuid),
  private.change_work_order(public.work_orders, text, text, text, uuid, uuid),
  private.work_order_update_replay(uuid, uuid, uuid)
from public, anon, authenticated;

-- Same as 20261212000100 (who, checks, the lock, the history row, work_order.completed once), plus
-- p_client_submission_id (optional, last): the same person sending it again for the same work order
-- gets the first history row's id back and nothing is written (also over the write limit, and after
-- the work order was cancelled); used for another work order: 'that submission id was already used'.
-- A new parameter, so the function is dropped and created again, with the same grants.
drop function public.add_work_order_update(uuid, text, text, text);
create function public.add_work_order_update(
  p_work_order_id uuid, p_note text default null, p_status text default null, p_parts_used text default null,
  p_client_submission_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_w public.work_orders%rowtype;
  v_me uuid;
  v_prev uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_w from public.work_orders w where w.id = p_work_order_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_w.organization_id);
  if public.has_permission(v_w.organization_id, v_w.location_id, 'maintenance', 'admin') is not true
     and (v_me is null or v_me not in (select private.my_person_ids())
          or v_w.assigned_person_id is distinct from v_me
          or public.has_permission(v_w.organization_id, v_w.location_id, 'maintenance', 'edit') is not true) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  -- An offline retry or a double press: the same person and the same submission id.
  v_prev := private.work_order_update_replay(v_me, p_client_submission_id, v_w.id);
  if v_prev is not null then
    return v_prev;
  end if;
  perform private.enforce_write_limit('work_order_update');
  select * into v_w from public.work_orders w where w.id = p_work_order_id for update;
  if v_w.status = 'cancelled' then
    raise exception 'this work order is cancelled' using errcode = 'invalid_parameter_value';
  end if;
  -- The owner may have changed while waiting for the lock.
  if public.has_permission(v_w.organization_id, v_w.location_id, 'maintenance', 'admin') is not true
     and v_w.assigned_person_id is distinct from v_me then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  begin
    return private.change_work_order(v_w, p_status, p_note, p_parts_used, v_me, p_client_submission_id);
  exception when unique_violation then
    -- A concurrent retry with the same submission id won (everything this call wrote is undone).
    v_prev := private.work_order_update_replay(v_me, p_client_submission_id, v_w.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;
end;
$$;

revoke all on function public.add_work_order_update(uuid, text, text, text, uuid) from public, anon, authenticated;
grant execute on function public.add_work_order_update(uuid, text, text, text, uuid) to authenticated, service_role;

-- ===========================================================================
-- L2: plans step from an anchor
-- ===========================================================================
-- The first date of the plan's series: set when a plan is made or its schedule (next due date,
-- count, unit) changes; every due date is anchor + k intervals. Backfilled from next_due_on.
alter table public.maintenance_plans add column anchor_on date;
update public.maintenance_plans p set anchor_on = p.next_due_on;
alter table public.maintenance_plans
  alter column anchor_on set not null,
  add constraint finite_anchor_on check (anchor_on is null or isfinite(anchor_on));
-- A row inserted without an anchor (only the owner can insert directly) starts its series at its
-- next due date.
create function private.tg_maintenance_plans_anchor()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.anchor_on := coalesce(new.anchor_on, new.next_due_on);
  return new;
end;
$$;
revoke all on function private.tg_maintenance_plans_anchor() from public, anon, authenticated;
create trigger maintenance_plans_anchor before insert on public.maintenance_plans
  for each row execute function private.tg_maintenance_plans_anchor();

-- The first date of the series anchor + k * (p_count p_unit), k >= 0, that is after p_after (the
-- anchor itself when it is after p_after). Months keep the anchor's day of the month, clamped to the
-- month's length (Jan 31: Feb 28 (29), Mar 31, Apr 30, ...), because each date is counted from the
-- anchor, never from the previous date. Bounded: days and weeks in one step; months start from an
-- estimate and loop at most 24 times.
create function private.plan_due_after(p_anchor date, p_count integer, p_unit text, p_after date)
returns date
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_days integer;
  v_k integer;
  v_d date;
  i integer := 0;
begin
  if p_anchor > p_after then
    return p_anchor;
  end if;
  if p_unit in ('day', 'week') then
    v_days := p_count * case p_unit when 'week' then 7 else 1 end;
    return p_anchor + ((p_after - p_anchor) / v_days + 1) * v_days;
  end if;
  -- whole months from the anchor's month to p_after's month, in steps of p_count, one step early
  v_k := greatest(0, ((extract(year from p_after) - extract(year from p_anchor)) * 12
                      + extract(month from p_after) - extract(month from p_anchor))::integer / p_count - 1);
  loop
    v_d := (p_anchor + make_interval(months => p_count * v_k))::date;
    exit when v_d > p_after or i >= 24;
    v_k := v_k + 1;
    i := i + 1;
  end loop;
  return v_d;
end;
$$;
revoke all on function private.plan_due_after(date, integer, text, date) from public, anon, authenticated;

-- Same signature and behaviour as 20261212000100. Changed: a new plan's anchor is its first due date;
-- a change of the next due date, the count or the unit moves the anchor to the new next due date.
create or replace function public.save_maintenance_plan(
  p_asset_id uuid, p_title text, p_interval_count integer, p_interval_unit text, p_next_due_on date,
  p_default_assignee_person_id uuid default null, p_priority text default 'normal', p_plan_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_a public.assets%rowtype;
  v_p public.maintenance_plans%rowtype;
  v_today date;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_a from public.assets a where a.id = p_asset_id;
  if not found or public.has_permission(v_a.organization_id, v_a.location_id, 'maintenance', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_plan_id is not null then
    select * into v_p from public.maintenance_plans p where p.id = p_plan_id;
    if not found or v_p.organization_id <> v_a.organization_id or v_p.location_id <> v_a.location_id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    if v_p.asset_id <> v_a.id then
      raise exception 'the asset of a plan cannot change' using errcode = 'invalid_parameter_value';
    end if;
  end if;
  perform private.enforce_write_limit('maintenance_config');
  if v_a.archived_at is not null or v_a.status = 'retired' then
    raise exception 'this asset is archived or retired' using errcode = 'invalid_parameter_value';
  end if;
  if p_title is null or char_length(btrim(p_title)) not between 1 and 200 then
    raise exception 'a title needs 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_interval_count is null or p_interval_count not between 1 and 365 then
    raise exception 'repeat every 1 to 365' using errcode = 'invalid_parameter_value';
  end if;
  if p_interval_unit is null or p_interval_unit not in ('day', 'week', 'month') then
    raise exception 'choose days, weeks or months' using errcode = 'invalid_parameter_value';
  end if;
  if p_priority is null or not (p_priority = any (private.work_order_priorities())) then
    raise exception 'choose a priority' using errcode = 'invalid_parameter_value';
  end if;
  select (now() at time zone l.timezone)::date into v_today from public.locations l where l.id = v_a.location_id;
  if p_next_due_on is null or not isfinite(p_next_due_on) or p_next_due_on < v_today - 366
     or p_next_due_on > v_today + 5 * 366 then
    raise exception 'the next due date is at most a year back and 5 years ahead' using errcode = 'invalid_parameter_value';
  end if;
  if p_default_assignee_person_id is distinct from v_p.default_assignee_person_id then
    perform private.require_work_order_assignee(v_a.organization_id, v_a.location_id, p_default_assignee_person_id);
  end if;
  if p_plan_id is not null then
    select * into v_p from public.maintenance_plans p where p.id = p_plan_id for update;
    if v_p.archived_at is not null then
      raise exception 'this plan is archived' using errcode = 'invalid_parameter_value';
    end if;
    -- L2: a changed schedule (next due date, count or unit) starts a new series from the new next due
    -- date; otherwise the anchor stays (an edit of the title must not move a Jan 31 plan to the 28th).
    update public.maintenance_plans p
    set title = btrim(p_title), interval_count = p_interval_count, interval_unit = p_interval_unit,
        next_due_on = p_next_due_on, default_assignee_person_id = p_default_assignee_person_id, priority = p_priority,
        anchor_on = case when (p.next_due_on, p.interval_count, p.interval_unit)
                              is distinct from (p_next_due_on, p_interval_count, p_interval_unit)
                         then p_next_due_on else p.anchor_on end
    where p.id = v_p.id
      and (p.title, p.interval_count, p.interval_unit, p.next_due_on, p.default_assignee_person_id, p.priority)
          is distinct from (btrim(p_title), p_interval_count, p_interval_unit, p_next_due_on,
                            p_default_assignee_person_id, p_priority);
    return v_p.id;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('maintenance:plans:' || v_a.location_id::text, 0));
  if (select count(*) from public.maintenance_plans p where p.location_id = v_a.location_id and p.archived_at is null)
     >= private.max_maintenance_plans_per_location() then
    raise exception 'a location holds at most 500 maintenance plans' using errcode = 'check_violation',
      detail = 'too_many_plans';
  end if;
  insert into public.maintenance_plans (organization_id, location_id, asset_id, title, interval_count, interval_unit,
                                        next_due_on, anchor_on, priority, default_assignee_person_id, created_by_person_id)
  values (v_a.organization_id, v_a.location_id, v_a.id, btrim(p_title), p_interval_count, p_interval_unit,
          p_next_due_on, p_next_due_on, p_priority, p_default_assignee_person_id,
          public.current_person_id(v_a.organization_id))
  returning * into v_p;
  return v_p.id;
end;
$$;

-- Same signature, behaviour and grants as 20261212000100. Changed: next_due_on moves to the first date
-- of the plan's series (from its anchor) after today.
create or replace function public.open_preventive_work_orders(p_limit integer default 500)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p record;
  v_w public.work_orders%rowtype;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  for v_p in
    select p.id, p.organization_id, p.location_id, p.asset_id, p.title, p.priority, p.next_due_on, p.anchor_on,
           p.interval_count,
           p.interval_unit, p.default_assignee_person_id, a.space_id, (now() at time zone l.timezone)::date as today
    from public.maintenance_plans p
    join public.assets a on a.id = p.asset_id and a.organization_id = p.organization_id
    join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
    where p.archived_at is null and a.archived_at is null and a.status <> 'retired' and l.archived_at is null
      and p.next_due_on <= (now() at time zone l.timezone)::date
      and private.module_enabled_at(p.location_id, 'maintenance')
    order by p.next_due_on, p.id
    limit p_limit
    for update of p skip locked
  loop
    v_w := null;
    insert into public.work_orders (organization_id, location_id, asset_id, space_id, source, maintenance_plan_id,
                                    plan_due_on, title, priority, due_on, assigned_person_id)
    values (v_p.organization_id, v_p.location_id, v_p.asset_id, v_p.space_id, 'preventive', v_p.id, v_p.next_due_on,
            v_p.title, v_p.priority, v_p.next_due_on,
            case when private.valid_work_order_assignee(v_p.organization_id, v_p.location_id,
                                                        v_p.default_assignee_person_id)
                 then v_p.default_assignee_person_id end)
    on conflict (maintenance_plan_id, plan_due_on) do nothing
    returning * into v_w;
    if v_w.id is not null then
      perform private.record_work_order_update(v_w, 'created', null, null, null, 'open', null, null);
      if v_w.assigned_person_id is not null then
        perform private.record_work_order_update(v_w, 'assigned', null, null, null, null, null, v_w.assigned_person_id);
        perform private.emit_work_order_assigned(v_w);
      end if;
      v_n := v_n + 1;
    end if;
    update public.maintenance_plans p
    set next_due_on = private.plan_due_after(v_p.anchor_on, v_p.interval_count, v_p.interval_unit, v_p.today)
    where p.id = v_p.id;
  end loop;
  return v_n;
end;
$$;

-- Replaced by private.plan_due_after (stepping from the previous due date drifted after a short month).
drop function private.next_plan_due(date, integer, text, date);

-- ===========================================================================
-- L4: a form for every location names no asset
-- ===========================================================================
-- Same signature as 20261212000100 (save_form_draft and publish_form_draft call it). Changed: an
-- asset_id on a form with no location is refused ('field N: a form for every location cannot name an
-- asset'): its runs happen at every location, and the asset is at one.
create or replace function private.form_work_order_problem(p_t public.form_templates, p_fields jsonb)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  f jsonb;
  i integer := 0;
begin
  if p_fields is null or jsonb_typeof(p_fields) <> 'array' then
    return null;
  end if;
  for f in select e.value from jsonb_array_elements(p_fields) e loop
    i := i + 1;
    continue when coalesce((f ->> 'fail_creates_work_order')::boolean, false) is not true;
    if p_t.kind <> 'checklist' then
      return format('field %s: only a checklist can open work orders', i);
    end if;
    if f ? 'asset_id' and p_t.location_id is null then
      return format('field %s: a form for every location cannot name an asset', i);
    end if;
    if f ? 'asset_id' and not exists (
         select 1 from public.assets a
         where a.id = (f ->> 'asset_id')::uuid and a.organization_id = p_t.organization_id
           and (p_t.location_id is null or a.location_id = p_t.location_id)
           and a.archived_at is null and a.status <> 'retired') then
      return format('field %s: unknown asset', i);
    end if;
  end loop;
  return null;
end;
$$;

