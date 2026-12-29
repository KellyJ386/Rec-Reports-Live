-- Tasks for whoever is on shift. A task template could already say "Whoever is on shift", but the
-- task it made stayed with nobody (20261112000300 left it as a placeholder until the staff schedule
-- existed). Now:
--
--   * the task goes to ONE person who is on a published shift at that location, so somebody owns it;
--   * when nobody fits, it stays with nobody (anyone who may see it can still take it, as before)
--     and goes to the first person who comes on shift: the sweep below looks every 15 minutes;
--   * when several fit: the one whose shift is in the task's area (or the area it is part of), then the one with the fewest
--     unfinished tasks there, then the one whose shift ends last;
--   * the template may also name a job title: then only people on shift with that title count
--     ("assigned by role to staff on shift", docs/PRODUCT_SPEC.md);
--   * a booking's task is for the time it is due, which can be weeks away, so it waits until the
--     shift that reaches that time, or the last one before it, has begun. Every other task is for now.
--
-- A person's choice always wins: once someone starts, assigns, unassigns or closes the task, the
-- automatic part is over for it (trigger tasks_on_shift).

-- ===========================================================================
-- Template: a job title may go with 'on_shift'
-- ===========================================================================
do $$
declare
  v_name name;
begin
  -- The unnamed CHECK of 20261112000300: (assign_to = 'job_title') = (assign_job_title_id is not null).
  select k.conname into strict v_name from pg_catalog.pg_constraint k
  where k.conrelid = 'public.task_templates'::regclass and k.contype = 'c'
    and pg_catalog.pg_get_constraintdef(k.oid) like '%job_title%assign_job_title_id%';
  execute format('alter table public.task_templates drop constraint %I', v_name);
end;
$$;
alter table public.task_templates add constraint task_templates_job_title_goes_with_choice check (
  case assign_to when 'job_title' then assign_job_title_id is not null
                 when 'on_shift' then true
                 else assign_job_title_id is null end);

-- ===========================================================================
-- tasks: is it waiting for someone on shift?
-- ===========================================================================
alter table public.tasks
  add column on_shift_for timestamptz,   -- the time the work is for; null: not an automatic one (any more)
  add column on_shift_state text,        -- 'waiting' (for someone on shift) or 'given' (by the system)
  add constraint finite_on_shift_for check (isfinite(on_shift_for)),
  add constraint tasks_on_shift_state check (on_shift_state in ('waiting', 'given')),
  add constraint tasks_on_shift_whole check (
    (on_shift_for is null) = (on_shift_state is null)
    and (on_shift_state is null or status = 'open')
    and (on_shift_state is null or (on_shift_state = 'waiting') = (assigned_person_id is null)));
create index tasks_on_shift_waiting_idx on public.tasks (organization_id, on_shift_for) where on_shift_state = 'waiting';

-- Anyone else's change to who has the task, or to its status, ends the automatic part. The sweep and
-- the booking move change on_shift_state in the same UPDATE, which is how they are told apart (no
-- tenant can write to this table directly).
create function private.tg_tasks_on_shift()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.status <> 'open'
     or (new.on_shift_state is not distinct from old.on_shift_state
         and (new.assigned_person_id, new.assigned_job_title_id)
             is distinct from (old.assigned_person_id, old.assigned_job_title_id)) then
    new.on_shift_for := null;
    new.on_shift_state := null;
  end if;
  return new;
end;
$$;
revoke all on function private.tg_tasks_on_shift() from public, anon, authenticated;
create trigger tasks_on_shift before update on public.tasks
  for each row when (old.on_shift_state is not null) execute function private.tg_tasks_on_shift();

-- ===========================================================================
-- Who gets it
-- ===========================================================================
create function private.holds_job_title(p_organization_id uuid, p_location_id uuid, p_person_id uuid, p_job_title_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.person_job_titles pjt
    join public.job_titles j on j.id = pjt.job_title_id and j.organization_id = pjt.organization_id
    where pjt.organization_id = p_organization_id and pjt.person_id = p_person_id and pjt.job_title_id = p_job_title_id
      and j.archived_at is null and (pjt.location_id is null or pjt.location_id = p_location_id))
$$;
revoke all on function private.holds_job_title(uuid, uuid, uuid, uuid) from public, anon, authenticated;

