-- Phase 13 (multi-location tools), last piece: push a form or checklist, or a workflow rule, from
-- the location it was made at to other locations, with a preview.
--
-- The preview and the push are the same function (p_apply false or true), so what the screen shows
-- is what is done. Nothing links the copies afterwards: each location owns its copy and may change
-- it; pushing again updates it.
--
--   push_form(p_template_id, p_location_ids, p_apply, p_expect, p_publish, p_schedule)
--       Copies the form's newest PUBLISHED version. At each location the form with the same kind
--       and name (not archived) is the copy; none = a new form.
--       outcome: 'new', 'change', 'same' (nothing to do) or 'has_draft' (someone there has an
--       unpublished draft that differs: that location is left alone, its schedule too).
--       An equipment link (asset_id) belongs to one location, so it is dropped; when the copy
--       already links equipment that is still in use there on the same field, theirs is kept.
--       p_publish: publish there too (else it arrives as a draft). p_schedule (a checklist, with
--       p_publish): also copy the days and times this checklist runs at the source, skipping what
--       is already there; an entry for a space goes to the space of the same name, and is left out
--       (and named) when there is none. An entry for an archived job title or an archived space of
--       the source is left out and counted. Entries already there always stay.
--   push_workflow_rule(p_rule_id, p_location_ids, p_apply, p_expect)
--       Copies the rule and, when its task template belongs to the source location, the template
--       (an equal one there is reused; one there is never changed, other rules may use it). At each
--       location the rule with the same name is the copy. outcome: 'new' (arrives switched OFF, as
--       every new rule), 'change' (stays on or off as it is), 'same', or 'several' (two rules there
--       have that name: left alone). Refused: a rule that names one person's task or one record
--       (an id in its condition), because neither exists at another location.
--   p_expect (both): {"<location id>": "<stamp>"}, the stamps the preview returned. A stamp covers
--       everything the preview worked out for that location (and what it was asked to do), so a push
--       that would do anything else is refused.
--
-- Permission: admin of the module at the source AND at every target (forms; checklists too for
-- p_schedule; tasks for a rule), so a location admin can only push to locations they run. One
-- 42501 for a location that is unknown, foreign or not theirs. 1 to 20 targets (below the hourly
-- limit of form_publish). Every form write goes through save_form_template, save_form_draft and
-- publish_form_draft, and every rule write under the workflow_rules_validate trigger, so their
-- rules and write limits apply; the days and times are copied from entries those rules already
-- accepted, one checklist_config write per target; push_workflow_rule takes one task_create write
-- per target. One transaction: a refusal at one location changes none. No new table, event or job;
-- the audit triggers record it.

create function private.max_push_targets()
returns integer language sql immutable set search_path = '' as $$ select 20 $$;
revoke all on function private.max_push_targets() from public, anon, authenticated;

-- The chosen locations, checked: 1 to 20 different active locations of this organization, not the
-- source, each with admin on every module named. In a fixed order, so two pushes lock alike.
create function private.push_targets(p_organization_id uuid, p_source_location_id uuid, p_location_ids uuid[],
                                     p_modules text[])
returns setof public.locations
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ids uuid[];
begin
  select array_agg(distinct x) into v_ids from unnest(p_location_ids) x where x is not null;
  if v_ids is null then
    raise exception 'choose at least one location' using errcode = 'invalid_parameter_value';
  end if;
  if cardinality(v_ids) > private.max_push_targets() then
    raise exception 'choose at most 20 locations at a time' using errcode = 'invalid_parameter_value';
  end if;
  if exists (
       select 1 from unnest(v_ids) x
       where not exists (select 1 from public.locations l
                         where l.id = x and l.organization_id = p_organization_id and l.archived_at is null)
          or exists (select 1 from unnest(p_modules) m
                     where public.has_permission(p_organization_id, x, m, 'admin') is not true)) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_source_location_id = any (v_ids) then
    raise exception 'choose other locations' using errcode = 'invalid_parameter_value';
  end if;
  return query select l.* from public.locations l where l.id = any (v_ids) order by l.name, l.id;
