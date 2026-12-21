-- Slice 7d (docs/plans/phase-7-records.md "Slice 7d"): reports, trends and exports (module `reports`).
--
-- No new table. Two kinds of read, both SECURITY DEFINER (search_path '', in-body checks):
--
--   report_<name>(p_location_id, p_from, p_to)  -> jsonb
--     Counts per day (and per type, space, category, ...) of one location over local dates
--     p_from .. p_to (both included, at most 400 days), in the location's time zone. Each checks
--     sign-in, `reports` >= view AND the source module >= view at the location (has_permission,
--     so a module switched off at the location answers 'none'). Counts, dates and lookup labels
--     only: never injury details, summaries, notes, bodies, booking contacts, fix reasons or work
--     order descriptions. report_time_clock names people (hours per person) only for a time_clock
--     admin at the location. One jsonb value per call, so PostgREST's 1000-row cap never cuts it.
--
--   report_export(p_location_id, p_report, p_from, p_to, p_format)  -> jsonb
--     The rows behind a report, newest first, at most 2,000 (`truncated` says when more exist),
--     over at most 366 days. Checks `reports` >= view and the source module at the level that
--     reads every such row in the app: view for checklists, the daily log, headcounts and
--     bookings; admin for tasks, work orders, the time clock, incidents and ACCIDENTS (accidents
--     admins only). Each call spends one `report_export` write (30 per 10 minutes) and writes one
--     audit_log 'view' row (who, when, which report, location, dates, row count, format; no value).
--     Columns are dates, times, numbers, statuses and labels; free text is never exported (no
--     incident summary, log body, note, reason, description or contact), and no injury detail.
--
-- The private report_*_data functions hold the SQL; the public wrappers check the caller, and the
-- report emails (slice 7e) call the same functions from a service-only worker function.
--
-- Report keys (shared with the app, src/domains/reports): checklists, incidents, accidents,
-- daily_log, headcounts, tasks, bookings, work_orders, time_clock.

-- ===========================================================================
-- Limits and keys
-- ===========================================================================
create function private.report_max_days()
returns integer language sql immutable set search_path = '' as $$ select 400 $$;
create function private.export_max_days()
returns integer language sql immutable set search_path = '' as $$ select 366 $$;
create function private.export_max_rows()
returns integer language sql immutable set search_path = '' as $$ select 2000 $$;

