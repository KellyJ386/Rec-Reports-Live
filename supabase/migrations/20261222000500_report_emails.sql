-- Slice 7e (docs/plans/phase-7-records.md "Slice 7e"): weekly, monthly, quarterly and year-end report
-- emails. Built on the slice 7d report data functions (20261222000400).
--
--   period_report_recipients  who gets which period's email at a location, stored ONLY where it
--                             differs from the default. The default: a person with `reports` = admin
--                             at the location gets every period; everyone else gets none. A row
--                             with enabled = false turns a default recipient off; enabled = true
--                             turns someone else on (they still need `reports` >= view there when
--                             the email goes out).
--   period_report_runs        one row per (location, period, start_date): the idempotency key of the
--                             sweep. Its event, how many people got the email and when.
--
-- The daily sweep (public.emit_period_report_events, service only; the wiring migration schedules
-- it) looks at every location that is not archived and has `reports` on, in the location's time
-- zone: a week is due on the organization's first weekday (organization_settings.week_starts_on), a
-- month on the 1st, a quarter on Jan 1 / Apr 1 / Jul 1 / Oct 1, the year on Jan 1, each with a
-- 2-day catch-up window (so a missed day or two still sends it, once). A due period gets one run row
-- and one period_report.due event (ids, the period and the dates only). Running it again sends
-- nothing again.
--
-- The drain handler (src/domains/reports/worker) reads the place, the recipients (each with the
-- report modules they may see) and a summary of counts built by the 7d data functions, all through
-- the service-only worker_* functions below (never a table read), and sends one notification per
-- recipient through worker_send_period_report: in the app and by email, never by push. Counts only;
-- never a name, a summary, a note or an injury detail. create_notification is idempotent on (event,
-- person, kind), so a re-run sends nothing twice.
--
-- Writes: set_period_report_recipient (reports admin at the location; 120 per 10 minutes, counted in
-- the rate limiter directly so private.write_limits() is left as it is). Tenants get SELECT only.

-- ===========================================================================
-- Constants
-- ===========================================================================
create function private.period_report_periods()
returns text[] language sql immutable set search_path = '' as $$ select array['week', 'month', 'quarter', 'year'] $$;
-- A due period is still sent this many days after its first day.
create function private.period_report_catch_up_days()
returns integer language sql immutable set search_path = '' as $$ select 2 $$;
revoke all on function private.period_report_periods(), private.period_report_catch_up_days()
from public, anon, authenticated, service_role;

-- ===========================================================================
-- Tables
-- ===========================================================================
create table public.period_report_recipients (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  person_id uuid not null,
  period text not null check (period in ('week', 'month', 'quarter', 'year')),
  enabled boolean not null,
  updated_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (location_id, person_id, period),
  foreign key (location_id, organization_id) references public.locations (id, organization_id) on delete cascade,
  foreign key (person_id, organization_id) references public.people (id, organization_id) on delete cascade,
  foreign key (updated_by_person_id, organization_id) references public.people (id, organization_id)
);
create index period_report_recipients_location_idx on public.period_report_recipients (organization_id, location_id);
create index period_report_recipients_person_idx on public.period_report_recipients (person_id, organization_id);
create index period_report_recipients_updated_by_idx on public.period_report_recipients (updated_by_person_id, organization_id)
  where updated_by_person_id is not null;

create table public.period_report_runs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  period text not null check (period in ('week', 'month', 'quarter', 'year')),
  start_date date not null,
  end_date date not null,
  event_id uuid,                            -- the period_report.due event (the key of its notifications; not a reference)
  recipient_count integer check (recipient_count is null or recipient_count >= 0),
  sent_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (location_id, period, start_date),
  constraint period_report_runs_dates check (end_date >= start_date and end_date - start_date < 366),
  constraint period_report_runs_sent check ((sent_at is null) = (recipient_count is null)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id) on delete cascade
);
create index period_report_runs_location_idx on public.period_report_runs (organization_id, location_id, start_date desc);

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
      and c.relname in ('period_report_recipients', 'period_report_runs')
      and a.attnum > 0 and not a.attisdropped
      and a.atttypid in ('timestamptz'::regtype, 'timestamp'::regtype, 'date'::regtype)
    order by c.relname, a.attnum
  loop
    execute format('alter table public.%I add constraint %I check (%I is null or isfinite(%I))',
                   r.relname, left('finite_' || r.attname, 63), r.attname, r.attname);
  end loop;
