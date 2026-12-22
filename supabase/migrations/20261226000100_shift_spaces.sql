-- Staffing areas (Kelly, Dec 22 2026: an "area" is a module and a space; the Area page shows who works there).
-- A shift may name the space it covers: optional, at the shift's own location (a composite key, like every
-- location-scoped link), set only through set_shift_space(). Nothing else changes: create_shift, update_shift,
-- templates, swaps and claims keep their signatures; a shift without a space still counts for the whole location.
-- No event: the space of a shift is planning detail (no notification, no task). The audit trigger on shifts records it.

alter table public.shifts add column space_id uuid;
alter table public.shifts
  add constraint shifts_space_fkey foreign key (space_id, organization_id, location_id)
  references public.spaces (id, organization_id, location_id);
create index shifts_space_idx on public.shifts (space_id, organization_id, location_id);

-- authenticated reads shifts column by column (20261113000200 M2): add the new column, still without the override ones.
grant select (space_id) on table public.shifts to authenticated;

-- Set or clear (p_space_id null) the space of a scheduled shift. staff_schedule edit at the shift's location (the same
-- 42501 for an unknown and a foreign shift, through lock_shift_for_scheduler), the shift_edit write limit, an active space
-- of the same location (22023, DETAIL shift_space), never on a cancelled shift (22023).
create function public.set_shift_space(p_shift_id uuid, p_space_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s public.shifts%rowtype := private.lock_shift_for_scheduler(p_shift_id, 'edit');
begin
  perform private.enforce_write_limit('shift_edit');
  if v_s.status <> 'scheduled' then
    raise exception 'a cancelled shift cannot be changed' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is not null and not exists (
    select 1 from public.spaces sp
    where sp.id = p_space_id and sp.organization_id = v_s.organization_id and sp.location_id = v_s.location_id
      and sp.archived_at is null
  ) then
    raise exception 'pick an active space at this shift''s location'
      using errcode = 'invalid_parameter_value', detail = 'shift_space';
  end if;
  if v_s.space_id is distinct from p_space_id then
    update public.shifts s set space_id = p_space_id, updated_at = now() where s.id = v_s.id;
  end if;
end;
$$;

revoke all on function public.set_shift_space(uuid, uuid) from public, anon, authenticated;
grant execute on function public.set_shift_space(uuid, uuid) to authenticated, service_role;