end;
$$;
revoke all on function private.push_targets(uuid, uuid, uuid[], text[]) from public, anon, authenticated;

-- The fields without their equipment links; with p_theirs, a field that has the same key there and
-- still opens a work order keeps its link when that equipment is still in use at p_location_id.
create function private.push_fields(p_fields jsonb, p_theirs jsonb default null, p_location_id uuid default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(
           (f.value - 'asset_id')
           || case when f.value -> 'fail_creates_work_order' = 'true'::jsonb and t.asset is not null
                   then jsonb_build_object('asset_id', t.asset) else '{}'::jsonb end
           order by f.ordinality), '[]'::jsonb)
  from jsonb_array_elements(p_fields) with ordinality f
  left join lateral (
    select a.id::text as asset
    from jsonb_array_elements(case when jsonb_typeof(p_theirs) = 'array' then p_theirs else '[]'::jsonb end) x
    join public.assets a on a.id::text = x.value ->> 'asset_id' and a.location_id = p_location_id
                        and a.archived_at is null and a.status <> 'retired'
    where x.value ->> 'key' = f.value ->> 'key' and x.value -> 'fail_creates_work_order' = 'true'::jsonb
    limit 1) t on true
$$;
revoke all on function private.push_fields(jsonb, jsonb, uuid) from public, anon, authenticated;

-- ===========================================================================
-- push_form
-- ===========================================================================
create function public.push_form(p_template_id uuid, p_location_ids uuid[], p_apply boolean, p_expect jsonb default null,
                                 p_publish boolean default false, p_schedule boolean default false)