end;
$$;

create trigger period_report_recipients_timestamps before insert or update on public.period_report_recipients
  for each row execute function private.tg_set_timestamps();
create trigger period_report_recipients_immutable before update on public.period_report_recipients
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'person_id', 'period');
create trigger period_report_runs_timestamps before insert or update on public.period_report_runs
  for each row execute function private.tg_set_timestamps();
create trigger period_report_runs_immutable before update on public.period_report_runs
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'period', 'start_date', 'end_date');

do $$
begin
  perform private.enable_audit('public.period_report_recipients');
  perform private.enable_audit('public.period_report_runs');
end;
$$;

alter table public.period_report_recipients enable row level security;
alter table public.period_report_runs enable row level security;

-- A reports admin at the location sees its settings and runs; a person sees their own settings.
create policy period_report_recipients_select on public.period_report_recipients for select to authenticated
  using (public.has_permission(organization_id, location_id, 'reports', 'admin')
         or person_id in (select private.my_person_ids()));
create policy period_report_runs_select on public.period_report_runs for select to authenticated
  using (public.has_permission(organization_id, location_id, 'reports', 'admin'));

revoke all on table public.period_report_recipients, public.period_report_runs
from public, anon, authenticated, service_role;
-- Reads only, for signed-in people. Every write is an RPC below; the worker uses worker_* functions.
grant select on table public.period_report_recipients, public.period_report_runs to authenticated;

-- ===========================================================================
-- Periods and recipients
-- ===========================================================================

-- The last finished period of a kind as of a local date: its first and last day and the day it is
-- due (the day after its last day). p_week_starts: 0 = Sunday .. 6 = Saturday.
create function private.period_report_window(p_period text, p_today date, p_week_starts integer)
returns table (start_date date, end_date date, due_on date)
language sql
immutable
set search_path = ''
as $$
  select s, d - 1, d
  from (select case p_period
                 when 'week' then p_today - ((extract(dow from p_today)::integer - p_week_starts + 7) % 7)
                 when 'month' then date_trunc('month', p_today::timestamp)::date
                 when 'quarter' then date_trunc('quarter', p_today::timestamp)::date
                 when 'year' then date_trunc('year', p_today::timestamp)::date
               end as d) due
  cross join lateral (select case p_period
                               when 'week' then due.d - 7
                               when 'month' then (due.d - interval '1 month')::date
                               when 'quarter' then (due.d - interval '3 months')::date
                               when 'year' then (due.d - interval '1 year')::date
                             end as s) st
  where p_period in ('week', 'month', 'quarter', 'year')
$$;

-- Who gets a period's email at a location now: active, non-archived members with reports >= view
-- there, whose own setting (period_report_recipients) says yes, or who have no setting and are a
-- reports admin there (the default).
create function private.period_report_recipient_ids(p_organization_id uuid, p_location_id uuid, p_period text)
returns setof uuid
language sql
stable
set search_path = ''
as $$
  select p.id
  from public.people p
  cross join lateral (select private.person_effective_level(p_organization_id, p.id, p_location_id, 'reports') as lvl) e
  where p.organization_id = p_organization_id and p.archived_at is null
    and private.person_is_active_member(p_organization_id, p.id)
    and coalesce(e.lvl >= 'view', false)
    and coalesce((select r.enabled from public.period_report_recipients r
                  where r.location_id = p_location_id and r.person_id = p.id and r.period = p_period
                    and r.organization_id = p_organization_id),
                 coalesce(e.lvl = 'admin', false))
  order by p.id
$$;

