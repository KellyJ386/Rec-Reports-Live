-- Phase 15, piece 3: recurring reminders (module `communications`, domain `reminders`).
--
-- An admin writes a reminder once ("Check the first aid kits") and picks when it repeats: on days of
-- the week, or on a day of the month, at a local time. When it is due, the people it is for get a
-- notification (screen, email and push follow each person's own settings, like every other one).
--
--   reminders       per location: title, optional text, who it is for (everyone who works there, whoever
--                   is on shift then, or one job title), the repeat, an optional screen to open.
--                   active / paused; archived_at. starts_at: nothing before it is sent (set when the
--                   reminder is made, resumed, or its time changes), so a new one never fires for
--                   this morning.
--   reminder_runs   the sweep's memory: one row per (reminder, due time), so a reminder goes out once.
--
-- emit_due_reminders (service only, run by the existing /api/cron/task-overdue job every 15 minutes,
-- so no job schedule changes) writes a run and one reminder.due event for each time that came due in
-- the last two hours; an older one (the job was down) is not sent late. The event carries ids and
-- times only. Who gets it is worked out when it is sent (worker_reminder_recipients).
--
-- A local time that does not exist (spring forward) lands an hour later; a day of the month past the
-- end of a short month is its last day.

create function private.max_active_reminders_per_location()
returns integer language sql immutable set search_path = '' as $$ select 50 $$;
create function private.reminder_lookback()
returns interval language sql immutable set search_path = '' as $$ select interval '2 hours' $$;
create function private.reminder_screens()
returns text[] language sql immutable set search_path = ''
as $$ select array['checklists', 'readings', 'headcounts', 'log', 'report', 'maintenance', 'schedule', 'time', 'documents', 'my-work'] $$;
revoke all on function private.max_active_reminders_per_location(), private.reminder_lookback(), private.reminder_screens()
from public, anon, authenticated;

create table public.reminders (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  title text not null check (char_length(title) between 1 and 100 and title = btrim(title)),
  body text check (body is null or (char_length(body) between 1 and 500 and body = btrim(body))),
  audience text not null check (audience in ('everyone', 'on_shift', 'job_title')),
  job_title_id uuid,
  repeats text not null check (repeats in ('weekly', 'monthly')),
  days_of_week integer[],                   -- weekly: ISO 1 (Monday) .. 7 (Sunday)
  day_of_month integer check (day_of_month is null or day_of_month between 1 and 31),
  at_time time not null,                    -- local time of the location
  screen text,                              -- the staff screen the notification opens (null: home)
  status text not null default 'active' check (status in ('active', 'paused')),
  starts_at timestamptz not null default now(),
  created_by_person_id uuid,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  constraint reminders_audience check ((audience = 'job_title') = (job_title_id is not null)),
  constraint reminders_days check (private.valid_iso_days(days_of_week)),
  constraint reminders_repeat check (
    (repeats = 'weekly' and days_of_week is not null and day_of_month is null)
    or (repeats = 'monthly' and days_of_week is null and day_of_month is not null)),
  constraint reminders_screen check (screen is null or screen = any (private.reminder_screens())),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (job_title_id, organization_id) references public.job_titles (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create index reminders_location_idx on public.reminders (organization_id, location_id);
create index reminders_job_title_idx on public.reminders (job_title_id, organization_id) where job_title_id is not null;
create index reminders_created_by_idx on public.reminders (created_by_person_id, organization_id) where created_by_person_id is not null;

create table public.reminder_runs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  reminder_id uuid not null,
  due_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (reminder_id, due_at),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (reminder_id, organization_id, location_id) references public.reminders (id, organization_id, location_id)
);
create index reminder_runs_reminder_idx on public.reminder_runs (reminder_id, organization_id, location_id);
create index reminder_runs_location_idx on public.reminder_runs (organization_id, location_id, due_at);

do $$
declare
  r record;
begin
  for r in
    select c.relname, a.attname
    from pg_catalog.pg_attribute a
    join pg_catalog.pg_class c on c.oid = a.attrelid
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
      and c.relname in ('reminders', 'reminder_runs')
      and a.attnum > 0 and not a.attisdropped
      and a.atttypid in ('timestamptz'::regtype, 'timestamp'::regtype, 'date'::regtype)
    order by c.relname, a.attnum
  loop
    execute format('alter table public.%I add constraint %I check (%I is null or isfinite(%I))',
                   r.relname, left('finite_' || r.attname, 63), r.attname, r.attname);
  end loop;
end;
$$;

create trigger reminders_timestamps before insert or update on public.reminders
  for each row execute function private.tg_set_timestamps();
create trigger reminders_immutable before update on public.reminders
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'created_by_person_id');
create trigger reminder_runs_timestamps before insert or update on public.reminder_runs
  for each row execute function private.tg_set_timestamps();
create trigger reminder_runs_immutable before update on public.reminder_runs
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'reminder_id', 'due_at');

