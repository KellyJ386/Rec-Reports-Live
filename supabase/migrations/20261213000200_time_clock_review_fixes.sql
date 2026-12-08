-- Phase 5c review fixes (time clock). 20261213000100 may already be shared, so it is not edited;
-- everything here replaces or adds to it. See docs/SECURITY.md "Phase 5c review fixes
-- (20261213000200)" for the behaviour each item gives.
--
--   M1  a punch at another location hid a shift here: only a punch linked to the shift, or a punch of
--       its person AT THE SAME LOCATION that overlaps it, covers a shift (private.time_clock_rows, the
--       sweep, worker_time_clock_recipients). A shift whose person has an overlapping punch at another
--       location stays in the day view with punched_elsewhere = true (a boolean only: no time, no
--       location) and is still a no-show here (the admin here needs to know the person was not here).
--       time_clock_day gains punched_elsewhere as its last column (dropped and created again, same
--       grants).
--   L1  the tier rule: admin_fix_punch and admin_add_punch refuse a person who does not rank strictly
--       below the caller at the location (public.actor_rank > private.person_max_rank, as the people
--       and role RPCs compare), 42501 'you can only fix the punches of people below you'.
--       Organization-scope time_clock admins and platform admins are exempt (never for themselves).
--   L2  "your own punches" also means the caller's person in the organization
--       (public.current_person_id) and any person an account of auth.uid() points at, not only
--       private.my_person_ids() (private.time_clock_is_mine).
--   L3  an overlap with a punch at another location reads 'that person already has a punch at that
--       time' (no location); an overlap here keeps 'that overlaps another punch'. A known inference:
--       the admin learns the person worked somewhere at that time.
--   L4  shift.no_show tells the time_clock admins at the location only (no staff_schedule admins).
--   L5  no alert flood when the sweep first runs: private.time_clock_sweep_state holds, per location,
--       when the sweep first visited it with time_clock on; the sweep ignores shifts that started and
--       punches that began before that, or before time_clock was last switched back on there
--       (location_modules.updated_at of an enabled row).
--   L6  time_clock switched off with a punch still open: clock_out (the caller's own punch) and
--       admin_fix_punch (an organization-scope time_clock admin; closing only: same clock-in, a
--       clock-out) may close it while the module is off there. clock_in's 'you are already clocked
--       in' names the location of the open punch (the caller's own). public.my_open_punch() reads the
--       caller's own open punches whatever the module switch says.
--   L8  clock_out takes the punch id (p_punch_id, first and required: the caller's own open punch),
--       dropped and created again with the same grants.
--   L9  time_clock_rows and my_punches read punches through an indexable clock_in_at window (punches
--       are at most 24 hours long; a shift's punches are found through the shift).
--       time_punches_location_idx (location_id, organization_id, clock_in_at) serves the window (both
--       leading columns are equalities), so no new index.
--   L7  (admin_add_punch already required a clock-out) is an app change only.

-- ===========================================================================
-- L5: the sweep's start per location
-- ===========================================================================
-- One row per location, written by flag_time_clock_exceptions the first time it runs while
-- time_clock is on there. Only the definer functions below read or write it.
create table private.time_clock_sweep_state (
  location_id uuid primary key,
  organization_id uuid not null,
  started_at timestamptz not null default now() check (isfinite(started_at)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id) on delete cascade
);
alter table private.time_clock_sweep_state enable row level security;
revoke all on table private.time_clock_sweep_state from public, anon, authenticated, service_role;

-- The sweep reports nothing that started before this at a location: when it first visited the
-- location, or when time_clock was last switched back on there, whichever is later. Null (nothing
-- is reported) before the first visit.
create function private.time_clock_sweep_since(p_location_id uuid)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select greatest(st.started_at,
                  (select lm.updated_at from public.location_modules lm
                   where lm.location_id = p_location_id and lm.module_key = 'time_clock' and lm.enabled))
  from private.time_clock_sweep_state st
  where st.location_id = p_location_id
$$;

-- ===========================================================================
-- L1, L2, L3: helpers
-- ===========================================================================

-- Is p_person_id the caller: among private.my_person_ids(), the caller's person in the organization,
-- or the person of any account of auth.uid() (a disabled one included)?
create function private.time_clock_is_mine(p_organization_id uuid, p_person_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_person_id is not null
     and (p_person_id in (select private.my_person_ids())
          or p_person_id is not distinct from public.current_person_id(p_organization_id)
          or exists (select 1 from public.accounts a
                     where a.user_id = (select auth.uid()) and a.person_id = p_person_id))
$$;

-- The tier rule for punches: may the caller fix or add p_person_id's punches at p_location_id? An
-- organization-scope time_clock admin or a platform admin may; anyone else only when the person's
-- highest rank in the organization is strictly below the caller's rank at the location.
create function private.time_clock_outranks(p_organization_id uuid, p_location_id uuid, p_person_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.is_platform_admin()
      or coalesce(public.has_permission(p_organization_id, null, 'time_clock', 'admin'), false)
      or public.actor_rank(p_organization_id, p_location_id) > private.person_max_rank(p_person_id)
$$;

-- Where [p_in, p_out) (p_out null: open) overlaps another punch of the person (p_except excluded):
-- 'here' (a punch at p_location_id), 'elsewhere' (only at other locations), or null.
create function private.time_punch_overlap_where(p_organization_id uuid, p_person_id uuid, p_in timestamptz,
                                                 p_out timestamptz, p_except uuid, p_location_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when exists (select 1 from public.time_punches p
                 where p.organization_id = p_organization_id and p.person_id = p_person_id
                   and p.location_id = p_location_id and p.id is distinct from p_except
                   and tstzrange(p.clock_in_at, p.clock_out_at, '[)') && tstzrange(p_in, p_out, '[)')) then 'here'
    when exists (select 1 from public.time_punches p
                 where p.organization_id = p_organization_id and p.person_id = p_person_id
                   and p.location_id <> p_location_id and p.id is distinct from p_except
                   and tstzrange(p.clock_in_at, p.clock_out_at, '[)') && tstzrange(p_in, p_out, '[)')) then 'elsewhere'
  end
$$;

-- Raise the plain-words refusal of an overlap (L3: never naming another location).
create function private.raise_punch_overlap(p_where text)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if p_where = 'here' then
    raise exception 'that overlaps another punch' using errcode = 'invalid_parameter_value';
  elsif p_where is not null then
    raise exception 'that person already has a punch at that time' using errcode = 'invalid_parameter_value';
  end if;
end;
$$;

-- May the caller close their own punch p (clock_out)? time_clock >= edit at its location with their
-- person there, or (L6) time_clock is off there and the punch is of one of the caller's people.
create function private.time_clock_may_close_own(p_organization_id uuid, p_location_id uuid, p_person_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select (coalesce(public.has_permission(p_organization_id, p_location_id, 'time_clock', 'edit'), false)
          and public.current_person_id(p_organization_id) = p_person_id
          and p_person_id in (select private.my_person_ids()))
      or (not private.module_enabled_at(p_location_id, 'time_clock')
          and p_person_id in (select private.my_person_ids()))
$$;

revoke all on function
  private.time_clock_sweep_since(uuid),
  private.time_clock_is_mine(uuid, uuid),
  private.time_clock_outranks(uuid, uuid, uuid),
  private.time_punch_overlap_where(uuid, uuid, timestamptz, timestamptz, uuid, uuid),
  private.raise_punch_overlap(text),
  private.time_clock_may_close_own(uuid, uuid, uuid)
from public, anon, authenticated;

-- ===========================================================================
-- M1, L9: the flags of a day (one new last column, so drop and create)
-- ===========================================================================
-- As in 20261213000100, with:
--   * a shift is covered by a punch linked to it or a punch of its person at THIS location that
--     overlaps it; punched_elsewhere: its person has an overlapping punch at another location (the
--     shift is still listed, and still a no-show once 15 minutes in);
--   * punches are read through an indexable window: clock-in from p_from - 48 hours to p_to + 24
--     hours, plus every punch linked to a shift that starts in [p_from, p_to).
drop function private.time_clock_rows(uuid, uuid, timestamptz, timestamptz, timestamptz);
create function private.time_clock_rows(
  p_organization_id uuid, p_location_id uuid, p_from timestamptz, p_to timestamptz, p_now timestamptz)
returns table (shift_id uuid, punch_id uuid, person_id uuid, position_id uuid, shift_starts_at timestamptz,
               shift_ends_at timestamptz, clock_in_at timestamptz, clock_out_at timestamptz, break_minutes integer,
               source text, late boolean, early_out boolean, no_show boolean, missed_clock_out boolean,
               unscheduled boolean, punched_elsewhere boolean)
language sql
stable
security definer
set search_path = ''
as $$
  with cand as (
    select p.id from public.time_punches p
    where p.organization_id = p_organization_id and p.location_id = p_location_id
      and p.clock_in_at >= p_from - interval '48 hours' and p.clock_in_at < p_to + interval '24 hours'
    union
    select p.id from public.shifts s
    join public.time_punches p on p.shift_id = s.id and p.organization_id = s.organization_id
    where s.organization_id = p_organization_id and s.location_id = p_location_id
      and s.starts_at >= p_from and s.starts_at < p_to
  ),
  pu as (
    select p.id, p.person_id, p.shift_id, p.clock_in_at, p.clock_out_at, p.break_minutes, p.source,
           s.position_id, s.starts_at, s.ends_at,
           row_number() over (partition by p.shift_id order by p.clock_in_at, p.id) as rn_first,
           row_number() over (partition by p.shift_id order by p.clock_in_at desc, p.id desc) as rn_last
    from cand c
    join public.time_punches p on p.id = c.id
    left join public.shifts s on s.id = p.shift_id and s.organization_id = p.organization_id
    where p.organization_id = p_organization_id and p.location_id = p_location_id
      and coalesce(s.starts_at, p.clock_in_at) >= p_from and coalesce(s.starts_at, p.clock_in_at) < p_to
  ),
  sh as (
    select s.id, s.assigned_person_id, s.position_id, s.starts_at, s.ends_at,
           exists (select 1 from public.time_punches p
                   where p.organization_id = s.organization_id and p.person_id = s.assigned_person_id
                     and p.location_id <> s.location_id
                     and p.clock_in_at < s.ends_at and coalesce(p.clock_out_at, p_now) > s.starts_at) as elsewhere
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    where s.organization_id = p_organization_id and s.location_id = p_location_id
      and s.status = 'scheduled' and s.assigned_person_id is not null and sc.status = 'published'
      and s.starts_at >= p_from and s.starts_at < p_to
      and not exists (select 1 from public.time_punches p
                      where p.shift_id = s.id and p.organization_id = s.organization_id)
      and not exists (select 1 from public.time_punches p
                      where p.organization_id = s.organization_id and p.person_id = s.assigned_person_id
                        and p.location_id = s.location_id
                        and p.clock_in_at < s.ends_at and coalesce(p.clock_out_at, p_now) > s.starts_at)
  )
  select pu.shift_id, pu.id, pu.person_id, pu.position_id, pu.starts_at, pu.ends_at, pu.clock_in_at, pu.clock_out_at,
         pu.break_minutes, pu.source,
         pu.shift_id is not null and pu.rn_first = 1
           and pu.clock_in_at > pu.starts_at + make_interval(mins => private.time_clock_late_minutes()),
         pu.shift_id is not null and pu.rn_last = 1 and pu.clock_out_at is not null
           and pu.clock_out_at < pu.ends_at - make_interval(mins => private.time_clock_early_minutes()),
         false,
         pu.clock_out_at is null and pu.clock_in_at < p_now - make_interval(hours => private.time_clock_missed_out_hours()),
         pu.shift_id is null,
         false
  from pu
  union all
  select sh.id, null, sh.assigned_person_id, sh.position_id, sh.starts_at, sh.ends_at, null, null, null, null,
         false, false,
         sh.starts_at <= p_now - make_interval(mins => private.time_clock_no_show_minutes())
           and private.time_clock_user(p_organization_id, p_location_id, sh.assigned_person_id),
         false, false,
         sh.elsewhere
  from sh
$$;
revoke all on function private.time_clock_rows(uuid, uuid, timestamptz, timestamptz, timestamptz)
from public, anon, authenticated;

-- Same as 20261213000100 (who may call, the refusals, the order and the limit), plus
-- punched_elsewhere as the last column (M1).
drop function public.time_clock_day(uuid, date);
create function public.time_clock_day(p_location_id uuid, p_date date)
returns table (shift_id uuid, punch_id uuid, person_id uuid, person_name text, position_name text,
               shift_starts_at timestamptz, shift_ends_at timestamptz, clock_in_at timestamptz,
               clock_out_at timestamptz, break_minutes integer, source text, edited boolean, late boolean,
               early_out boolean, no_show boolean, missed_clock_out boolean, unscheduled boolean,
               punched_elsewhere boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_from timestamptz;
  v_to timestamptz;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_date is null or not isfinite(p_date) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  v_from := p_date::timestamp at time zone v_l.timezone;
  v_to := (p_date + 1)::timestamp at time zone v_l.timezone;
  return query
  select r.shift_id, r.punch_id, r.person_id,
         btrim(coalesce(nullif(btrim(pe.preferred_name), ''), pe.first_name) || ' ' || pe.last_name),
         po.name, r.shift_starts_at, r.shift_ends_at, r.clock_in_at, r.clock_out_at, r.break_minutes, r.source,
         r.punch_id is not null and exists (select 1 from public.time_punch_edits e where e.punch_id = r.punch_id
                                            and e.organization_id = v_l.organization_id),
         r.late, r.early_out, r.no_show, r.missed_clock_out, r.unscheduled, r.punched_elsewhere
  from private.time_clock_rows(v_l.organization_id, v_l.id, v_from, v_to, now()) r
  join public.people pe on pe.id = r.person_id and pe.organization_id = v_l.organization_id
  left join public.positions po on po.id = r.position_id and po.organization_id = v_l.organization_id
  order by coalesce(r.shift_starts_at, r.clock_in_at), r.clock_in_at nulls first, pe.last_name, pe.first_name, r.punch_id
  limit private.max_time_clock_rows();
end;
$$;

-- Same signature, columns and rules as 20261213000100; L9: an indexable clock_in_at window first
-- (every zone is within 14 hours of UTC, so the window holds every local day of the range).
create or replace function public.my_punches(p_from date, p_to date)
returns table (punch_id uuid, location_id uuid, location_name text, location_timezone text, shift_id uuid,
               shift_starts_at timestamptz, shift_ends_at timestamptz, clock_in_at timestamptz,
               clock_out_at timestamptz, break_minutes integer, source text, edited boolean, late boolean,
               early_out boolean, missed_clock_out boolean, unscheduled boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to) or p_to < p_from
     or p_to - p_from > 30 then
    raise exception 'choose at most 31 days' using errcode = 'invalid_parameter_value';
  end if;
  return query
  select p.id, p.location_id, l.name, l.timezone, p.shift_id, s.starts_at, s.ends_at, p.clock_in_at, p.clock_out_at,
         p.break_minutes, p.source,
         exists (select 1 from public.time_punch_edits e where e.punch_id = p.id and e.organization_id = p.organization_id),
         p.shift_id is not null
           and p.clock_in_at > s.starts_at + make_interval(mins => private.time_clock_late_minutes())
           and not exists (select 1 from public.time_punches q where q.shift_id = p.shift_id
                             and q.organization_id = p.organization_id
                             and (q.clock_in_at, q.id) < (p.clock_in_at, p.id)),
         p.shift_id is not null and p.clock_out_at is not null
           and p.clock_out_at < s.ends_at - make_interval(mins => private.time_clock_early_minutes())
           and not exists (select 1 from public.time_punches q where q.shift_id = p.shift_id
                             and q.organization_id = p.organization_id
                             and (q.clock_in_at, q.id) > (p.clock_in_at, p.id)),
         p.clock_out_at is null and p.clock_in_at < now() - make_interval(hours => private.time_clock_missed_out_hours()),
         p.shift_id is null
  from public.time_punches p
  join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
  left join public.shifts s on s.id = p.shift_id and s.organization_id = p.organization_id
  where p.person_id in (select private.my_person_ids())
    and p.clock_in_at >= (p_from::timestamp at time zone 'UTC') - interval '48 hours'
    and p.clock_in_at < ((p_to + 1)::timestamp at time zone 'UTC') + interval '48 hours'
    and p.clock_in_at >= (p_from::timestamp at time zone l.timezone)
    and p.clock_in_at < ((p_to + 1)::timestamp at time zone l.timezone)
    and public.has_permission(p.organization_id, p.location_id, 'time_clock', 'view')
  order by p.clock_in_at desc, p.id
  limit private.max_time_clock_rows();
end;
$$;

-- ===========================================================================
-- L6: clock_in names the location of the open punch
-- ===========================================================================
-- Same signature and rules as 20261213000100. Changed: 'you are already clocked in at <location>'
-- (the location of the caller's own open punch).
create or replace function public.clock_in(p_location_id uuid, p_shift_id uuid default null, p_client_submission_id uuid default null)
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
  v_shift uuid;
  v_now timestamptz := now();
  v_p public.time_punches%rowtype;
  v_open text;
begin
  select * into v_l from public.locations l where l.id = p_location_id;
  v_me := private.time_clock_me(v_l);
  if p_client_submission_id is null then
    raise exception 'a punch needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  v_prev := private.clock_in_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('time_clock_punch');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  perform private.lock_time_clock_person(v_me);
  -- A concurrent retry with the same submission id may have won while this waited for the lock.
  v_prev := private.clock_in_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;
  select l.name into v_open
  from public.time_punches p join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
  where p.person_id = v_me and p.clock_out_at is null;
  if found then
    raise exception 'you are already clocked in at %', v_open using errcode = 'invalid_parameter_value';
  end if;
  if private.time_punch_overlaps(v_l.organization_id, v_me, v_now, null, null) then
    raise exception 'that overlaps another punch' using errcode = 'invalid_parameter_value';
  end if;

  if p_shift_id is not null then
    select s.id into v_shift
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    where s.id = p_shift_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
      and s.assigned_person_id = v_me and s.status = 'scheduled' and sc.status = 'published'
      and s.starts_at <= v_now + make_interval(mins => private.time_clock_link_minutes()) and s.ends_at > v_now;
    if v_shift is null then
      raise exception 'that is not your shift here' using errcode = 'invalid_parameter_value';
    end if;
  else
    select s.id into v_shift
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    where s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.assigned_person_id = v_me
      and s.status = 'scheduled' and sc.status = 'published'
      and s.starts_at <= v_now + make_interval(mins => private.time_clock_link_minutes()) and s.ends_at > v_now
    order by abs(extract(epoch from s.starts_at - v_now)), s.starts_at, s.id
    limit 1;
  end if;

  begin
    insert into public.time_punches (organization_id, location_id, person_id, shift_id, clock_in_at, source,
                                     client_submission_id)
    values (v_l.organization_id, v_l.id, v_me, v_shift, v_now, 'app', p_client_submission_id)
    returning * into v_p;
  exception when unique_violation or exclusion_violation then
    v_prev := private.clock_in_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'you are already clocked in' using errcode = 'invalid_parameter_value';
  end;
  return v_p.id;
end;
$$;

-- ===========================================================================
-- L6, L8: clock_out takes the punch id and may close a punch while the module is off
-- ===========================================================================
-- Clock the caller out of their open punch p_punch_id now, with p_break_minutes (0 to 480, shorter
-- than the time worked). p_punch_id: required, one of the caller's own punches and still open ('you
-- are not clocked in', 22023, for anything else: unknown, someone else's, or closed). Allowed with
-- time_clock >= edit at the punch's location, or while time_clock is off there (L6: closing only).
-- p_client_submission_id: required; the same person sending it again for the same punch gets the
-- punch back (nothing written, no write limit spent); for another punch 'that submission id was
-- already used'. A punch open more than 24 hours: 'this punch is over 24 hours long; ask a manager
-- to fix it'. Returns the punch's id.
drop function public.clock_out(integer, uuid);
create function public.clock_out(p_punch_id uuid, p_break_minutes integer default 0,
                                 p_client_submission_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_me uuid[];
  v_p public.time_punches%rowtype;
  v_now timestamptz := now();
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  v_me := array(select private.my_person_ids());
  if cardinality(v_me) = 0 then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a punch needs a submission id' using errcode = 'invalid_parameter_value';
  end if;
  -- A replay: the punch this id already closed.
  select * into v_p from public.time_punches p
  where p.person_id = any (v_me) and p.clock_out_submission_id = p_client_submission_id;
  if found then
    if v_p.id is distinct from p_punch_id then
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    if not private.time_clock_may_close_own(v_p.organization_id, v_p.location_id, v_p.person_id) then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    return v_p.id;
  end if;
  select * into v_p from public.time_punches p where p.id = p_punch_id and p.person_id = any (v_me);
  if not found or v_p.clock_out_at is not null then
    raise exception 'you are not clocked in' using errcode = 'invalid_parameter_value';
  end if;
  if not private.time_clock_may_close_own(v_p.organization_id, v_p.location_id, v_p.person_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('time_clock_punch');
  if p_break_minutes is null or p_break_minutes not between 0 and 480 then
    raise exception 'a break is 0 to 480 minutes' using errcode = 'invalid_parameter_value';
  end if;
  perform private.lock_time_clock_person(v_p.person_id);
  select * into v_p from public.time_punches p where p.id = v_p.id for update;
  if v_p.clock_out_at is not null then
    -- A concurrent retry with the same submission id closed it while this waited.
    if v_p.clock_out_submission_id = p_client_submission_id then
      return v_p.id;
    end if;
    raise exception 'you are not clocked in' using errcode = 'invalid_parameter_value';
  end if;
  if v_now > v_p.clock_in_at + interval '24 hours' then
    raise exception 'this punch is over 24 hours long; ask a manager to fix it' using errcode = 'invalid_parameter_value';
  end if;
  if make_interval(mins => p_break_minutes) >= v_now - v_p.clock_in_at then
    raise exception 'the break must be shorter than the time worked' using errcode = 'invalid_parameter_value';
  end if;
  begin
    update public.time_punches p
    set clock_out_at = v_now, break_minutes = p_break_minutes, clock_out_submission_id = p_client_submission_id
    where p.id = v_p.id;
  exception when unique_violation then
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;
  return v_p.id;
end;
$$;

-- The caller's own open punches (at most one per person of theirs), whatever the module switch
-- says (L6: so a punch left open when time_clock was switched off can still be closed): the punch,
-- its organization and location, the location's name and zone, and the clock-in time.
create function public.my_open_punch()
returns table (punch_id uuid, organization_id uuid, location_id uuid, location_name text, location_timezone text,
               clock_in_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  return query
  select p.id, p.organization_id, p.location_id, l.name, l.timezone, p.clock_in_at
  from public.time_punches p
  join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
  where p.person_id in (select private.my_person_ids()) and p.clock_out_at is null
  order by p.clock_in_at desc, p.id
  limit 50;
end;
$$;

-- ===========================================================================
-- L1, L2, L3, L6: fixes
-- ===========================================================================
-- Same signature and rules as 20261213000100, plus:
--   * L6: while time_clock is off at the punch's location, an organization-scope time_clock admin
--     may close the punch if it is still open (the same clock-in, a clock-out); anything else 'not
--     allowed';
--   * L2: never a punch of the caller ('you cannot fix your own punches', private.time_clock_is_mine);
--   * L1: the tier rule ('you can only fix the punches of people below you', 42501);
--   * L3: an overlap at another location reads 'that person already has a punch at that time'.
create or replace function public.admin_fix_punch(
  p_punch_id uuid, p_clock_in_at timestamptz, p_clock_out_at timestamptz, p_break_minutes integer, p_reason text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p public.time_punches%rowtype;
  v_me uuid;
  v_reason text := btrim(p_reason);
  v_id uuid;
  v_closing_only boolean := false;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.time_punches p where p.id = p_punch_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if public.has_permission(v_p.organization_id, v_p.location_id, 'time_clock', 'admin') is not true then
    if private.module_enabled_at(v_p.location_id, 'time_clock')
       or public.has_permission(v_p.organization_id, null, 'time_clock', 'admin') is not true
       or v_p.clock_out_at is not null or p_clock_out_at is null
       or p_clock_in_at is distinct from v_p.clock_in_at then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    v_closing_only := true;
  end if;
  if private.time_clock_is_mine(v_p.organization_id, v_p.person_id) then
    raise exception 'you cannot fix your own punches' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_p.organization_id);
  if v_me is null then
    -- A platform admin with no person here cannot sign the history row.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not private.time_clock_outranks(v_p.organization_id, v_p.location_id, v_p.person_id) then
    raise exception 'you can only fix the punches of people below you' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('time_clock_fix');
  if v_reason is null or char_length(v_reason) not between 1 and 500 then
    raise exception 'say why (1 to 500 characters)' using errcode = 'invalid_parameter_value';
  end if;
  perform private.lock_time_clock_person(v_p.person_id);
  select * into v_p from public.time_punches p where p.id = p_punch_id for update;
  if v_closing_only and (v_p.clock_out_at is not null or p_clock_in_at is distinct from v_p.clock_in_at) then
    -- Closed (or moved) while this waited for the lock.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.check_punch_times(p_clock_in_at, p_clock_out_at, p_break_minutes, v_p.clock_out_at is null);
  if (v_p.clock_in_at, v_p.clock_out_at, v_p.break_minutes)
     is not distinct from (p_clock_in_at, p_clock_out_at, p_break_minutes) then
    raise exception 'the punch already has those times' using errcode = 'invalid_parameter_value';
  end if;
  perform private.raise_punch_overlap(private.time_punch_overlap_where(
    v_p.organization_id, v_p.person_id, p_clock_in_at, p_clock_out_at, v_p.id, v_p.location_id));
  begin
    update public.time_punches p
    set clock_in_at = p_clock_in_at, clock_out_at = p_clock_out_at, break_minutes = p_break_minutes
    where p.id = v_p.id;
  exception when exclusion_violation then
    raise exception 'that person already has a punch at that time' using errcode = 'invalid_parameter_value';
  end;
  insert into public.time_punch_edits (organization_id, location_id, punch_id, old_clock_in_at, old_clock_out_at,
                                       old_break_minutes, new_clock_in_at, new_clock_out_at, new_break_minutes, reason,
                                       edited_by_person_id)
  values (v_p.organization_id, v_p.location_id, v_p.id, v_p.clock_in_at, v_p.clock_out_at, v_p.break_minutes,
          p_clock_in_at, p_clock_out_at, p_break_minutes, v_reason, v_me)
  returning id into v_id;
  return v_id;
end;
$$;

-- Same signature and rules as 20261213000100, plus L2 (private.time_clock_is_mine), L1 (the tier
-- rule) and L3 (an overlap at another location names no location).
create or replace function public.admin_add_punch(
  p_person_id uuid, p_location_id uuid, p_clock_in_at timestamptz, p_clock_out_at timestamptz,
  p_break_minutes integer, p_reason text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_reason text := btrim(p_reason);
  v_shift uuid;
  v_p public.time_punches%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if private.time_clock_is_mine(v_l.organization_id, p_person_id) then
    raise exception 'you cannot fix your own punches' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('time_clock_fix');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if not private.time_clock_user(v_l.organization_id, v_l.id, p_person_id) then
    raise exception 'that person cannot use the time clock here' using errcode = 'invalid_parameter_value';
  end if;
  if not private.time_clock_outranks(v_l.organization_id, v_l.id, p_person_id) then
    raise exception 'you can only fix the punches of people below you' using errcode = 'insufficient_privilege';
  end if;
  if v_reason is null or char_length(v_reason) not between 1 and 500 then
    raise exception 'say why (1 to 500 characters)' using errcode = 'invalid_parameter_value';
  end if;
  perform private.check_punch_times(p_clock_in_at, p_clock_out_at, p_break_minutes, false);
  perform private.lock_time_clock_person(p_person_id);
  perform private.raise_punch_overlap(private.time_punch_overlap_where(
    v_l.organization_id, p_person_id, p_clock_in_at, p_clock_out_at, null, v_l.id));
  select s.id into v_shift
  from public.shifts s
  join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
  where s.organization_id = v_l.organization_id and s.location_id = v_l.id and s.assigned_person_id = p_person_id
    and s.status = 'scheduled' and sc.status = 'published'
    and s.starts_at < p_clock_out_at and s.ends_at > p_clock_in_at
  order by least(s.ends_at, p_clock_out_at) - greatest(s.starts_at, p_clock_in_at) desc, s.starts_at, s.id
  limit 1;
  begin
    insert into public.time_punches (organization_id, location_id, person_id, shift_id, clock_in_at, clock_out_at,
                                     break_minutes, source, created_by_person_id)
    values (v_l.organization_id, v_l.id, p_person_id, v_shift, p_clock_in_at, p_clock_out_at, p_break_minutes,
            'admin_fix', v_me)
    returning * into v_p;
  exception when exclusion_violation then
    raise exception 'that person already has a punch at that time' using errcode = 'invalid_parameter_value';
  end;
  insert into public.time_punch_edits (organization_id, location_id, punch_id, new_clock_in_at, new_clock_out_at,
                                       new_break_minutes, reason, edited_by_person_id)
  values (v_p.organization_id, v_p.location_id, v_p.id, p_clock_in_at, p_clock_out_at, p_break_minutes, v_reason, v_me);
  return v_p.id;
end;
$$;

revoke all on function
  public.clock_out(uuid, integer, uuid),
  public.my_open_punch(),
  public.time_clock_day(uuid, date)
from public, anon, authenticated;
grant execute on function
  public.clock_out(uuid, integer, uuid),
  public.my_open_punch(),
  public.time_clock_day(uuid, date)
to authenticated, service_role;

-- ===========================================================================
-- M1, L5: the sweep
-- ===========================================================================
-- Same signature, payloads, caps and limit as 20261213000100. Changed:
--   * first, every location (not archived, time_clock on) without a start gets one now (L5);
--   * no-shows: only shifts that started at or after private.time_clock_sweep_since(location) (L5);
--     a shift is covered by a punch linked to it or an overlapping punch of its person at the same
--     location (M1: a punch elsewhere does not cover it);
--   * missed clock-outs: only punches that began at or after private.time_clock_sweep_since(location).
create or replace function public.flag_time_clock_exceptions(p_limit integer default 500)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_s record;
  v_p record;
  v_ns public.time_clock_no_shows%rowtype;
  v_ev uuid;
  v_n integer := 0;
  v_now timestamptz := now();
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;

  insert into private.time_clock_sweep_state (location_id, organization_id, started_at)
  select l.id, l.organization_id, v_now
  from public.locations l
  where l.archived_at is null and private.module_enabled_at(l.id, 'time_clock')
  on conflict (location_id) do nothing;

  for v_s in
    select s.id, s.organization_id, s.location_id, s.assigned_person_id, s.starts_at, s.ends_at
    from public.shifts s
    join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
    join public.locations l on l.id = s.location_id and l.organization_id = s.organization_id
    where s.status = 'scheduled' and s.assigned_person_id is not null and sc.status = 'published'
      and l.archived_at is null
      and s.starts_at <= v_now - make_interval(mins => private.time_clock_no_show_minutes())
      and s.starts_at > v_now - make_interval(hours => private.time_clock_no_show_lookback_hours())
      and s.starts_at >= private.time_clock_sweep_since(s.location_id)
      and not exists (select 1 from public.time_clock_no_shows n where n.shift_id = s.id)
      and not exists (select 1 from public.time_punches p where p.shift_id = s.id and p.organization_id = s.organization_id)
      and not exists (select 1 from public.time_punches p
                      where p.organization_id = s.organization_id and p.person_id = s.assigned_person_id
                        and p.location_id = s.location_id
                        and p.clock_in_at < s.ends_at and coalesce(p.clock_out_at, v_now) > s.starts_at)
      and private.module_enabled_at(s.location_id, 'time_clock')
      and private.time_clock_user(s.organization_id, s.location_id, s.assigned_person_id)
    order by s.starts_at, s.id
    limit p_limit
  loop
    v_ns := null;
    insert into public.time_clock_no_shows (organization_id, location_id, shift_id, person_id, shift_starts_at)
    values (v_s.organization_id, v_s.location_id, v_s.id, v_s.assigned_person_id, v_s.starts_at)
    on conflict (shift_id) do nothing
    returning * into v_ns;
    -- A concurrent run recorded it first.
    continue when v_ns.id is null;
    if public.consume_rate_limit('shift.no_show', v_s.organization_id::text || ':' || v_s.location_id::text,
                                 private.max_time_clock_events_per_hour(), 3600) then
      v_ev := private.emit_event(
        v_s.organization_id, v_s.location_id, 'shift.no_show', 'shifts', v_s.id,
        jsonb_build_object('shift_id', v_s.id, 'location_id', v_s.location_id, 'person_id', v_s.assigned_person_id,
                           'starts_at', v_s.starts_at, 'ends_at', v_s.ends_at, 'anchor_at', v_s.starts_at));
      update public.time_clock_no_shows n set event_id = v_ev where n.id = v_ns.id;
      v_n := v_n + 1;
    end if;
  end loop;

  for v_p in
    select p.id, p.organization_id, p.location_id, p.person_id, p.clock_in_at
    from public.time_punches p
    join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
    where p.clock_out_at is null and p.missed_clock_out_flagged_at is null
      and p.clock_in_at < v_now - make_interval(hours => private.time_clock_missed_out_hours())
      and p.clock_in_at >= private.time_clock_sweep_since(p.location_id)
      and l.archived_at is null
      and private.module_enabled_at(p.location_id, 'time_clock')
    order by p.clock_in_at, p.id
    limit p_limit
    for update of p skip locked
  loop
    v_ev := null;
    if public.consume_rate_limit('time_punch.missed_clock_out', v_p.organization_id::text || ':' || v_p.location_id::text,
                                 private.max_time_clock_events_per_hour(), 3600) then
      v_ev := private.emit_event(
        v_p.organization_id, v_p.location_id, 'time_punch.missed_clock_out', 'time_punches', v_p.id,
        jsonb_build_object('punch_id', v_p.id, 'location_id', v_p.location_id, 'person_id', v_p.person_id,
                           'clock_in_at', v_p.clock_in_at, 'anchor_at', v_p.clock_in_at));
      v_n := v_n + 1;
    end if;
    update public.time_punches p
    set missed_clock_out_flagged_at = v_now, missed_clock_out_event_id = v_ev
    where p.id = v_p.id and p.missed_clock_out_flagged_at is null;
  end loop;
  return v_n;
end;
$$;

-- Same signature as 20261213000100. Changed: shift.no_show tells the time_clock admins at the
-- location only (L4), and a punch of the person at another location no longer stops it (M1).
create or replace function public.worker_time_clock_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_s public.shifts%rowtype;
  v_p public.time_punches%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found then
    return;
  end if;
  if v_ev.type = 'shift.no_show' and v_ev.entity_table = 'shifts' then
    select * into v_s from public.shifts s where s.id = v_ev.entity_id and s.organization_id = v_ev.organization_id;
    if not found or v_s.status <> 'scheduled' or v_s.assigned_person_id is null
       or (v_ev.payload ->> 'person_id') is distinct from v_s.assigned_person_id::text
       or exists (select 1 from public.time_punches p where p.shift_id = v_s.id and p.organization_id = v_s.organization_id)
       or exists (select 1 from public.time_punches p
                  where p.organization_id = v_s.organization_id and p.person_id = v_s.assigned_person_id
                    and p.location_id = v_s.location_id
                    and p.clock_in_at < v_s.ends_at and coalesce(p.clock_out_at, now()) > v_s.starts_at) then
      return;
    end if;
    return query
    select x, 'no_show'::text
    from private.staffing_location_people(v_s.organization_id, v_s.location_id, 'time_clock', 'admin') x
    where x <> v_s.assigned_person_id
    order by x;
    return;
  end if;
  if v_ev.type = 'time_punch.missed_clock_out' and v_ev.entity_table = 'time_punches' then
    select * into v_p from public.time_punches p where p.id = v_ev.entity_id and p.organization_id = v_ev.organization_id;
    if not found or v_p.clock_out_at is not null then
      return;
    end if;
    return query
    select r.person_id, r.reason
    from (select v_p.person_id as person_id, 'own_punch'::text as reason
          where private.time_clock_user(v_p.organization_id, v_p.location_id, v_p.person_id)
          union all
          select x, 'time_clock_admin'::text
          from private.staffing_location_people(v_p.organization_id, v_p.location_id, 'time_clock', 'admin') x
          where x <> v_p.person_id) r
    order by r.reason, r.person_id;
  end if;
end;
$$;