-- The report keys (slice 7d) a person may see at a location: reports >= view and the source module
-- >= view (a module switched off there answers 'none').
create function private.period_report_modules_for(p_organization_id uuid, p_location_id uuid, p_person_id uuid)
returns text[]
language sql
stable
set search_path = ''
as $$
  select coalesce(array_agg(k order by o), '{}')
  from unnest(array['checklists', 'incidents', 'accidents', 'daily_log', 'headcounts', 'tasks', 'bookings',
                    'work_orders', 'time_clock']) with ordinality as x (k, o)
  where coalesce(private.person_effective_level(p_organization_id, p_person_id, p_location_id,
                                                private.report_source_module(k)) >= 'view', false)
$$;

revoke all on function
  private.period_report_window(text, date, integer),
  private.period_report_recipient_ids(uuid, uuid, text),
  private.period_report_modules_for(uuid, uuid, uuid)
from public, anon, authenticated, service_role;

-- ===========================================================================
-- The sweep
-- ===========================================================================

-- As of p_now: for each location that is not archived and has reports on, and each period whose due
-- day (in the location's time zone) was today or up to 2 days ago, one period_report_runs row and,
-- when that row is new, one period_report.due event. A period that ended before the location was
-- created is skipped. At most p_limit (1 to 5000) new events per call. Returns how many it emitted.
create function private.emit_period_reports_due(p_now timestamptz, p_limit integer)
returns integer
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_l record;
  v_w record;
  v_run uuid;
  v_ev uuid;
  v_n integer := 0;
begin
  if p_now is null or not isfinite(p_now) or p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid arguments' using errcode = 'invalid_parameter_value';
  end if;
  for v_l in
    select l.id, l.organization_id, l.timezone, (p_now at time zone l.timezone)::date as today,
           (l.created_at at time zone l.timezone)::date as created_on, coalesce(s.week_starts_on, 0)::integer as week_starts
    from public.locations l
    left join public.organization_settings s on s.organization_id = l.organization_id
    where l.archived_at is null and private.module_enabled_at(l.id, 'reports')
    order by l.organization_id, l.id
  loop
    for v_w in
      select x.period, w.start_date, w.end_date, w.due_on
      from unnest(private.period_report_periods()) with ordinality as x (period, o)
      cross join lateral private.period_report_window(x.period, v_l.today, v_l.week_starts) w
      where v_l.today - w.due_on between 0 and private.period_report_catch_up_days()
        and w.end_date >= v_l.created_on
      order by x.o
    loop
      exit when v_n >= p_limit;
      v_run := null;
      insert into public.period_report_runs (organization_id, location_id, period, start_date, end_date)
      values (v_l.organization_id, v_l.id, v_w.period, v_w.start_date, v_w.end_date)
      on conflict (location_id, period, start_date) do nothing
      returning id into v_run;
      -- Already due before (this run or a concurrent one).
      continue when v_run is null;
      v_ev := private.emit_event(
        v_l.organization_id, v_l.id, 'period_report.due', 'period_report_runs', v_run,
        jsonb_build_object('run_id', v_run, 'location_id', v_l.id, 'period', v_w.period,
                           'start_date', v_w.start_date, 'end_date', v_w.end_date));
      update public.period_report_runs r set event_id = v_ev where r.id = v_run;
      v_n := v_n + 1;
    end loop;
    exit when v_n >= p_limit;
  end loop;
  return v_n;
end;
$$;
revoke all on function private.emit_period_reports_due(timestamptz, integer) from public, anon, authenticated, service_role;

-- The daily sweep's entry point (the wiring migration schedules /api/cron/... to call it).
create function public.emit_period_report_events(p_limit integer default 500)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  perform private.assert_service_caller();
  return private.emit_period_reports_due(now(), p_limit);
end;
$$;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a sub)
-- ===========================================================================

