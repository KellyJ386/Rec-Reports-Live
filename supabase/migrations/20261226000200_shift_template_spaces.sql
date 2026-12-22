-- Staffing areas on shift templates (Kelly, Dec 22 2026: "finish the open items"). A template line may name the
-- space (area) its shift covers, like a shift since 20261226000100: optional, at the template's own location (a
-- composite key), set only through set_shift_template_item_space(). apply_shift_template copies it onto each shift it
-- makes, but only while that space is still active; an archived space leaves the new shift for the whole location.
-- add_shift_template_item, save_shift_template and remove_shift_template_item keep their signatures. No event.

alter table public.shift_template_items add column space_id uuid;
alter table public.shift_template_items
  add constraint shift_template_items_space_fkey foreign key (space_id, organization_id, location_id)
  references public.spaces (id, organization_id, location_id);
create index shift_template_items_space_idx on public.shift_template_items (space_id, organization_id, location_id);

-- Set or clear (p_space_id null) the area of a template line. staff_schedule edit at the template's location (the same
-- 42501 for an unknown and a foreign line), the staffing_config write limit (as add_shift_template_item), an active
-- space of the same location (22023, DETAIL shift_space).
create function public.set_shift_template_item_space(p_item_id uuid, p_space_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_i public.shift_template_items%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.shift_template_items i where i.id = p_item_id;
  if not found or public.has_permission(v_i.organization_id, v_i.location_id, 'staff_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('staffing_config');
  if p_space_id is not null and not exists (
    select 1 from public.spaces sp
    where sp.id = p_space_id and sp.organization_id = v_i.organization_id and sp.location_id = v_i.location_id
      and sp.archived_at is null
  ) then
    raise exception 'pick an active space at this template''s location'
      using errcode = 'invalid_parameter_value', detail = 'shift_space';
  end if;
  select * into v_i from public.shift_template_items i where i.id = v_i.id for update;
  if v_i.space_id is distinct from p_space_id then
    update public.shift_template_items i set space_id = p_space_id where i.id = v_i.id;
  end if;
end;
$$;

revoke all on function public.set_shift_template_item_space(uuid, uuid) from public, anon, authenticated;
grant execute on function public.set_shift_template_item_space(uuid, uuid) to authenticated, service_role;

-- Restated from 20261113000200 (the only definition since); the one change is space_id on the insert into shifts.
-- Same signature, so its grants stay (authenticated, service_role).
create or replace function public.apply_shift_template(p_schedule_id uuid, p_template_id uuid, p_first_day integer default 0)
returns table (shift_id uuid, assigned_person_id uuid, refused text, item_id uuid)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_sc public.schedules%rowtype;
  v_t public.shift_templates%rowtype;
  v_i public.shift_template_items%rowtype;
  v_tz text;
  v_local timestamp;
  v_start timestamptz;
  v_end timestamptz;
  v_problems text[];
  v_s public.shifts%rowtype;
  v_people uuid[];
  v_count integer;
  v_made integer := 0;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_sc from public.schedules sc where sc.id = p_schedule_id;
  if not found or public.has_permission(v_sc.organization_id, v_sc.location_id, 'staff_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_t from public.shift_templates t where t.id = p_template_id;
  if not found or v_t.organization_id <> v_sc.organization_id
     or public.has_permission(v_t.organization_id, v_t.location_id, 'staff_schedule', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('shift_edit');
  if v_t.location_id <> v_sc.location_id then
    raise exception 'that template belongs to another location' using errcode = 'invalid_parameter_value';
  end if;
  if v_t.archived_at is not null then
    raise exception 'that template is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_first_day is null or p_first_day < 0 or p_first_day + v_t.span_days > 7 then
    raise exception 'that day is outside the week' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_sc from public.schedules sc where sc.id = p_schedule_id for update;
  if v_sc.status <> 'draft' then
    raise exception 'a template can only be added to a draft schedule' using errcode = 'invalid_parameter_value';
  end if;
  v_count := private.lock_schedule_shift_count(v_sc.id, 0);
  select l.timezone into v_tz from public.locations l where l.id = v_sc.location_id;
  select coalesce(array_agg(distinct i.assigned_person_id), '{}') into v_people
  from public.shift_template_items i where i.template_id = v_t.id and i.assigned_person_id is not null;
  perform private.lock_staffing_people(v_people);

  for v_i in
    select i.* from public.shift_template_items i
    where i.template_id = v_t.id and i.organization_id = v_t.organization_id
    order by i.day_offset, i.start_time, i.id
  loop
    shift_id := null;
    assigned_person_id := null;
    refused := null;
    item_id := v_i.id;
    if not exists (select 1 from public.positions p
                   where p.id = v_i.position_id and p.organization_id = v_i.organization_id and p.archived_at is null
                     and (p.location_id is null or p.location_id = v_sc.location_id)) then
      refused := 'position_unavailable';
      return next;
      continue;
    end if;
    v_local := (v_sc.week_start + p_first_day + v_i.day_offset)::timestamp + v_i.start_time;
    v_start := v_local at time zone v_tz;
    v_end := (v_local + make_interval(mins => v_i.duration_minutes)) at time zone v_tz;
    if v_end - v_start > interval '24 hours' or v_end <= v_start then
      refused := 'time_change';
      return next;
      continue;
    end if;
    if v_count + 1 > private.max_shifts_per_schedule() then
      raise exception 'a schedule holds at most 2000 shifts' using errcode = 'check_violation', detail = 'too_many_shifts';
    end if;
    if v_made > 0 then
      perform private.enforce_write_limit('shift_edit');   -- the call itself paid for the first one
    end if;
    insert into public.shifts (organization_id, location_id, schedule_id, position_id, starts_at, ends_at, notes,
                               created_by_person_id, space_id)
    values (v_sc.organization_id, v_sc.location_id, v_sc.id, v_i.position_id, v_start, v_end, v_i.notes,
            public.current_person_id(v_sc.organization_id),
            -- the item's area, while that space is still active (an archived one leaves the whole location)
            (select sp.id from public.spaces sp
             where sp.id = v_i.space_id and sp.organization_id = v_sc.organization_id
               and sp.location_id = v_sc.location_id and sp.archived_at is null))
    returning * into v_s;
    v_count := v_count + 1;
    v_made := v_made + 1;
    v_problems := '{}';
    if v_i.assigned_person_id is not null then
      v_problems := private.shift_assignment_problems(v_sc.organization_id, v_sc.location_id, v_i.position_id,
                                                      v_start, v_end, v_i.assigned_person_id, array[v_s.id], true);
      if cardinality(v_problems) = 0 then
        v_s := private.write_shift_assignee(v_s.id, v_i.assigned_person_id, '{}');
      end if;
    end if;
    shift_id := v_s.id;
    assigned_person_id := v_s.assigned_person_id;
    refused := v_problems[1];
    return next;
  end loop;
end;
$$;