do $$
begin
  perform private.enable_audit('public.reminders', 'id', array['title', 'body']);
  perform private.enable_audit('public.reminder_runs');
end;
$$;

alter table public.reminders enable row level security;
alter table public.reminder_runs enable row level security;
create policy reminders_select on public.reminders for select to authenticated
  using (public.has_permission(organization_id, location_id, 'communications', 'admin'));
create policy reminder_runs_select on public.reminder_runs for select to authenticated
  using (public.has_permission(organization_id, location_id, 'communications', 'admin'));
revoke all on table public.reminders, public.reminder_runs from public, anon, authenticated, service_role;
grant select on table public.reminders, public.reminder_runs to authenticated;

-- ===========================================================================
-- When a reminder is due
-- ===========================================================================
-- The due times of a repeat in (p_from, p_to], from local dates.
create function private.reminder_times(p_repeats text, p_days_of_week integer[], p_day_of_month integer, p_at_time time,
                                       p_timezone text, p_from timestamptz, p_to timestamptz)
returns setof timestamptz
language sql
stable
set search_path = ''
as $$
  select s.at
  from generate_series((p_from at time zone p_timezone)::date::timestamp - interval '1 day',
                       (p_to at time zone p_timezone)::date::timestamp + interval '1 day', interval '1 day') g (d)
  cross join lateral (select (g.d::date + p_at_time) at time zone p_timezone as at) s
  where s.at > p_from and s.at <= p_to
    and case p_repeats
          when 'weekly' then extract(isodow from g.d)::integer = any (p_days_of_week)
          else extract(day from g.d)::integer
               = least(p_day_of_month, extract(day from (date_trunc('month', g.d) + interval '1 month - 1 day'))::integer)
        end
  order by s.at
$$;
revoke all on function private.reminder_times(text, integer[], integer, time, text, timestamptz, timestamptz)
from public, anon, authenticated;