-- Does a shift that ends at p_ends_at serve work for p_for? When it reaches that time, or when it is the
-- last one before it: work due up to 4 hours after closing is the closing crew's, not the next
-- morning's. "Last" = no other published shift (of someone with the job title, when one is asked for)
-- ends later and has begun by p_for.
create function private.shift_serves(
  p_organization_id uuid, p_location_id uuid, p_job_title_id uuid, p_ends_at timestamptz, p_for timestamptz)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_ends_at >= p_for or (p_for <= p_ends_at + interval '4 hours' and not exists (
    select 1 from public.shifts o
    join public.schedules sc on sc.id = o.schedule_id and sc.organization_id = o.organization_id
    where o.organization_id = p_organization_id and o.location_id = p_location_id
      and o.assigned_person_id is not null and o.status = 'scheduled' and sc.status = 'published'
      and o.starts_at between p_ends_at - interval '24 hours' and p_for and o.ends_at > p_ends_at
      and (p_job_title_id is null
           or private.holds_job_title(p_organization_id, p_location_id, o.assigned_person_id, p_job_title_id))))
$$;
revoke all on function private.shift_serves(uuid, uuid, uuid, timestamptz, timestamptz) from public, anon, authenticated;

-- The published shifts at the location that are on now and serve work for p_for (a time already past
-- counts as now), of people with the job title when one is asked for.
create function private.shifts_for_task(p_organization_id uuid, p_location_id uuid, p_job_title_id uuid, p_for timestamptz)
returns table (person_id uuid, space_id uuid, ends_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select s.assigned_person_id, s.space_id, s.ends_at
  from public.shifts s
  join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
  where s.organization_id = p_organization_id and s.location_id = p_location_id
    and s.assigned_person_id is not null and s.status = 'scheduled' and sc.status = 'published'
    and s.starts_at between now() - interval '24 hours' and now() and s.ends_at > now()
    and (p_job_title_id is null
         or private.holds_job_title(p_organization_id, p_location_id, s.assigned_person_id, p_job_title_id))
    and private.shift_serves(p_organization_id, p_location_id, p_job_title_id, s.ends_at, p_for)
$$;
revoke all on function private.shifts_for_task(uuid, uuid, uuid, timestamptz) from public, anon, authenticated;

-- The one person an automatic task goes to, or null when nobody fits: someone with such a shift who may
-- finish tasks there (tasks >= edit: an active login, a role there, the module on).
create function private.person_for_on_shift_task(
  p_organization_id uuid, p_location_id uuid, p_space_id uuid, p_job_title_id uuid, p_for timestamptz)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select c.person_id
  from (
    select s.person_id, bool_or(private.spaces_overlap(s.space_id, p_space_id)) as in_area, max(s.ends_at) as until
    from private.shifts_for_task(p_organization_id, p_location_id, p_job_title_id, p_for) s
    group by s.person_id) c
  where coalesce(private.person_effective_level(p_organization_id, c.person_id, p_location_id, 'tasks') >= 'edit', false)
  order by coalesce(c.in_area, false) desc,
           (select count(*) from public.tasks t
            where t.organization_id = p_organization_id and t.location_id = p_location_id
              and t.assigned_person_id = c.person_id and t.status in ('open', 'in_progress')),
           c.until desc, c.person_id
  limit 1
$$;
revoke all on function private.person_for_on_shift_task(uuid, uuid, uuid, uuid, timestamptz) from public, anon, authenticated;

-- ===========================================================================
-- The functions that make tasks (same signatures and grants; only the on_shift part is new)
-- ===========================================================================
-- As in 20261211000200.
create or replace function public.create_task_from_event(p_event_id uuid, p_rule_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_e public.outbox_events%rowtype;
  v_r public.workflow_rules%rowtype;
  v_tpl public.task_templates%rowtype;
  v_b public.bookings%rowtype;
  v_anchor timestamptz;
  v_space uuid;
  v_person uuid;
  v_due timestamptz;
  v_for timestamptz;
  v_t public.tasks%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_e from public.outbox_events e where e.id = p_event_id;
  if not found then
    raise exception 'no such event' using errcode = 'invalid_parameter_value';
  end if;
  if not exists (select 1 from public.match_workflow_rules(p_event_id) m where m.rule_id = p_rule_id) then
    return null;
  end if;
  select * into v_r from public.workflow_rules r where r.id = p_rule_id;
  select * into v_tpl from public.task_templates t where t.id = v_r.task_template_id;

  -- Fast path for a retry.
  select * into v_t from public.tasks t where t.source_event_id = v_e.id and t.task_template_id = v_tpl.id;
  if found then
    return v_t.id;
  end if;

  if v_e.type = 'booking.confirmed' and v_e.entity_table = 'bookings' then
    select * into v_b from public.bookings b
    where b.id = v_e.entity_id and b.organization_id = v_e.organization_id
    for share;
    if not found or v_b.status <> 'confirmed' or v_b.confirmed_event_id is distinct from v_e.id then
      return null;
    end if;
    v_anchor := v_b.start_at;
    v_space := v_b.space_id;
  else
    begin
      v_anchor := (v_e.payload ->> 'anchor_at')::timestamptz;
    exception when others then
      v_anchor := null;
    end;
    v_anchor := coalesce(v_anchor, v_e.created_at);

    begin
      v_space := (v_e.payload ->> 'space_id')::uuid;
    exception when others then
      v_space := null;
    end;
  end if;
  if v_space is not null and not exists (
       select 1 from public.spaces s
       where s.id = v_space and s.organization_id = v_e.organization_id and s.location_id = v_e.location_id) then
    v_space := null;
  end if;

  v_person := case when v_tpl.assign_to = 'person'
                        and private.valid_task_assignee(v_e.organization_id, v_e.location_id, v_tpl.assign_person_id)
                   then v_tpl.assign_person_id end;
  v_due := case when v_tpl.due_offset_minutes is not null then v_anchor + make_interval(mins => v_tpl.due_offset_minutes) end;
  if v_tpl.assign_to = 'on_shift' then
    -- Work for a booking is for when it is due (or the booking starts); anything else is for now.
    v_for := case when v_e.type in ('booking.confirmed', 'booking.rescheduled') then coalesce(v_due, v_anchor) else now() end;
    v_person := private.person_for_on_shift_task(v_e.organization_id, v_e.location_id, v_space, v_tpl.assign_job_title_id, v_for);
  end if;

  insert into public.tasks (
    organization_id, location_id, space_id, title, instructions, priority, due_at,
    assigned_person_id, assigned_job_title_id, source_event_id, source_rule_id, task_template_id,
    on_shift_for, on_shift_state)
  values (
    v_e.organization_id, v_e.location_id, v_space, v_tpl.title, v_tpl.instructions, v_tpl.default_priority,
    v_due,
    v_person,
    v_tpl.assign_job_title_id,
    v_e.id, v_r.id, v_tpl.id,
    v_for, case when v_for is null then null when v_person is null then 'waiting' else 'given' end)
  on conflict (source_event_id, task_template_id) do nothing
  returning * into v_t;

  if v_t.id is null then
    -- A concurrent run inserted it first.
    select t.id into v_t.id from public.tasks t where t.source_event_id = v_e.id and t.task_template_id = v_tpl.id;
    return v_t.id;
  end if;

  perform private.record_task_change(v_t, 'created', null, null, v_e.id, v_e.correlation_id);
  return v_t.id;
end;
$$;

-- As in 20261211000100.
create or replace function public.create_booking_tasks(p_event_id uuid)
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
  v_due timestamptz;
  v_for timestamptz;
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
    v_due := case v_bt.anchor when 'before_start' then v_b.start_at - make_interval(mins => v_bt.offset_minutes)
                              else v_b.end_at + make_interval(mins => v_bt.offset_minutes) end;
    v_for := case when v_tpl.assign_to = 'on_shift' then v_due end;
    if v_for is not null then
      v_person := private.person_for_on_shift_task(v_b.organization_id, v_b.location_id, v_b.space_id, v_tpl.assign_job_title_id, v_for);
    end if;
    v_t := null;
    insert into public.tasks (
      organization_id, location_id, space_id, title, instructions, priority, due_at,
      assigned_person_id, assigned_job_title_id, source_event_id, source_rule_id, task_template_id,
      on_shift_for, on_shift_state)
    values (
      v_b.organization_id, v_b.location_id, v_b.space_id, v_tpl.title, v_tpl.instructions, v_tpl.default_priority,
      v_due,
      v_person,
      v_tpl.assign_job_title_id,
      v_e.id, null, v_tpl.id,
      v_for, case when v_for is null then null when v_person is null then 'waiting' else 'given' end)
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

-- As in 20261211000100.
create or replace function public.move_booking_tasks(p_event_id uuid)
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
  v_for timestamptz;
  v_back boolean;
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
    -- A task for whoever is on shift is now for the new time. If it was already given to someone whose
    -- shift does not serve that time (the booking went to another day), it waits again, unless they
    -- wrote something on it: then they are working on it.
    v_for := case when v_t.on_shift_state is not null then coalesce(v_due, v_b.start_at) end;
    v_back := v_t.on_shift_state = 'given' and v_for is distinct from v_t.on_shift_for
              and not exists (select 1 from private.shifts_for_task(v_t.organization_id, v_t.location_id,
                                                                    v_t.assigned_job_title_id, v_for) s
                              where s.person_id = v_t.assigned_person_id)
              and not exists (select 1 from public.task_events te
                              where te.task_id = v_t.id and te.kind = 'commented'
                                and te.actor_person_id = v_t.assigned_person_id);
    update public.tasks t
    set due_at = v_due, space_id = v_b.space_id, on_shift_for = v_for,
        on_shift_state = case when v_back then 'waiting' else t.on_shift_state end,
        assigned_person_id = case when v_back then null else t.assigned_person_id end
    where t.id = v_t.id and (t.due_at, t.space_id, t.on_shift_for) is distinct from (v_due, v_b.space_id, v_for)
    returning * into v_t;
    if found then
      v_n := v_n + 1;
      if v_back then
        perform private.record_task_change(v_t, 'assigned', v_t.status, null, v_e.id, v_e.correlation_id);
      end if;
    end if;
  end loop;
  return v_n;
end;
$$;

-- As in 20261112000600, except: on a task the system gives out, the same choice again is a choice (this
-- person, or nobody) and ends the automatic part.
create or replace function public.assign_task(p_task_id uuid, p_person_id uuid, p_job_title_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t public.tasks%rowtype := private.lock_task_for_caller(p_task_id, 'admin');
begin
  perform private.enforce_write_limit('task_transition');
  if v_t.status not in ('open', 'in_progress') then
    raise exception 'a closed task cannot be reassigned' using errcode = 'invalid_parameter_value';
  end if;
  if not private.valid_task_assignee(v_t.organization_id, v_t.location_id, p_person_id) then
    raise exception 'that person cannot be given tasks at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_job_title_id is not null and not exists (
       select 1 from public.job_titles j
       where j.id = p_job_title_id and j.organization_id = v_t.organization_id and j.archived_at is null) then
    raise exception 'unknown job title' using errcode = 'invalid_parameter_value';
  end if;
  if v_t.on_shift_state is null
     and v_t.assigned_person_id is not distinct from p_person_id
     and v_t.assigned_job_title_id is not distinct from p_job_title_id then
    raise exception 'nothing to change' using errcode = 'invalid_parameter_value';
  end if;
  update public.tasks t
  set assigned_person_id = p_person_id, assigned_job_title_id = p_job_title_id,
      on_shift_for = null, on_shift_state = null
  where t.id = v_t.id
  returning * into v_t;
  perform private.record_task_change(v_t, 'assigned', v_t.status, null);
end;
$$;

-- As in 20261112000600, except: a task still waiting for someone on shift tells nobody. The person it
-- is given to is told then (not everybody with the job title, weeks before a booking).
create or replace function public.task_recipient_person_ids(p_task_id uuid)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select distinct p.id
  from public.tasks t
  join public.people p on p.organization_id = t.organization_id and p.archived_at is null
  where t.id = p_task_id
    and (select auth.uid()) is null
    and coalesce(private.person_effective_level(t.organization_id, p.id, t.location_id, 'tasks') >= 'view', false)
    and (p.id = t.assigned_person_id
         or (t.assigned_person_id is null and t.assigned_job_title_id is not null and t.on_shift_state is null and exists (
               select 1 from public.person_job_titles pjt
               join public.job_titles jt on jt.id = pjt.job_title_id and jt.organization_id = pjt.organization_id
               where pjt.person_id = p.id and pjt.job_title_id = t.assigned_job_title_id
                 and jt.archived_at is null
                 and (pjt.location_id is null or pjt.location_id = t.location_id))))
$$;

-- ===========================================================================
-- The sweep (/api/cron/task-overdue, every 15 minutes)
-- ===========================================================================
-- Gives waiting tasks to whoever is on shift now. Fair between organizations, SKIP LOCKED (a person
-- starting the task at that moment wins), safe to run twice. A task nobody was on shift for in 7
-- days becomes an ordinary task with nobody on it. Returns the number of tasks given.
create function public.give_on_shift_tasks(p_limit integer default 500)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_t public.tasks%rowtype;
  v_person uuid;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  -- Nobody fitted for 7 days: stop looking. It is an ordinary task again, for anyone who may take it, and
  -- the holders of its job title are told now.
  for v_t in
    select * from public.tasks x
    where x.on_shift_state = 'waiting' and x.on_shift_for < now() - interval '7 days'
    order by x.on_shift_for
    limit p_limit
    for update skip locked
  loop
    update public.tasks t set on_shift_for = null, on_shift_state = null where t.id = v_t.id returning * into v_t;
    perform private.record_task_change(v_t, 'assigned', v_t.status, null, v_t.source_event_id);
  end loop;

  -- Who could take something is worked out once per person, not once per task.
  for v_id in
    with waiting as materialized (
      select x.id, x.organization_id, x.location_id, x.assigned_job_title_id as title_id, x.on_shift_for
      from public.tasks x
      where x.on_shift_state = 'waiting' and x.on_shift_for <= now() + interval '28 hours'  -- the longest shift, and 4 hours
    ), on_now as materialized (
      select s.organization_id, s.location_id, s.assigned_person_id as person_id, s.ends_at
      from public.shifts s
      join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
      where s.assigned_person_id is not null and s.status = 'scheduled' and sc.status = 'published'
        and s.starts_at between now() - interval '24 hours' and now() and s.ends_at > now()
        and exists (select 1 from waiting w where w.organization_id = s.organization_id and w.location_id = s.location_id)
    ), may as materialized (
      select o.*, array(select pjt.job_title_id from public.person_job_titles pjt
                        where pjt.organization_id = o.organization_id and pjt.person_id = o.person_id
                          and private.holds_job_title(o.organization_id, o.location_id, o.person_id, pjt.job_title_id)) as titles
      from on_now o
      where coalesce(private.person_effective_level(o.organization_id, o.person_id, o.location_id, 'tasks') >= 'edit', false)
    )
    select r.id from (
      select w.id, w.on_shift_for, row_number() over (partition by w.organization_id order by w.on_shift_for, w.id) as rn
      from waiting w
      where exists (
        select 1 from may m
        where m.organization_id = w.organization_id and m.location_id = w.location_id
          and (w.title_id is null or w.title_id = any (m.titles))
          and case when m.ends_at >= w.on_shift_for then true
                   when m.ends_at + interval '4 hours' < w.on_shift_for then false
                   else private.shift_serves(w.organization_id, w.location_id, w.title_id, m.ends_at, w.on_shift_for) end)) r
    order by r.rn, r.on_shift_for
    limit p_limit
  loop
    select * into v_t from public.tasks t where t.id = v_id and t.on_shift_state = 'waiting' for update skip locked;
    continue when not found;
    -- Asked again: the tasks given a moment ago count.
    v_person := private.person_for_on_shift_task(v_t.organization_id, v_t.location_id, v_t.space_id, v_t.assigned_job_title_id,
                                                 v_t.on_shift_for);
    continue when v_person is null;
    update public.tasks t set assigned_person_id = v_person, on_shift_state = 'given'
    where t.id = v_t.id
    returning * into v_t;
    perform private.record_task_change(v_t, 'assigned', v_t.status, null, v_t.source_event_id);
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;
revoke all on function public.give_on_shift_tasks(integer) from public, anon, authenticated;
grant execute on function public.give_on_shift_tasks(integer) to service_role;