returns table (location_id uuid, location_name text, outcome text, template_id uuid, fields_before integer,
               fields_after integer, assets_dropped integer, schedule_added integer, schedule_no_space text[],
               schedule_left_out integer, stamp text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_src public.form_templates%rowtype;
  v_ver public.form_template_versions%rowtype;
  v_l public.locations%rowtype;
  v_t public.form_templates%rowtype;
  v_draft jsonb;
  v_pub jsonb;
  v_pub_id uuid;
  v_entry jsonb;
  v_entries jsonb;   -- the schedule entries to add at this location
  v_theirs jsonb;
  v_new jsonb;
  v_plain jsonb;
  v_copy uuid;       -- the copy at this location (null in a preview of a new one)
  v_a record;
  v_space uuid;
  v_apply boolean := p_apply is true;
  v_publish boolean := p_publish is true;
  v_schedule boolean := p_schedule is true;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_src from public.form_templates t where t.id = p_template_id;
  if not found or public.has_permission(v_src.organization_id, v_src.location_id, 'forms', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_src.location_id is null then
    raise exception 'a form for every location is already at each of them' using errcode = 'invalid_parameter_value';
  end if;
  if v_src.archived_at is not null then
    raise exception 'this form is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_schedule and v_src.kind <> 'checklist' then
    raise exception 'only a checklist has days and times' using errcode = 'invalid_parameter_value';
  end if;
  if v_schedule and not v_publish then
    raise exception 'publish it there to copy its days and times' using errcode = 'invalid_parameter_value';
  end if;
  if v_schedule and public.has_permission(v_src.organization_id, v_src.location_id, 'checklists', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_ver from public.form_template_versions v
  where v.template_id = v_src.id and v.organization_id = v_src.organization_id and v.status = 'published'
  order by v.version desc limit 1;
  if not found then
    raise exception 'publish the form here first' using errcode = 'invalid_parameter_value';
  end if;
  v_plain := private.push_fields(v_ver.fields);

  for v_l in select * from private.push_targets(v_src.organization_id, v_src.location_id, p_location_ids,
                                                case when v_schedule then array['forms', 'checklists'] else array['forms'] end) loop
    location_id := v_l.id;
    location_name := v_l.name;
    schedule_no_space := '{}';
    schedule_left_out := 0;
    v_entries := '[]';
    v_draft := null;
    v_pub := null;
    v_pub_id := null;
    select * into v_t from public.form_templates t
    where t.organization_id = v_src.organization_id and t.location_id = v_l.id and t.kind = v_src.kind
      and lower(t.name) = lower(v_src.name) and t.archived_at is null;
    if found then
      if v_apply then
        v_t := private.lock_form_for_admin(v_t.id);
        -- archived or renamed while this waited for the lock
        if v_t.archived_at is not null or lower(v_t.name) <> lower(v_src.name) then
          raise exception 'this changed since the preview' using errcode = 'invalid_parameter_value';
        end if;
      end if;
      select v.fields into v_draft from public.form_template_versions v
      where v.template_id = v_t.id and v.status = 'draft' and v.fields <> '[]'::jsonb;
      select v.fields, v.id into v_pub, v_pub_id from public.form_template_versions v
      where v.template_id = v_t.id and v.status = 'published' order by v.version desc limit 1;
    end if;
    v_theirs := coalesce(v_draft, v_pub);
    v_new := private.push_fields(v_ver.fields, v_theirs, v_l.id);
    v_copy := v_t.id;
    template_id := v_copy;
    fields_before := coalesce(jsonb_array_length(v_theirs), 0);
    fields_after := jsonb_array_length(v_new);
    -- links of the source that the copy does not have (theirs or none)
    select count(*)::integer into assets_dropped
    from jsonb_array_elements(v_ver.fields) with ordinality s (f, i)
    join jsonb_array_elements(v_new) with ordinality n (f, i) on n.i = s.i
    where s.f ? 'asset_id' and not n.f ? 'asset_id';
    outcome := case
      when v_t.id is null then 'new'
      when v_draft is not null and private.push_fields(v_draft) <> v_plain then 'has_draft'
      when v_theirs is null then 'change'
      when v_draft is not null then case when v_publish then 'change' else 'same' end
      when private.push_fields(v_pub) = v_plain then 'same'
      else 'change' end;

    if outcome = 'has_draft' then
      fields_after := fields_before;
      assets_dropped := 0;
    end if;

    -- the plan of the schedule, before anything is written
    if v_schedule and outcome <> 'has_draft' then
      for v_a in
        select a.days_of_week, a.due_time, a.window_minutes, a.job_title_id, a.space_id, s.name as space_name,
               (j.archived_at is not null or s.archived_at is not null) as left_out
        from public.checklist_assignments a
        left join public.spaces s on s.id = a.space_id and s.organization_id = a.organization_id
        left join public.job_titles j on j.id = a.job_title_id and j.organization_id = a.organization_id
        where a.template_id = v_src.id and a.organization_id = v_src.organization_id and a.location_id = v_src.location_id
          and a.archived_at is null
        order by a.due_time, a.id
      loop
        v_space := null;
        if v_a.left_out then
          schedule_left_out := schedule_left_out + 1;
          continue;
        end if;
        if v_a.space_id is not null then
          -- exactly one active space of that name there (parts of different spaces may share a name)
          select case when count(*) = 1 then min(s.id::text)::uuid end into v_space from public.spaces s
          where s.location_id = v_l.id and s.organization_id = v_src.organization_id and s.archived_at is null
            and lower(s.name) = lower(v_a.space_name);
          if v_space is null then
            if not v_a.space_name = any (schedule_no_space) then
              schedule_no_space := schedule_no_space || v_a.space_name;
            end if;
            continue;
          end if;
        end if;
        continue when exists (
          select 1 from public.checklist_assignments x
          where x.template_id = v_copy and x.location_id = v_l.id and x.organization_id = v_src.organization_id
            and x.archived_at is null and x.days_of_week = v_a.days_of_week and x.due_time = v_a.due_time
            and x.window_minutes = v_a.window_minutes and x.space_id is not distinct from v_space
            and x.job_title_id is not distinct from v_a.job_title_id);
        v_entry := jsonb_build_object('days', to_jsonb(v_a.days_of_week), 'due', v_a.due_time, 'window', v_a.window_minutes,
                                      'space', v_space, 'title', v_a.job_title_id);
        -- two entries of the source can become one entry there
        if not v_entries @> jsonb_build_array(v_entry) then
          v_entries := v_entries || v_entry;
        end if;
      end loop;
    end if;
    schedule_added := jsonb_array_length(v_entries);
    stamp := md5(row(v_ver.id, v_src.name, v_t.id, v_draft, v_pub_id, v_publish, v_schedule, outcome, v_new, v_entries,
                     schedule_no_space, schedule_left_out)::text);
    if v_apply and (p_expect ->> v_l.id::text) is distinct from stamp then
      raise exception 'this changed since the preview' using errcode = 'invalid_parameter_value';
    end if;
    if not v_apply or outcome = 'has_draft' then
      return next;
      continue;
    end if;

    if outcome <> 'same' then
      if v_copy is null then
        v_copy := public.save_form_template(v_src.organization_id, v_l.id, v_src.kind, v_src.name);
        template_id := v_copy;
      end if;
      perform public.save_form_draft(v_copy, v_new);
      if v_publish then
        perform public.publish_form_draft(v_copy);
      end if;
    end if;
    if schedule_added > 0 then
      perform private.enforce_write_limit('checklist_config');
      perform private.lock_location_checklist_assignments(v_l.id, schedule_added);   -- at most 300 at a location
      insert into public.checklist_assignments (organization_id, location_id, template_id, space_id, days_of_week, due_time,
                                                window_minutes, job_title_id, created_by_person_id)
      select v_src.organization_id, v_l.id, v_copy, (e ->> 'space')::uuid,
             array(select d::smallint from jsonb_array_elements_text(e -> 'days') with ordinality x (d, i) order by i),
             (e ->> 'due')::time, (e ->> 'window')::integer, (e ->> 'title')::uuid, public.current_person_id(v_src.organization_id)
      from jsonb_array_elements(v_entries) e;
    end if;
    return next;
  end loop;
end;
$$;

-- ===========================================================================
-- push_workflow_rule
-- ===========================================================================
create function public.push_workflow_rule(p_rule_id uuid, p_location_ids uuid[], p_apply boolean, p_expect jsonb default null)
returns table (location_id uuid, location_name text, outcome text, rule_id uuid, rule_enabled boolean, new_task_template boolean,
               stamp text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_r public.workflow_rules%rowtype;
  v_t public.task_templates%rowtype;
  v_l public.locations%rowtype;
  v_there public.workflow_rules%rowtype;
  v_n integer;
  v_template uuid;
  v_stamp text;
  v_apply boolean := p_apply is true;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.workflow_rules r where r.id = p_rule_id;
  if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'tasks', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_r.location_id is null then
    raise exception 'a rule for every location already applies to each of them' using errcode = 'invalid_parameter_value';
  end if;
  if v_r.archived_at is not null then
    raise exception 'this rule is archived' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_t from public.task_templates t where t.id = v_r.task_template_id and t.organization_id = v_r.organization_id;
  if v_t.archived_at is not null then
    raise exception 'that task template is archived' using errcode = 'check_violation';
  end if;
  if v_t.assign_to = 'person' then
    raise exception 'this rule gives its task to one person' using errcode = 'invalid_parameter_value',
      hint = 'Give the task to a job title or whoever is on shift first.';
  end if;
  if exists (select 1 from public.job_titles j where j.id = v_t.assign_job_title_id and j.archived_at is not null) then
    raise exception 'this rule gives its task to an archived job title' using errcode = 'invalid_parameter_value';
  end if;
  if v_r.condition::text ~* '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' then
    raise exception 'this rule is about one record of its own location' using errcode = 'invalid_parameter_value';
  end if;
  v_stamp := md5(row(v_r.name, v_r.event_type, v_r.condition, v_r.task_template_id, v_t.title, v_t.instructions,
                     v_t.default_priority, v_t.due_offset_minutes, v_t.assign_to, v_t.assign_job_title_id)::text);

  for v_l in select * from private.push_targets(v_r.organization_id, v_r.location_id, p_location_ids, array['tasks']) loop
    location_id := v_l.id;
    location_name := v_l.name;
    if v_apply then
      perform private.enforce_write_limit('task_create');
      -- two pushes to one location run one after the other, so neither makes a second copy
      perform pg_advisory_xact_lock(hashtextextended('push_workflow_rule:' || v_l.id::text, 0));
    end if;
    select count(*) into v_n from public.workflow_rules r
    where r.organization_id = v_r.organization_id and r.location_id = v_l.id and r.archived_at is null
      and lower(btrim(r.name)) = lower(btrim(v_r.name));
    v_there := null;
    if v_n = 1 then
      select * into v_there from public.workflow_rules r
      where r.organization_id = v_r.organization_id and r.location_id = v_l.id and r.archived_at is null
        and lower(btrim(r.name)) = lower(btrim(v_r.name))
      for update;
    end if;
    -- the task template to use there: the shared one, or an equal one of that location (the rule's own first)
    v_template := null;
    if v_t.location_id is null then
      v_template := v_t.id;
    else
      select t.id into v_template from public.task_templates t
      where t.organization_id = v_r.organization_id and t.location_id = v_l.id and t.archived_at is null
        and lower(t.title) = lower(v_t.title) and t.instructions is not distinct from v_t.instructions
        and t.default_priority = v_t.default_priority and t.due_offset_minutes is not distinct from v_t.due_offset_minutes
        and t.assign_to = v_t.assign_to and t.assign_job_title_id is not distinct from v_t.assign_job_title_id
      order by (t.id = v_there.task_template_id) desc nulls last, t.created_at, t.id limit 1;
    end if;
    new_task_template := v_template is null;
    stamp := md5(row(v_stamp, v_n, v_there.id, v_there.event_type, v_there.condition, v_there.task_template_id,
                     v_there.enabled, v_template)::text);
    if v_apply and (p_expect ->> v_l.id::text) is distinct from stamp then
      raise exception 'this changed since the preview' using errcode = 'invalid_parameter_value';
    end if;
    rule_id := v_there.id;
    rule_enabled := coalesce(v_there.enabled, false);
    outcome := case
      when v_n > 1 then 'several'
      when v_n = 0 then 'new'
      when v_there.event_type = v_r.event_type and v_there.condition = v_r.condition
           and v_there.task_template_id is not distinct from v_template then 'same'
      else 'change' end;
    if outcome in ('several', 'same') then
      new_task_template := false;
    elsif v_apply then
      if v_template is null then
        insert into public.task_templates (organization_id, location_id, title, instructions, default_priority,
                                           due_offset_minutes, assign_to, assign_job_title_id)
        values (v_r.organization_id, v_l.id, v_t.title, v_t.instructions, v_t.default_priority, v_t.due_offset_minutes,
                v_t.assign_to, v_t.assign_job_title_id)
        returning id into v_template;
      end if;
      if outcome = 'new' then
        insert into public.workflow_rules (organization_id, location_id, name, event_type, condition, task_template_id)
        values (v_r.organization_id, v_l.id, v_r.name, v_r.event_type, v_r.condition, v_template)
        returning id into rule_id;
      else
        update public.workflow_rules r
        set event_type = v_r.event_type, condition = v_r.condition, task_template_id = v_template
        where r.id = v_there.id;
      end if;
    end if;
    return next;
  end loop;
end;
$$;

revoke all on function
  public.push_form(uuid, uuid[], boolean, jsonb, boolean, boolean),
  public.push_workflow_rule(uuid, uuid[], boolean, jsonb)
from public, anon, authenticated, service_role;
grant execute on function
  public.push_form(uuid, uuid[], boolean, jsonb, boolean, boolean),
  public.push_workflow_rule(uuid, uuid[], boolean, jsonb)
to authenticated, service_role;