-- ===========================================================================
-- Admin
-- ===========================================================================
create function public.save_reminder(
  p_location_id uuid, p_title text, p_audience text, p_repeats text, p_at_time time, p_days_of_week integer[] default null,
  p_day_of_month integer default null, p_body text default null, p_job_title_id uuid default null, p_screen text default null,
  p_reminder_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_r public.reminders%rowtype;
  v_title text := nullif(btrim(p_title), '');
  v_body text := nullif(btrim(p_body), '');
  v_days integer[];
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'communications', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_reminder_id is not null then
    select * into v_r from public.reminders r where r.id = p_reminder_id;
    if not found or v_r.organization_id <> v_l.organization_id or v_r.location_id <> v_l.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('reminder_config');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_title is null or char_length(v_title) > 100 then
    raise exception 'a reminder needs 1 to 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_body) > 500 then
    raise exception 'the details have at most 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_audience is null or p_audience not in ('everyone', 'on_shift', 'job_title') then
    raise exception 'choose who gets the reminder' using errcode = 'invalid_parameter_value';
  end if;
  if (p_audience = 'job_title') <> (p_job_title_id is not null) then
    raise exception 'choose a job title only for a job title reminder' using errcode = 'invalid_parameter_value';
  end if;
  if p_job_title_id is not null and p_job_title_id is distinct from v_r.job_title_id and not exists (
       select 1 from public.job_titles j where j.id = p_job_title_id and j.organization_id = v_l.organization_id and j.archived_at is null) then
    raise exception 'unknown job title' using errcode = 'invalid_parameter_value';
  end if;
  if p_at_time is null or p_at_time >= time '24:00' then
    raise exception 'a reminder needs a time of day' using errcode = 'invalid_parameter_value';
  end if;
  if p_repeats = 'weekly' then
    select array_agg(distinct d order by d) into v_days from unnest(p_days_of_week) d;
    if v_days is null or array_position(v_days, null) is not null or not (v_days <@ array[1, 2, 3, 4, 5, 6, 7]) or p_day_of_month is not null then
      raise exception 'choose the days of the week' using errcode = 'invalid_parameter_value';
    end if;
  elsif p_repeats = 'monthly' then
    if p_day_of_month is null or p_day_of_month not between 1 and 31 or p_days_of_week is not null then
      raise exception 'choose a day of the month' using errcode = 'invalid_parameter_value';
    end if;
  else
    raise exception 'choose weekly or monthly' using errcode = 'invalid_parameter_value';
  end if;
  if p_screen is not null and not (p_screen = any (private.reminder_screens())) then
    raise exception 'unknown screen' using errcode = 'invalid_parameter_value';
  end if;

  if p_reminder_id is not null then
    select * into v_r from public.reminders r where r.id = p_reminder_id for update;
    if v_r.archived_at is not null then
      raise exception 'this reminder is archived' using errcode = 'invalid_parameter_value';
    end if;
    update public.reminders r
    set title = v_title, body = v_body, audience = p_audience, job_title_id = p_job_title_id, repeats = p_repeats,
        days_of_week = v_days, day_of_month = p_day_of_month, at_time = p_at_time, screen = p_screen,
        starts_at = case when (r.repeats, r.days_of_week, r.day_of_month, r.at_time)
                              is distinct from (p_repeats, v_days, p_day_of_month, p_at_time) then now() else r.starts_at end
    where r.id = v_r.id;
    return v_r.id;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('reminders:' || v_l.id::text, 0));
  -- The same active reminder again (a retry after a lost answer) is the one that is there already.
  select * into v_r from public.reminders r
  where r.location_id = v_l.id and r.organization_id = v_l.organization_id and r.status = 'active' and r.archived_at is null
    and (r.title, r.body, r.audience, r.job_title_id, r.repeats, r.days_of_week, r.day_of_month, r.at_time, r.screen)
        is not distinct from (v_title, v_body, p_audience, p_job_title_id, p_repeats, v_days, p_day_of_month, p_at_time, p_screen)
  order by r.created_at, r.id limit 1;
  if found then
    return v_r.id;
  end if;
  if (select count(*) from public.reminders r where r.location_id = v_l.id and r.organization_id = v_l.organization_id
      and r.archived_at is null) >= private.max_active_reminders_per_location() then
    raise exception 'a location holds at most 50 reminders' using errcode = 'check_violation';
  end if;
  insert into public.reminders (organization_id, location_id, title, body, audience, job_title_id, repeats, days_of_week, day_of_month,
                                at_time, screen, created_by_person_id)
  values (v_l.organization_id, v_l.id, v_title, v_body, p_audience, p_job_title_id, p_repeats, v_days, p_day_of_month, p_at_time,
          p_screen, public.current_person_id(v_l.organization_id))
  returning * into v_r;
  return v_r.id;
end;
$$;