-- The module whose access governs a report.
create function private.report_source_module(p_report text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_report
    when 'checklists' then 'checklists'
    when 'incidents' then 'incidents'
    when 'accidents' then 'accidents'
    when 'daily_log' then 'daily_log'
    when 'headcounts' then 'headcounts'
    when 'tasks' then 'tasks'
    when 'bookings' then 'facility_schedule'
    when 'work_orders' then 'maintenance'
    when 'time_clock' then 'time_clock'
  end
$$;

-- The source-module level an export needs: the level that reads every one of those rows in the app.
create function private.report_export_level(p_report text)
returns public.permission_level
language sql
immutable
set search_path = ''
as $$
  select (case when p_report in ('checklists', 'daily_log', 'headcounts', 'bookings') then 'view'
               when p_report in ('incidents', 'accidents', 'tasks', 'work_orders', 'time_clock') then 'admin'
          end)::public.permission_level
$$;

-- The table an export's audit row names.
create function private.report_export_table(p_report text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_report
    when 'checklists' then 'checklist_runs'
    when 'incidents' then 'incidents'
    when 'accidents' then 'incidents'
    when 'daily_log' then 'daily_log_entries'
    when 'headcounts' then 'headcounts'
    when 'tasks' then 'tasks'
    when 'bookings' then 'bookings'
    when 'work_orders' then 'work_orders'
    when 'time_clock' then 'time_punches'
  end
$$;

-- A person's display name (preferred or first name, then last name).
create function private.report_person_name(p_preferred text, p_first text, p_last text)
returns text
language sql
immutable
set search_path = ''
as $$
  select btrim(coalesce(nullif(btrim(p_preferred), ''), p_first) || ' ' || p_last)
$$;

revoke all on function
  private.report_max_days(), private.export_max_days(), private.export_max_rows(),
  private.report_source_module(text), private.report_export_level(text), private.report_export_table(text),
  private.report_person_name(text, text, text)
from public, anon, authenticated, service_role;

-- ===========================================================================
-- The caller check shared by every report and export
-- ===========================================================================
-- The location, after checking: signed in; the location exists and the caller has reports >= view
-- and the source module >= p_level there (42501 'not allowed' for all of these, so another
-- organization's location looks the same as a missing one); the dates are set, finite, in order
-- and at most p_max_days apart (22023).
create function private.report_location(
  p_location_id uuid, p_report text, p_level public.permission_level, p_from date, p_to date, p_max_days integer)
returns public.locations
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_module text := private.report_source_module(p_report);
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if v_module is null or p_level is null then
    raise exception 'unknown report' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found
     or public.has_permission(v_l.organization_id, v_l.id, 'reports', 'view') is not true
     or public.has_permission(v_l.organization_id, v_l.id, v_module, p_level) is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to) then
    raise exception 'pick a start and an end date' using errcode = 'invalid_parameter_value';
  end if;
  if p_to < p_from then
    raise exception 'the end date is before the start date' using errcode = 'invalid_parameter_value';
  end if;
  if p_to - p_from + 1 > p_max_days then
    if p_max_days = private.export_max_days() then
      raise exception 'an export covers at most % days', p_max_days using errcode = 'invalid_parameter_value';
    end if;
    raise exception 'a report covers at most % days', p_max_days using errcode = 'invalid_parameter_value';
  end if;
  return v_l;
end;
$$;
revoke all on function private.report_location(uuid, text, public.permission_level, date, date, integer)
from public, anon, authenticated, service_role;

-- ===========================================================================
-- Report data (no caller check: called only by the wrappers below and the 7e worker function).
-- Every one takes the organization, the location, its time zone and the local dates, and answers
-- one jsonb object with a "days" list covering every date of the range (zeros included).
-- ===========================================================================

-- Checklists: scheduled runs by the local date they were due (on time = done by the due time; late =
-- done after it, within the late window; missed), and runs filled in on the spot by the date done.
create function private.report_checklists_data(p_org uuid, p_loc uuid, p_tz text, p_from date, p_to date)
returns jsonb
language sql
stable
set search_path = ''
as $$
  with w as (select (p_from::timestamp at time zone p_tz) as f, ((p_to + 1)::timestamp at time zone p_tz) as t),
  days as (select g::date as day from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g),
  sched as (
    select (r.due_at at time zone p_tz)::date as day,
           count(*) filter (where r.status = 'completed' and r.completed_at <= r.due_at) as on_time,
           count(*) filter (where r.status = 'completed' and r.completed_at > r.due_at) as late,
           count(*) filter (where r.status = 'missed') as missed
    from public.checklist_runs r cross join w
    where r.organization_id = p_org and r.location_id = p_loc and r.assignment_id is not null
      and r.due_at >= w.f and r.due_at < w.t
    group by 1),
  spot as (
    select (r.completed_at at time zone p_tz)::date as day, count(*) as n
    from public.checklist_runs r cross join w
    where r.organization_id = p_org and r.location_id = p_loc and r.assignment_id is null
      and r.completed_at >= w.f and r.completed_at < w.t
    group by 1),
  rows as (
    select d.day, coalesce(s.on_time, 0) as on_time, coalesce(s.late, 0) as late, coalesce(s.missed, 0) as missed,
           coalesce(p.n, 0) as on_the_spot
    from days d left join sched s on s.day = d.day left join spot p on p.day = d.day)
  select jsonb_build_object(
    'days', (select coalesce(jsonb_agg(jsonb_build_object('day', r.day, 'on_time', r.on_time, 'late', r.late,
                                                          'missed', r.missed, 'on_the_spot', r.on_the_spot)
                                       order by r.day), '[]'::jsonb) from rows r),
    'totals', (select jsonb_build_object('on_time', coalesce(sum(r.on_time), 0), 'late', coalesce(sum(r.late), 0),
                                         'missed', coalesce(sum(r.missed), 0),
                                         'on_the_spot', coalesce(sum(r.on_the_spot), 0)) from rows r))
$$;

-- Incidents or accidents (p_kind): reports by the local date they happened, and counts by type,
-- severity, activity and status (labels of the organization's choices; "Not set" when blank).
-- Counts only: never a summary, a party, a form answer or an injury detail.
create function private.report_incidents_data(p_org uuid, p_loc uuid, p_tz text, p_from date, p_to date, p_kind text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  with w as (select (p_from::timestamp at time zone p_tz) as f, ((p_to + 1)::timestamp at time zone p_tz) as t),
  days as (select g::date as day from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g),
  inc as (
    select (i.occurred_at at time zone p_tz)::date as day, i.status,
           coalesce(lt.label, 'Not set') as type_label, coalesce(ls.label, 'Not set') as severity_label,
           coalesce(la.label, 'Not set') as activity_label
    from public.incidents i cross join w
    left join public.incident_lookups lt on lt.id = i.incident_type_id and lt.organization_id = i.organization_id
    left join public.incident_lookups ls on ls.id = i.severity_id and ls.organization_id = i.organization_id
    left join public.incident_lookups la on la.id = i.activity_id and la.organization_id = i.organization_id
    where i.organization_id = p_org and i.location_id = p_loc and i.kind = p_kind
      and i.occurred_at >= w.f and i.occurred_at < w.t)
  select jsonb_build_object(
    'days', (select coalesce(jsonb_agg(jsonb_build_object('day', d.day, 'count',
                                                          (select count(*) from inc where inc.day = d.day))
                                       order by d.day), '[]'::jsonb) from days d),
    'total', (select count(*) from inc),
    'by_type', case when p_kind = 'incident' then
      (select coalesce(jsonb_agg(jsonb_build_object('label', x.label, 'count', x.n) order by x.n desc, x.label), '[]'::jsonb)
       from (select inc.type_label as label, count(*) as n from inc group by 1) x) else '[]'::jsonb end,
    'by_severity', (select coalesce(jsonb_agg(jsonb_build_object('label', x.label, 'count', x.n) order by x.n desc, x.label), '[]'::jsonb)
                    from (select inc.severity_label as label, count(*) as n from inc group by 1) x),
    'by_activity', (select coalesce(jsonb_agg(jsonb_build_object('label', x.label, 'count', x.n) order by x.n desc, x.label), '[]'::jsonb)
                    from (select inc.activity_label as label, count(*) as n from inc group by 1) x),
    'by_status', (select coalesce(jsonb_agg(jsonb_build_object('status', x.status, 'count', x.n) order by x.status), '[]'::jsonb)
                  from (select inc.status, count(*) as n from inc group by 1) x))
$$;

-- Daily log: entries and handoffs by business date, and entries by category. Never a body.
create function private.report_daily_log_data(p_org uuid, p_loc uuid, p_tz text, p_from date, p_to date)
returns jsonb
language sql
stable
set search_path = ''
as $$
  with days as (select g::date as day from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g),
  e as (
    select x.business_date as day, x.is_handoff, x.corrects_entry_id is not null as is_correction, c.label
    from public.daily_log_entries x
    join public.daily_log_categories c on c.id = x.category_id and c.organization_id = x.organization_id
    where x.organization_id = p_org and x.location_id = p_loc and x.business_date between p_from and p_to)
  select jsonb_build_object(
    'days', (select coalesce(jsonb_agg(jsonb_build_object(
                       'day', d.day,
                       'entries', (select count(*) from e where e.day = d.day),
                       'handoffs', (select count(*) from e where e.day = d.day and e.is_handoff)) order by d.day), '[]'::jsonb)
             from days d),
    'total', (select count(*) from e),
    'handoffs', (select count(*) from e where e.is_handoff),
    'corrections', (select count(*) from e where e.is_correction),
    'by_category', (select coalesce(jsonb_agg(jsonb_build_object('label', x.label, 'count', x.n) order by x.n desc, x.label), '[]'::jsonb)
                    from (select e.label, count(*) as n from e group by 1) x))
$$;

-- Headcounts: per day (counts taken, the peak count, over-capacity counts), per space (average, peak,
-- over capacity) and per space and day (average and peak). Never a note or who counted.
create function private.report_headcounts_data(p_org uuid, p_loc uuid, p_tz text, p_from date, p_to date)
returns jsonb
language sql
stable
set search_path = ''
as $$
  with w as (select (p_from::timestamp at time zone p_tz) as f, ((p_to + 1)::timestamp at time zone p_tz) as t),
  days as (select g::date as day from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g),
  h as (
    select (x.counted_at at time zone p_tz)::date as day, x.space_id, s.name as space, x.count, x.over_capacity
    from public.headcounts x cross join w
    join public.spaces s on s.id = x.space_id and s.organization_id = x.organization_id
    where x.organization_id = p_org and x.location_id = p_loc and x.counted_at >= w.f and x.counted_at < w.t)
  select jsonb_build_object(
    'days', (select coalesce(jsonb_agg(jsonb_build_object(
                       'day', d.day,
                       'counts', (select count(*) from h where h.day = d.day),
                       'peak', (select coalesce(max(h.count), 0) from h where h.day = d.day),
                       'over_capacity', (select count(*) from h where h.day = d.day and h.over_capacity)) order by d.day), '[]'::jsonb)
             from days d),
    'total', (select count(*) from h),
    'peak', (select coalesce(max(h.count), 0) from h),
    'over_capacity', (select count(*) from h where h.over_capacity),
    'spaces', (select coalesce(jsonb_agg(jsonb_build_object('space_id', x.space_id, 'space', x.space, 'counts', x.n,
                                                            'average', x.average, 'peak', x.peak, 'over_capacity', x.over)
                                         order by x.space, x.space_id), '[]'::jsonb)
               from (select h.space_id, h.space, count(*) as n, round(avg(h.count), 1) as average, max(h.count) as peak,
                            count(*) filter (where h.over_capacity) as over
                     from h group by 1, 2) x),
    'space_days', (select coalesce(jsonb_agg(jsonb_build_object('day', x.day, 'space_id', x.space_id, 'space', x.space,
                                                                'counts', x.n, 'average', x.average, 'peak', x.peak)
                                             order by x.day, x.space, x.space_id), '[]'::jsonb)
                   from (select h.day, h.space_id, h.space, count(*) as n, round(avg(h.count), 1) as average,
                                max(h.count) as peak
                         from h group by 1, 2, 3) x))
$$;

-- Tasks: by the local date they were due (done on time, done late, overdue now, still open and not
-- yet due); tasks with no due time that were done in the range; cancelled tasks are left out. Never
-- a title or instructions.
create function private.report_tasks_data(p_org uuid, p_loc uuid, p_tz text, p_from date, p_to date)
returns jsonb
language sql
stable
set search_path = ''
as $$
  with w as (select (p_from::timestamp at time zone p_tz) as f, ((p_to + 1)::timestamp at time zone p_tz) as t),
  days as (select g::date as day from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g),
  t as (
    select (x.due_at at time zone p_tz)::date as day,
           x.status = 'done' and x.completed_at <= x.due_at as done_on_time,
           x.status = 'done' and x.completed_at > x.due_at as done_late,
           x.status in ('open', 'in_progress') and x.due_at < now() as overdue,
           x.status in ('open', 'in_progress') and x.due_at >= now() as open
    from public.tasks x cross join w
    where x.organization_id = p_org and x.location_id = p_loc and x.status <> 'cancelled'
      and x.due_at >= w.f and x.due_at < w.t),
  rows as (
    select d.day,
           (select count(*) from t where t.day = d.day and t.done_on_time) as done_on_time,
           (select count(*) from t where t.day = d.day and t.done_late) as done_late,
           (select count(*) from t where t.day = d.day and t.overdue) as overdue,
           (select count(*) from t where t.day = d.day and t.open) as open
    from days d)
  select jsonb_build_object(
    'days', (select coalesce(jsonb_agg(jsonb_build_object('day', r.day, 'done_on_time', r.done_on_time,
                                                          'done_late', r.done_late, 'overdue', r.overdue, 'open', r.open)
                                       order by r.day), '[]'::jsonb) from rows r),
    'totals', (select jsonb_build_object('done_on_time', coalesce(sum(r.done_on_time), 0),
                                         'done_late', coalesce(sum(r.done_late), 0),
                                         'overdue', coalesce(sum(r.overdue), 0), 'open', coalesce(sum(r.open), 0))
               from rows r),
    'done_without_due', (select count(*) from public.tasks x cross join w
                         where x.organization_id = p_org and x.location_id = p_loc and x.status = 'done'
                           and x.due_at is null and x.completed_at >= w.f and x.completed_at < w.t))
$$;

-- Bookings: confirmed bookings by the local date they start, with the hours booked, per day and per
-- space. Never a title, a contact name or a note.
create function private.report_bookings_data(p_org uuid, p_loc uuid, p_tz text, p_from date, p_to date)
returns jsonb
language sql
stable
set search_path = ''
as $$
  with w as (select (p_from::timestamp at time zone p_tz) as f, ((p_to + 1)::timestamp at time zone p_tz) as t),
  days as (select g::date as day from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g),
  b as (
    select (x.start_at at time zone p_tz)::date as day, x.space_id, s.name as space,
           extract(epoch from (x.end_at - x.start_at)) / 3600.0 as hours
    from public.bookings x cross join w
    join public.spaces s on s.id = x.space_id and s.organization_id = x.organization_id
    where x.organization_id = p_org and x.location_id = p_loc and x.status = 'confirmed'
      and x.start_at >= w.f and x.start_at < w.t)
  select jsonb_build_object(
    'days', (select coalesce(jsonb_agg(jsonb_build_object(
                       'day', d.day,
                       'bookings', (select count(*) from b where b.day = d.day),
                       'hours', (select round(coalesce(sum(b.hours), 0)::numeric, 2) from b where b.day = d.day)) order by d.day), '[]'::jsonb)
             from days d),
    'total', (select count(*) from b),
    'hours', (select round(coalesce(sum(b.hours), 0)::numeric, 2) from b),
    'spaces', (select coalesce(jsonb_agg(jsonb_build_object('space_id', x.space_id, 'space', x.space, 'bookings', x.n,
                                                            'hours', x.hours) order by x.hours desc, x.space), '[]'::jsonb)
               from (select b.space_id, b.space, count(*) as n, round(sum(b.hours)::numeric, 2) as hours
                     from b group by 1, 2) x))
$$;

-- Work orders: opened and done per local day, done late (after the due date), and the open and
-- overdue ones now; opened ones by source and by priority. Never a title, a description, a note or
-- the parts used.
create function private.report_work_orders_data(p_org uuid, p_loc uuid, p_tz text, p_from date, p_to date)
returns jsonb
language sql
stable
set search_path = ''
as $$
  with w as (select (p_from::timestamp at time zone p_tz) as f, ((p_to + 1)::timestamp at time zone p_tz) as t,
                    (now() at time zone p_tz)::date as today),
  days as (select g::date as day from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g),
  opened as (
    select (x.created_at at time zone p_tz)::date as day, x.source, x.priority
    from public.work_orders x cross join w
    where x.organization_id = p_org and x.location_id = p_loc and x.created_at >= w.f and x.created_at < w.t),
  done as (
    select (x.completed_at at time zone p_tz)::date as day, x.due_on
    from public.work_orders x cross join w
    where x.organization_id = p_org and x.location_id = p_loc and x.status = 'done'
      and x.completed_at >= w.f and x.completed_at < w.t)
  select jsonb_build_object(
    'days', (select coalesce(jsonb_agg(jsonb_build_object(
                       'day', d.day,
                       'opened', (select count(*) from opened o where o.day = d.day),
                       'done', (select count(*) from done x where x.day = d.day)) order by d.day), '[]'::jsonb)
             from days d),
    'opened', (select count(*) from opened),
    'done', (select count(*) from done),
    'done_late', (select count(*) from done x where x.due_on is not null and x.day > x.due_on),
    'open_now', (select count(*) from public.work_orders x
                 where x.organization_id = p_org and x.location_id = p_loc and x.status in ('open', 'in_progress', 'on_hold')),
    'overdue_now', (select count(*) from public.work_orders x cross join w
                    where x.organization_id = p_org and x.location_id = p_loc
                      and x.status in ('open', 'in_progress', 'on_hold') and x.due_on < w.today),
    'by_source', (select coalesce(jsonb_agg(jsonb_build_object('source', x.source, 'count', x.n) order by x.source), '[]'::jsonb)
                  from (select o.source, count(*) as n from opened o group by 1) x),
    'by_priority', (select coalesce(jsonb_agg(jsonb_build_object('priority', x.priority, 'count', x.n) order by x.priority), '[]'::jsonb)
                    from (select o.priority, count(*) as n from opened o group by 1) x))
$$;

-- Time clock: punches by the local date of clock-in, the hours worked (closed punches, less the
-- break) and the punches still open. With p_names, hours per person (name and totals; at most 500
-- people). Never a fix reason.
create function private.report_time_clock_data(p_org uuid, p_loc uuid, p_tz text, p_from date, p_to date, p_names boolean)
returns jsonb
language sql
stable
set search_path = ''
as $$
  with w as (select (p_from::timestamp at time zone p_tz) as f, ((p_to + 1)::timestamp at time zone p_tz) as t),
  days as (select g::date as day from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g),
  p as (
    select (x.clock_in_at at time zone p_tz)::date as day, x.person_id, x.clock_out_at is null as open,
           case when x.clock_out_at is null then 0
                else extract(epoch from (x.clock_out_at - x.clock_in_at)) / 3600.0 - x.break_minutes / 60.0 end as hours
    from public.time_punches x cross join w
    where x.organization_id = p_org and x.location_id = p_loc and x.clock_in_at >= w.f and x.clock_in_at < w.t)
  select jsonb_build_object(
    'days', (select coalesce(jsonb_agg(jsonb_build_object(
                       'day', d.day,
                       'punches', (select count(*) from p where p.day = d.day),
                       'hours', (select round(coalesce(sum(p.hours), 0)::numeric, 2) from p where p.day = d.day)) order by d.day), '[]'::jsonb)
             from days d),
    'punches', (select count(*) from p),
    'open', (select count(*) from p where p.open),
    'hours', (select round(coalesce(sum(p.hours), 0)::numeric, 2) from p),
    'people', case when p_names then
      (select coalesce(jsonb_agg(jsonb_build_object('person_id', x.person_id, 'name', x.name, 'punches', x.n, 'hours', x.hours)
                                 order by x.hours desc, x.name, x.person_id), '[]'::jsonb)
       from (select p.person_id, private.report_person_name(pe.preferred_name, pe.first_name, pe.last_name) as name,
                    count(*) as n, round(sum(p.hours)::numeric, 2) as hours
             from p join public.people pe on pe.id = p.person_id and pe.organization_id = p_org
             group by 1, 2
             order by 4 desc, 2, 1
             limit 500) x)
      end)
$$;

revoke all on function
  private.report_checklists_data(uuid, uuid, text, date, date),
  private.report_incidents_data(uuid, uuid, text, date, date, text),
  private.report_daily_log_data(uuid, uuid, text, date, date),
  private.report_headcounts_data(uuid, uuid, text, date, date),
  private.report_tasks_data(uuid, uuid, text, date, date),
  private.report_bookings_data(uuid, uuid, text, date, date),
  private.report_work_orders_data(uuid, uuid, text, date, date),
  private.report_time_clock_data(uuid, uuid, text, date, date, boolean)
from public, anon, authenticated, service_role;

-- ===========================================================================
-- Public report RPCs (read only; each answers one jsonb object)
-- ===========================================================================
-- Refusals (all): 42501 not signed in / not allowed (no such location, another organization, no
-- reports view, no view on the source module, the module switched off); 22023 "pick a start and an
-- end date" / "the end date is before the start date" / "a report covers at most 400 days".

create function public.report_checklists(p_location_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_l public.locations%rowtype;
begin
  v_l := private.report_location(p_location_id, 'checklists', 'view', p_from, p_to, private.report_max_days());
  return private.report_checklists_data(v_l.organization_id, v_l.id, v_l.timezone, p_from, p_to);
end;
$$;

create function public.report_incidents(p_location_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_l public.locations%rowtype;
begin
  v_l := private.report_location(p_location_id, 'incidents', 'view', p_from, p_to, private.report_max_days());
  return private.report_incidents_data(v_l.organization_id, v_l.id, v_l.timezone, p_from, p_to, 'incident');
end;
$$;

-- Accidents: counts by severity, activity and status only (accidents >= view, like accident_summaries).
create function public.report_accidents(p_location_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_l public.locations%rowtype;
begin
  v_l := private.report_location(p_location_id, 'accidents', 'view', p_from, p_to, private.report_max_days());
  return private.report_incidents_data(v_l.organization_id, v_l.id, v_l.timezone, p_from, p_to, 'accident');
end;
$$;

create function public.report_daily_log(p_location_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_l public.locations%rowtype;
begin
  v_l := private.report_location(p_location_id, 'daily_log', 'view', p_from, p_to, private.report_max_days());
  return private.report_daily_log_data(v_l.organization_id, v_l.id, v_l.timezone, p_from, p_to);
end;
$$;

create function public.report_headcounts(p_location_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_l public.locations%rowtype;
begin
  v_l := private.report_location(p_location_id, 'headcounts', 'view', p_from, p_to, private.report_max_days());
  return private.report_headcounts_data(v_l.organization_id, v_l.id, v_l.timezone, p_from, p_to);
end;
$$;

create function public.report_tasks(p_location_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_l public.locations%rowtype;
begin
  v_l := private.report_location(p_location_id, 'tasks', 'view', p_from, p_to, private.report_max_days());
  return private.report_tasks_data(v_l.organization_id, v_l.id, v_l.timezone, p_from, p_to);
end;
$$;

create function public.report_bookings(p_location_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_l public.locations%rowtype;
begin
  v_l := private.report_location(p_location_id, 'bookings', 'view', p_from, p_to, private.report_max_days());
  return private.report_bookings_data(v_l.organization_id, v_l.id, v_l.timezone, p_from, p_to);
end;
$$;

create function public.report_work_orders(p_location_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_l public.locations%rowtype;
begin
  v_l := private.report_location(p_location_id, 'work_orders', 'view', p_from, p_to, private.report_max_days());
  return private.report_work_orders_data(v_l.organization_id, v_l.id, v_l.timezone, p_from, p_to);
end;
$$;

-- Hours per person ("people") only for a time_clock admin at the location; null for everyone else.
create function public.report_time_clock(p_location_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_l public.locations%rowtype;
begin
  v_l := private.report_location(p_location_id, 'time_clock', 'view', p_from, p_to, private.report_max_days());
  return private.report_time_clock_data(v_l.organization_id, v_l.id, v_l.timezone, p_from, p_to,
    coalesce(public.has_permission(v_l.organization_id, v_l.id, 'time_clock', 'admin'), false));
end;
$$;

-- ===========================================================================
-- Export rows (no caller check: called only by public.report_export)
-- ===========================================================================
-- At most p_limit rows of one report, newest first, as a jsonb array of flat objects. Times are
-- timestamptz (the app shows them in the location's time zone); labels are the organization's own.
create function private.report_export_rows(
  p_org uuid, p_loc uuid, p_tz text, p_from date, p_to date, p_report text, p_limit integer)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  v_f timestamptz := p_from::timestamp at time zone p_tz;
  v_t timestamptz := (p_to + 1)::timestamp at time zone p_tz;
  v jsonb;
begin
  if p_report = 'checklists' then
    select coalesce(jsonb_agg(to_jsonb(x) - 'id' - 'k' order by x.k desc, x.id desc), '[]'::jsonb) into v from (
      select r.id, coalesce(r.due_at, r.completed_at) as k, r.due_at, ft.name as checklist, s.name as space,
             case when r.assignment_id is null then 'on_the_spot'
                  when r.status = 'completed' and r.completed_at <= r.due_at then 'on_time'
                  when r.status = 'completed' then 'late'
                  else r.status end as result,
             r.completed_at, cardinality(r.failed_keys) as failed_items
      from public.checklist_runs r
      join public.form_template_versions fv on fv.id = r.template_version_id and fv.organization_id = r.organization_id
      join public.form_templates ft on ft.id = fv.template_id and ft.organization_id = fv.organization_id
      left join public.spaces s on s.id = r.space_id and s.organization_id = r.organization_id
      where r.organization_id = p_org and r.location_id = p_loc
        and ((r.assignment_id is not null and r.due_at >= v_f and r.due_at < v_t)
             or (r.assignment_id is null and r.completed_at >= v_f and r.completed_at < v_t))
      order by 2 desc, 1 desc limit p_limit) x;
  elsif p_report in ('incidents', 'accidents') then
    select coalesce(jsonb_agg(to_jsonb(x) - 'id' - case when p_report = 'accidents' then 'type' else '' end
                              order by x.occurred_at desc, x.id desc), '[]'::jsonb) into v from (
      select i.id, i.occurred_at, i.created_at as reported_at, lt.label as type, ls.label as severity,
             la.label as activity, s.name as space, i.status
      from public.incidents i
      left join public.incident_lookups lt on lt.id = i.incident_type_id and lt.organization_id = i.organization_id
      left join public.incident_lookups ls on ls.id = i.severity_id and ls.organization_id = i.organization_id
      left join public.incident_lookups la on la.id = i.activity_id and la.organization_id = i.organization_id
      left join public.spaces s on s.id = i.space_id and s.organization_id = i.organization_id
      where i.organization_id = p_org and i.location_id = p_loc
        and i.kind = case when p_report = 'accidents' then 'accident' else 'incident' end
        and i.occurred_at >= v_f and i.occurred_at < v_t
      order by i.occurred_at desc, i.id desc limit p_limit) x;
  elsif p_report = 'daily_log' then
    select coalesce(jsonb_agg(to_jsonb(x) - 'id' order by x.created_at desc, x.id desc), '[]'::jsonb) into v from (
      select e.id, e.business_date, e.created_at, c.label as category, s.name as space, e.is_handoff as handoff,
             e.corrects_entry_id is not null as correction
      from public.daily_log_entries e
      join public.daily_log_categories c on c.id = e.category_id and c.organization_id = e.organization_id
      left join public.spaces s on s.id = e.space_id and s.organization_id = e.organization_id
      where e.organization_id = p_org and e.location_id = p_loc and e.business_date between p_from and p_to
      order by e.created_at desc, e.id desc limit p_limit) x;
  elsif p_report = 'headcounts' then
    select coalesce(jsonb_agg(to_jsonb(x) - 'id' order by x.counted_at desc, x.id desc), '[]'::jsonb) into v from (
      select h.id, h.counted_at, s.name as space, hp.label as point, h.count, h.capacity, h.over_capacity
      from public.headcounts h
      join public.spaces s on s.id = h.space_id and s.organization_id = h.organization_id
      left join public.headcount_points hp on hp.id = h.point_id and hp.organization_id = h.organization_id
      where h.organization_id = p_org and h.location_id = p_loc and h.counted_at >= v_f and h.counted_at < v_t
      order by h.counted_at desc, h.id desc limit p_limit) x;
  elsif p_report = 'tasks' then
    select coalesce(jsonb_agg(to_jsonb(x) - 'id' order by x.due_at desc, x.id desc), '[]'::jsonb) into v from (
      select t.id, t.due_at, t.title, t.status, t.priority, s.name as space, t.completed_at,
             case when t.status = 'done' then t.completed_at <= t.due_at end as done_on_time
      from public.tasks t
      left join public.spaces s on s.id = t.space_id and s.organization_id = t.organization_id
      where t.organization_id = p_org and t.location_id = p_loc and t.due_at >= v_f and t.due_at < v_t
      order by t.due_at desc, t.id desc limit p_limit) x;
  elsif p_report = 'bookings' then
    select coalesce(jsonb_agg(to_jsonb(x) - 'id' order by x.start_at desc, x.id desc), '[]'::jsonb) into v from (
      select b.id, b.start_at, b.end_at, round((extract(epoch from (b.end_at - b.start_at)) / 3600.0)::numeric, 2) as hours,
             s.name as space, b.title, b.kind, b.status
      from public.bookings b
      join public.spaces s on s.id = b.space_id and s.organization_id = b.organization_id
      where b.organization_id = p_org and b.location_id = p_loc and b.start_at >= v_f and b.start_at < v_t
      order by b.start_at desc, b.id desc limit p_limit) x;
  elsif p_report = 'work_orders' then
    select coalesce(jsonb_agg(to_jsonb(x) - 'id' order by x.created_at desc, x.id desc), '[]'::jsonb) into v from (
      select w.id, w.created_at, w.title, w.source, w.priority, w.status, w.due_on, w.completed_at,
             a.name as asset, s.name as space
      from public.work_orders w
      left join public.assets a on a.id = w.asset_id and a.organization_id = w.organization_id
      left join public.spaces s on s.id = w.space_id and s.organization_id = w.organization_id
      where w.organization_id = p_org and w.location_id = p_loc and w.created_at >= v_f and w.created_at < v_t
      order by w.created_at desc, w.id desc limit p_limit) x;
  elsif p_report = 'time_clock' then
    select coalesce(jsonb_agg(to_jsonb(x) - 'id' order by x.clock_in_at desc, x.id desc), '[]'::jsonb) into v from (
      select p.id, private.report_person_name(pe.preferred_name, pe.first_name, pe.last_name) as person,
             p.clock_in_at, p.clock_out_at, p.break_minutes,
             case when p.clock_out_at is not null then
               round((extract(epoch from (p.clock_out_at - p.clock_in_at)) / 3600.0 - p.break_minutes / 60.0)::numeric, 2) end as hours,
             p.source = 'admin_fix' as added_by_admin
      from public.time_punches p
      join public.people pe on pe.id = p.person_id and pe.organization_id = p.organization_id
      where p.organization_id = p_org and p.location_id = p_loc and p.clock_in_at >= v_f and p.clock_in_at < v_t
      order by p.clock_in_at desc, p.id desc limit p_limit) x;
  else
    raise exception 'unknown report' using errcode = 'invalid_parameter_value';
  end if;
  return v;
end;
$$;
revoke all on function private.report_export_rows(uuid, uuid, text, date, date, text, integer)
from public, anon, authenticated, service_role;

-- ===========================================================================
-- Export RPC
-- ===========================================================================
-- The rows of one report for an export file (p_format csv, xlsx or pdf: recorded, not used to
-- build anything here). Answers {"location_name", "timezone", "rows": [...], "row_count",
-- "truncated"}: at most 2,000 rows, newest first; truncated is true when there were more.
-- Every call spends one report_export write and writes one audit_log 'view' row. Refusals: 42501 not
-- signed in / not allowed (see private.report_export_level for the levels; accidents: accidents
-- admins only); 22023 "unknown report" / "unknown file type" / the date rules ("an export covers at
-- most 366 days"); PT429 slow down.
create function public.report_export(p_location_id uuid, p_report text, p_from date, p_to date, p_format text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_l public.locations%rowtype;
  v_rows jsonb;
  v_n integer;
  v_truncated boolean := false;
  v_role text := current_setting('role', true);
begin
  if v_uid is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if private.report_source_module(p_report) is null then
    raise exception 'unknown report' using errcode = 'invalid_parameter_value';
  end if;
  if p_format is null or p_format not in ('csv', 'xlsx', 'pdf') then
    raise exception 'unknown file type' using errcode = 'invalid_parameter_value';
  end if;
  v_l := private.report_location(p_location_id, p_report, private.report_export_level(p_report), p_from, p_to,
                                 private.export_max_days());
  perform private.enforce_write_limit('report_export');
  v_rows := private.report_export_rows(v_l.organization_id, v_l.id, v_l.timezone, p_from, p_to, p_report,
                                       private.export_max_rows() + 1);
  v_n := jsonb_array_length(v_rows);
  if v_n > private.export_max_rows() then
    v_truncated := true;
    v_rows := v_rows - private.export_max_rows();   -- drop the extra (oldest) row
    v_n := private.export_max_rows();
  end if;
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, new_row)
  values (v_l.organization_id, v_l.id, v_uid,
          (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = v_l.organization_id),
          v_role, 'view', 'public', private.report_export_table(p_report), v_l.id::text,
          jsonb_build_object('exported', p_format, 'report', p_report, 'from', p_from, 'to', p_to,
                             'rows', v_n, 'truncated', v_truncated)
          || case when p_report = 'accidents' then jsonb_build_object('kind', 'accident')
                  when p_report = 'incidents' then jsonb_build_object('kind', 'incident')
                  else '{}'::jsonb end);
  return jsonb_build_object('location_name', v_l.name, 'timezone', v_l.timezone, 'rows', v_rows,
                            'row_count', v_n, 'truncated', v_truncated);
end;
$$;

revoke all on function
  public.report_checklists(uuid, date, date),
  public.report_incidents(uuid, date, date),
  public.report_accidents(uuid, date, date),
  public.report_daily_log(uuid, date, date),
  public.report_headcounts(uuid, date, date),
  public.report_tasks(uuid, date, date),
  public.report_bookings(uuid, date, date),
  public.report_work_orders(uuid, date, date),
  public.report_time_clock(uuid, date, date),
  public.report_export(uuid, text, date, date, text)
from public, anon, authenticated, service_role;
grant execute on function
  public.report_checklists(uuid, date, date),
  public.report_incidents(uuid, date, date),
  public.report_accidents(uuid, date, date),
  public.report_daily_log(uuid, date, date),
  public.report_headcounts(uuid, date, date),
  public.report_tasks(uuid, date, date),
  public.report_bookings(uuid, date, date),
  public.report_work_orders(uuid, date, date),
  public.report_time_clock(uuid, date, date),
  public.report_export(uuid, text, date, date, text)
to authenticated;