-- The run a period_report.due event is about: the location's name and time zone, the period and its
-- dates. Nothing else.
create function public.worker_period_report_for_event(p_event_id uuid)
returns table (run_id uuid, organization_id uuid, location_id uuid, location_name text, location_timezone text,
               period text, start_date date, end_date date, sent_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select r.id, r.organization_id, r.location_id, l.name, l.timezone, r.period, r.start_date, r.end_date, r.sent_at
  from public.outbox_events e
  join public.period_report_runs r on r.id = e.entity_id and r.organization_id = e.organization_id
  join public.locations l on l.id = r.location_id and l.organization_id = r.organization_id
  where e.id = p_event_id and e.type = 'period_report.due' and e.entity_table = 'period_report_runs';
end;
$$;

-- Who gets the email (now), each with the report keys they may see at the location.
create function public.worker_period_report_recipients(p_event_id uuid)
returns table (person_id uuid, modules text[])
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_r public.period_report_runs%rowtype;
begin
  perform private.assert_service_caller();
  select r.* into v_r
  from public.outbox_events e
  join public.period_report_runs r on r.id = e.entity_id and r.organization_id = e.organization_id
  where e.id = p_event_id and e.type = 'period_report.due' and e.entity_table = 'period_report_runs';
  if not found then
    return;
  end if;
  return query
  select x, private.period_report_modules_for(v_r.organization_id, v_r.location_id, x)
  from private.period_report_recipient_ids(v_r.organization_id, v_r.location_id, v_r.period) x
  order by x;
end;
$$;

-- The "At a glance" counts of the run's location and dates, one key per report whose module is on at
-- the location (counts only, from the 7d data functions; the time clock without names).
create function public.worker_period_report_summary(p_event_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_r public.period_report_runs%rowtype;
  v_tz text;
  v jsonb := '{}'::jsonb;
  d jsonb;
begin
  perform private.assert_service_caller();
  select r.* into v_r
  from public.outbox_events e
  join public.period_report_runs r on r.id = e.entity_id and r.organization_id = e.organization_id
  where e.id = p_event_id and e.type = 'period_report.due' and e.entity_table = 'period_report_runs';
  if not found then
    return null;
  end if;
  select l.timezone into v_tz from public.locations l where l.id = v_r.location_id and l.organization_id = v_r.organization_id;
  if private.module_enabled_at(v_r.location_id, 'checklists') then
    d := private.report_checklists_data(v_r.organization_id, v_r.location_id, v_tz, v_r.start_date, v_r.end_date);
    v := v || jsonb_build_object('checklists', d -> 'totals');
  end if;
  if private.module_enabled_at(v_r.location_id, 'incidents') then
    d := private.report_incidents_data(v_r.organization_id, v_r.location_id, v_tz, v_r.start_date, v_r.end_date, 'incident');
    v := v || jsonb_build_object('incidents', jsonb_build_object('total', d -> 'total'));
  end if;
  if private.module_enabled_at(v_r.location_id, 'accidents') then
    d := private.report_incidents_data(v_r.organization_id, v_r.location_id, v_tz, v_r.start_date, v_r.end_date, 'accident');
    v := v || jsonb_build_object('accidents', jsonb_build_object('total', d -> 'total'));
  end if;
  if private.module_enabled_at(v_r.location_id, 'daily_log') then
    d := private.report_daily_log_data(v_r.organization_id, v_r.location_id, v_tz, v_r.start_date, v_r.end_date);
    v := v || jsonb_build_object('daily_log', jsonb_build_object('total', d -> 'total', 'handoffs', d -> 'handoffs'));
  end if;
  if private.module_enabled_at(v_r.location_id, 'headcounts') then
    d := private.report_headcounts_data(v_r.organization_id, v_r.location_id, v_tz, v_r.start_date, v_r.end_date);
    v := v || jsonb_build_object('headcounts', jsonb_build_object('total', d -> 'total', 'peak', d -> 'peak',
                                                                  'over_capacity', d -> 'over_capacity'));
  end if;
  if private.module_enabled_at(v_r.location_id, 'tasks') then
    d := private.report_tasks_data(v_r.organization_id, v_r.location_id, v_tz, v_r.start_date, v_r.end_date);
    v := v || jsonb_build_object('tasks', d -> 'totals');
  end if;
  if private.module_enabled_at(v_r.location_id, 'facility_schedule') then
    d := private.report_bookings_data(v_r.organization_id, v_r.location_id, v_tz, v_r.start_date, v_r.end_date);
    v := v || jsonb_build_object('bookings', jsonb_build_object('total', d -> 'total', 'hours', d -> 'hours'));
  end if;
  if private.module_enabled_at(v_r.location_id, 'maintenance') then
    d := private.report_work_orders_data(v_r.organization_id, v_r.location_id, v_tz, v_r.start_date, v_r.end_date);
    v := v || jsonb_build_object('work_orders', jsonb_build_object('opened', d -> 'opened', 'done', d -> 'done',
                                                                   'overdue_now', d -> 'overdue_now'));
  end if;
  if private.module_enabled_at(v_r.location_id, 'time_clock') then
    d := private.report_time_clock_data(v_r.organization_id, v_r.location_id, v_tz, v_r.start_date, v_r.end_date, false);
    v := v || jsonb_build_object('time_clock', jsonb_build_object('punches', d -> 'punches', 'hours', d -> 'hours'));
  end if;
  return v;
end;
$$;

-- Send the run's email to some of its recipients: one notification (kind period_report) per person
-- who is still a recipient (anyone else in p_person_ids is skipped), delivered in the app and by
-- email; its push delivery is skipped. Idempotent on (event, person, kind). Then records how many
-- people have it and when it first went out. Returns how many of p_person_ids have it now.
create function public.worker_send_period_report(
  p_event_id uuid, p_person_ids uuid[], p_title text, p_body text, p_link text)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.period_report_runs%rowtype;
  v_person uuid;
  v_id uuid;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  select r.* into v_r
  from public.outbox_events e
  join public.period_report_runs r on r.id = e.entity_id and r.organization_id = e.organization_id
  where e.id = p_event_id and e.type = 'period_report.due' and e.entity_table = 'period_report_runs'
  for update of r;
  if not found then
    raise exception 'no such report run' using errcode = 'invalid_parameter_value';
  end if;
  if coalesce(cardinality(p_person_ids), 0) > 10000 then
    raise exception 'give at most 10000 people' using errcode = 'invalid_parameter_value';
  end if;
  for v_person in
    select distinct x from unnest(coalesce(p_person_ids, '{}')) x
    where x is not null
      and x in (select y from private.period_report_recipient_ids(v_r.organization_id, v_r.location_id, v_r.period) y)
    order by 1
  loop
    v_id := public.create_notification(p_event_id, v_person, 'period_report', p_title, p_body, p_link, 'normal');
    if v_id is not null then
      v_n := v_n + 1;
      update public.notification_deliveries d
      set status = 'skipped', last_error = 'report emails are not sent by push'
      where d.notification_id = v_id and d.organization_id = v_r.organization_id and d.channel = 'push'
        and d.status = 'pending' and d.locked_by is null;
    end if;
  end loop;
  update public.period_report_runs r
  set recipient_count = (select count(*) from public.notifications n
                         where n.source_event_id = p_event_id and n.kind = 'period_report'
                           and n.organization_id = v_r.organization_id),
      sent_at = coalesce(r.sent_at, now())
  where r.id = v_r.id;
  return v_n;
end;
$$;

revoke all on function
  public.emit_period_report_events(integer),
  public.worker_period_report_for_event(uuid),
  public.worker_period_report_recipients(uuid),
  public.worker_period_report_summary(uuid),
  public.worker_send_period_report(uuid, uuid[], text, text, text)
from public, anon, authenticated, service_role;
grant execute on function
  public.emit_period_report_events(integer),
  public.worker_period_report_for_event(uuid),
  public.worker_period_report_recipients(uuid),
  public.worker_period_report_summary(uuid),
  public.worker_send_period_report(uuid, uuid[], text, text, text)
to service_role;

-- ===========================================================================
-- The admin screen (/app/admin/report-emails)
-- ===========================================================================

-- The people who may get report emails at a location (reports >= view there; active, not archived),
-- with what they get now for each period (their own setting, else the default) and whether the
-- default applies to them (reports admin). A reports admin at the location only (42501 otherwise).
create function public.period_report_people(p_location_id uuid)
returns table (person_id uuid, name text, is_default_recipient boolean,
               week boolean, month boolean, quarter boolean, year boolean)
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
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'reports', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return query
  select p.id, private.report_person_name(p.preferred_name, p.first_name, p.last_name), coalesce(e.lvl = 'admin', false),
         coalesce((select r.enabled from public.period_report_recipients r
                   where r.location_id = v_l.id and r.person_id = p.id and r.period = 'week'), coalesce(e.lvl = 'admin', false)),
         coalesce((select r.enabled from public.period_report_recipients r
                   where r.location_id = v_l.id and r.person_id = p.id and r.period = 'month'), coalesce(e.lvl = 'admin', false)),
         coalesce((select r.enabled from public.period_report_recipients r
                   where r.location_id = v_l.id and r.person_id = p.id and r.period = 'quarter'), coalesce(e.lvl = 'admin', false)),
         coalesce((select r.enabled from public.period_report_recipients r
                   where r.location_id = v_l.id and r.person_id = p.id and r.period = 'year'), coalesce(e.lvl = 'admin', false))
  from public.people p
  cross join lateral (select private.person_effective_level(v_l.organization_id, p.id, v_l.id, 'reports') as lvl) e
  where p.organization_id = v_l.organization_id and p.archived_at is null
    and private.person_is_active_member(v_l.organization_id, p.id)
    and coalesce(e.lvl >= 'view', false)
  order by 2, 1;
end;
$$;

-- Turn one period's email on or off for one person at a location. A reports admin at the location.
-- Only a difference from the default is stored: setting the default removes the person's row.
-- Refusals: 42501 not allowed; 22023 "pick week, month, quarter or year" / "this person cannot see
-- reports at this location" (turning on someone without reports >= view there); PT429 slow down.
create function public.set_period_report_recipient(
  p_location_id uuid, p_person_id uuid, p_period text, p_enabled boolean)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_l public.locations%rowtype;
  v_lvl public.permission_level;
  v_default boolean;
begin
  if v_uid is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'reports', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_period is null or not (p_period = any (private.period_report_periods())) or p_enabled is null then
    raise exception 'pick week, month, quarter or year' using errcode = 'invalid_parameter_value';
  end if;
  if not exists (select 1 from public.people p
                 where p.id = p_person_id and p.organization_id = v_l.organization_id and p.archived_at is null) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not public.consume_rate_limit('write.report_email_config', v_uid::text, 120, 600) then
    raise exception 'slow down' using errcode = 'PT429',
      hint = 'Too many changes in a short time. Wait a few minutes and try again.';
  end if;
  v_lvl := private.person_effective_level(v_l.organization_id, p_person_id, v_l.id, 'reports');
  if p_enabled and coalesce(v_lvl >= 'view', false) is not true then
    raise exception 'this person cannot see reports at this location' using errcode = 'invalid_parameter_value';
  end if;
  v_default := coalesce(v_lvl = 'admin', false);
  if p_enabled = v_default then
    delete from public.period_report_recipients r
    where r.location_id = v_l.id and r.person_id = p_person_id and r.period = p_period;
  else
    insert into public.period_report_recipients (organization_id, location_id, person_id, period, enabled,
                                                 updated_by_person_id)
    values (v_l.organization_id, v_l.id, p_person_id, p_period, p_enabled, public.current_person_id(v_l.organization_id))
    on conflict (location_id, person_id, period)
    do update set enabled = excluded.enabled, updated_by_person_id = excluded.updated_by_person_id;
  end if;
end;
$$;

revoke all on function
  public.period_report_people(uuid),
  public.set_period_report_recipient(uuid, uuid, text, boolean)
from public, anon, authenticated, service_role;
grant execute on function
  public.period_report_people(uuid),
  public.set_period_report_recipient(uuid, uuid, text, boolean)
to authenticated;