-- p_status: active, paused or archived (an archived one stays archived).
create function public.set_reminder_status(p_reminder_id uuid, p_status text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.reminders%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.reminders r where r.id = p_reminder_id;
  if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'communications', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('reminder_config');
  if p_status is null or p_status not in ('active', 'paused', 'archived') then
    raise exception 'choose on, paused or archived' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_r from public.reminders r where r.id = p_reminder_id for update;
  if v_r.archived_at is not null then
    if p_status = 'archived' then
      return;
    end if;
    raise exception 'this reminder is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_status = 'archived' then
    update public.reminders r set archived_at = now() where r.id = v_r.id;
  else
    update public.reminders r
    set status = p_status, starts_at = case when p_status = 'active' then now() else r.starts_at end
    where r.id = v_r.id and r.status <> p_status;
  end if;
end;
$$;

-- ===========================================================================
-- The sweep and the worker reads (service only)
-- ===========================================================================
create function public.emit_due_reminders(p_limit integer default 500)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r record;
  v_run uuid;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  for v_r in
    select r.id, r.organization_id, r.location_id, t.at
    from public.reminders r
    join public.locations l on l.id = r.location_id and l.organization_id = r.organization_id
    cross join lateral private.reminder_times(r.repeats, r.days_of_week, r.day_of_month, r.at_time, l.timezone,
                                              greatest(r.starts_at, now() - private.reminder_lookback()), now()) t (at)
    where r.status = 'active' and r.archived_at is null and l.archived_at is null
      and private.module_enabled_at(r.location_id, 'communications')
      and not exists (select 1 from public.reminder_runs x where x.reminder_id = r.id and x.due_at = t.at)
    order by t.at, r.id
    limit p_limit
  loop
    v_run := null;
    insert into public.reminder_runs (organization_id, location_id, reminder_id, due_at)
    values (v_r.organization_id, v_r.location_id, v_r.id, v_r.at)
    on conflict (reminder_id, due_at) do nothing
    returning id into v_run;
    continue when v_run is null;   -- another run of the job wrote it first
    perform private.emit_event(
      v_r.organization_id, v_r.location_id, 'reminder.due', 'reminder_runs', v_run,
      jsonb_build_object('reminder_run_id', v_run, 'reminder_id', v_r.id, 'location_id', v_r.location_id, 'due_at', v_r.at,
                         'anchor_at', v_r.at));
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

-- What the notification says: the admin's own words and the place.
create function public.worker_reminder_for_event(p_event_id uuid)
returns table (reminder_id uuid, organization_id uuid, location_id uuid, location_name text, title text, body text, screen text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select r.id, r.organization_id, r.location_id, l.name, r.title, r.body, r.screen
  from public.outbox_events e
  join public.reminder_runs x on x.id = e.entity_id and x.organization_id = e.organization_id
  join public.reminders r on r.id = x.reminder_id and r.organization_id = x.organization_id
  join public.locations l on l.id = r.location_id and l.organization_id = r.organization_id
  where e.id = p_event_id and e.type = 'reminder.due' and e.entity_table = 'reminder_runs';
end;
$$;

-- Who gets it, from the current state: people who may read communications there, narrowed to those on
-- shift at the due time or holding the job title there. Nobody once it is paused or archived.
create function public.worker_reminder_recipients(p_event_id uuid)
returns table (person_id uuid)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_x public.reminder_runs%rowtype;
  v_r public.reminders%rowtype;
begin
  perform private.assert_service_caller();
  select x.* into v_x
  from public.outbox_events e
  join public.reminder_runs x on x.id = e.entity_id and x.organization_id = e.organization_id
  where e.id = p_event_id and e.type = 'reminder.due' and e.entity_table = 'reminder_runs';
  if not found then
    return;
  end if;
  select * into v_r from public.reminders r where r.id = v_x.reminder_id and r.organization_id = v_x.organization_id;
  if not found or v_r.status <> 'active' or v_r.archived_at is not null then
    return;
  end if;
  return query
  select p.id
  from private.staffing_location_people(v_r.organization_id, v_r.location_id, 'communications', 'view') p (id)
  where case v_r.audience
          when 'on_shift' then p.id = any (private.on_duty_person_ids(v_r.organization_id, v_r.location_id, v_x.due_at))
          when 'job_title' then exists (
            select 1 from public.person_job_titles t
            join public.job_titles j on j.id = t.job_title_id and j.organization_id = t.organization_id
            where t.organization_id = v_r.organization_id and t.person_id = p.id and t.job_title_id = v_r.job_title_id
              and j.archived_at is null and (t.location_id is null or t.location_id = v_r.location_id))
          else exists (
            select 1 from public.role_assignments a
            where a.organization_id = v_r.organization_id and a.person_id = p.id
              and (a.location_id is null or a.location_id = v_r.location_id))
        end
  order by p.id;
end;
$$;

revoke all on function
  public.save_reminder(uuid, text, text, text, time, integer[], integer, text, uuid, text, uuid),
  public.set_reminder_status(uuid, text),
  public.emit_due_reminders(integer),
  public.worker_reminder_for_event(uuid),
  public.worker_reminder_recipients(uuid)
from public, anon, authenticated, service_role;
grant execute on function
  public.save_reminder(uuid, text, text, text, time, integer[], integer, text, uuid, text, uuid),
  public.set_reminder_status(uuid, text)
to authenticated, service_role;
grant execute on function
  public.emit_due_reminders(integer),
  public.worker_reminder_for_event(uuid),
  public.worker_reminder_recipients(uuid)
to service_role;

-- The sweep's memory is housekeeping: 90 days, no archive.
insert into private.retention_registry (record_type, label, root_table, ts_column, module_key, floor_days, default_days,
                                        archivable, configurable, location_mode, sort_order)
values ('reminder_runs', 'Sent reminders', 'reminder_runs', 'due_at', null, 90, 90, false, false, 'none', 205);
