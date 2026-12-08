-- Phase 5a gate (20261211000100_facility_schedule): the ADR-0006 space rules (Gym vs Gym, Gym vs Court A, Court A vs
-- Court B), back-to-back bookings and buffers, a child space added under a parent with future bookings, a series with one
-- clash (all or nothing, and skip), booking.confirmed making its tasks exactly once (handler run twice), cancel cancelling
-- them, and a coverage gap reported, then gone once a published shift covers it, with an idempotent sweep.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(78);

-- Independent of supabase/seed.sql: clear the mock Phase 2 business rows a seeded database may hold, so counts below see only this file's rows.
-- Triggers are skipped (replica role) so neither the audit log nor the append-only guards see the cleanup; children go first.
set session_replication_role = replica;
delete from public.booking_coverage_alerts;
delete from public.booking_space_holds;
delete from public.bookings;
delete from public.booking_series;
delete from public.booking_task_templates;
delete from public.coverage_rules;
delete from public.task_events;
delete from public.acknowledgments;
delete from public.notice_audiences;
delete from public.notices;
delete from public.workflow_rules;
delete from public.tasks;
delete from public.task_templates;
delete from public.outbox_event_handlers;
delete from public.outbox_events;
delete from public.notification_deliveries;
delete from public.notifications;
delete from public.message_recipients;
delete from public.messages;
delete from public.shift_claims;
delete from public.shift_swaps;
delete from public.shifts;
delete from public.shift_template_items;
delete from public.shift_templates;
delete from public.schedules;
delete from public.availability;
delete from public.time_off_requests;
delete from public.person_qualifications;
delete from public.position_qualifications;
delete from public.positions;
delete from public.qualifications;
delete from public.checklist_runs;
delete from public.checklist_assignments;
delete from public.form_template_versions;
delete from public.form_templates;
delete from public.location_modules;
delete from public.incident_history;
delete from public.incident_sensitive_details;
delete from public.incident_parties;
delete from public.incidents;
delete from public.daily_log_reads;
delete from public.daily_log_entries;
delete from public.headcounts;
delete from public.headcount_points;
set session_replication_role = origin;



-- BEGIN SHARED FIXTURE: byte-identical in every fixture-using test file (check: see supabase/tests/database/000_catalog_guards.test.sql header notes).
--   org A: locations A1, A2;  org B: location B1.
--   users: u_orgadmin_a (org-scope admin A), u_locadmin_a1 (admin @A1), u_manager_a1, u_staff_a1,
--          u_staff_a2 (staff @A2), u_orgadmin_b, u_platform (platform admin, no account),
--          u_noaccount (signed in, no account), u_disabled_a (disabled account, staff @A1).
--          u_staff_b1 (staff @B1).
--   person without an account: p_unassigned_a (no assignment).
-- Ids are fixed: pg_temp.id('name') is md5 of the name. Nothing here depends on seed.sql or on other files.
-- pgTAP runs while impersonating anon/authenticated. The real Supabase stack already allows that;
-- the plain-Postgres stand-in (scripts/db/test-local.sh) creates pgTAP after its shim, so grant here.
-- Rolled back with the rest of the transaction.
grant usage on schema extensions to anon, authenticated, service_role;
grant execute on all functions in schema extensions to anon, authenticated, service_role;
create function pg_temp.id(p_name text) returns uuid language sql immutable
as $$ select md5('rec-reports-test-fixture:' || p_name)::uuid $$;
grant execute on function pg_temp.id(text) to public;

create function pg_temp.sys_role(p_key text) returns uuid language sql stable security definer set search_path = ''
as $$ select id from public.roles where organization_id is null and key = p_key $$;
grant execute on function pg_temp.sys_role(text) to public;

-- Switch identity: act_as('u_staff_a1') = authenticated with that user's JWT at assurance level aal2
-- (a verified second factor, which the admin tier needs); act_as('u_orgadmin_a', 'aal1') = first factor
-- only; act_as('u_orgadmin_a', 'none') = a JWT with no aal claim (counts as aal1);
-- act_as('anon'); act_as('service_role') = the server key (no user); act_as('postgres') (or null) goes back to the owner.
-- act_as_service('u_staff_a1') = a service_role connection that carries a USER's JWT (what the worker functions must refuse).
create function pg_temp.act_as(p_who text, p_aal text default 'aal2') returns void language plpgsql as $$
begin
  if p_who is null or p_who = 'postgres' then
    perform set_config('role', 'none', true);
    perform set_config('request.jwt.claims', '', true);
  elsif p_who = 'service_role' then
    perform set_config('role', 'none', true); perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
    perform set_config('role', 'service_role', true);
  elsif p_who = 'anon' then
    perform set_config('role', 'none', true);
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    perform set_config('role', 'anon', true);
  else
    perform set_config('role', 'none', true);
    perform set_config('request.jwt.claims',
      (jsonb_build_object('sub', pg_temp.id(p_who), 'role', 'authenticated')
        || case when p_aal = 'none' then '{}'::jsonb else jsonb_build_object('aal', p_aal) end)::text, true);
    perform set_config('role', 'authenticated', true);
  end if;
end $$;
grant execute on function pg_temp.act_as(text, text) to public;
create function pg_temp.act_as_service(p_who text) returns void language plpgsql as $$
begin
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims',
    jsonb_build_object('sub', pg_temp.id(p_who), 'role', 'service_role', 'aal', 'aal2')::text, true);
  perform set_config('role', 'service_role', true);
end $$;
grant execute on function pg_temp.act_as_service(text) to public;

-- Generic probes, all SECURITY INVOKER so RLS and grants apply to the current role.
-- cnt: rows visible in public.<table> matching a where clause; -1 if the role has no privilege.
create function pg_temp.cnt(p_table text, p_where text default 'true') returns bigint language plpgsql as $$
declare n bigint;
begin
  execute format('select count(*) from public.%I where %s', p_table, p_where) into n;
  return n;
exception when insufficient_privilege then return -1;
end $$;
-- affected: rows changed by an UPDATE/DELETE statement; -1 if the role has no privilege.
create function pg_temp.affected(p_sql text) returns bigint language plpgsql as $$
declare n bigint;
begin
  execute p_sql;
  get diagnostics n = row_count;
  return n;
exception when insufficient_privilege then return -1;
end $$;
-- try: 'ok' if the statement ran, else the SQLSTATE it failed with.
create function pg_temp.try(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then return sqlstate;
end $$;
grant execute on function pg_temp.cnt(text, text), pg_temp.affected(text), pg_temp.try(text) to public;

insert into auth.users (id, email) values
  (pg_temp.id('u_orgadmin_a'),  'orgadmin-a@test.invalid'),
  (pg_temp.id('u_locadmin_a1'), 'locadmin-a1@test.invalid'),
  (pg_temp.id('u_manager_a1'),  'manager-a1@test.invalid'),
  (pg_temp.id('u_staff_a1'),    'staff-a1@test.invalid'),
  (pg_temp.id('u_staff_a2'),    'staff-a2@test.invalid'),
  (pg_temp.id('u_orgadmin_b'),  'orgadmin-b@test.invalid'),
  (pg_temp.id('u_platform'),    'platform@test.invalid'),
  (pg_temp.id('u_noaccount'),   'noaccount@test.invalid'),
  (pg_temp.id('u_disabled_a'),  'disabled-a@test.invalid'),
  (pg_temp.id('u_staff_b1'),    'staff-b1@test.invalid');
insert into public.platform_admins (user_id, note) values (pg_temp.id('u_platform'), 'test fixture');

insert into public.organizations (id, name, slug) values
  (pg_temp.id('org_a'), 'Test Org A', 'test-org-a'), (pg_temp.id('org_b'), 'Test Org B', 'test-org-b');
insert into public.locations (id, organization_id, name, code, timezone) values
  (pg_temp.id('loc_a1'), pg_temp.id('org_a'), 'A1 Arena',  'A1', 'America/New_York'),
  (pg_temp.id('loc_a2'), pg_temp.id('org_a'), 'A2 Centre', 'A2', 'America/Chicago'),
  (pg_temp.id('loc_b1'), pg_temp.id('org_b'), 'B1 Pool',   'B1', 'America/Denver');
insert into public.job_titles (id, organization_id, name) values
  (pg_temp.id('jt_a'), pg_temp.id('org_a'), 'Lifeguard'), (pg_temp.id('jt_b'), pg_temp.id('org_b'), 'Lifeguard');
insert into public.roles (id, organization_id, key, name, rank) values
  (pg_temp.id('role_custom_a'), pg_temp.id('org_a'), 'lead', 'Lead', 30),
  (pg_temp.id('role_custom_b'), pg_temp.id('org_b'), 'lead', 'Lead', 30);
insert into public.role_default_permissions (id, role_id, module_key, level) values
  (pg_temp.id('rdp_a'), pg_temp.id('role_custom_a'), 'tasks', 'edit'),
  (pg_temp.id('rdp_b'), pg_temp.id('role_custom_b'), 'tasks', 'edit');

insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id(v.sp), pg_temp.id(v.org), pg_temp.id(v.loc), k.id, v.nm
from (values ('space_a1', 'org_a', 'loc_a1', 'A1 Main Pool'), ('space_a2', 'org_a', 'loc_a2', 'A2 Gym'),
             ('space_b1', 'org_b', 'loc_b1', 'B1 Pool')) v (sp, org, loc, nm)
join public.space_kinds k on k.organization_id = pg_temp.id(v.org) and k.key = 'pool';
insert into public.spaces (id, organization_id, location_id, space_kind_id, parent_space_id, name)
select pg_temp.id('space_a1_lane'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, pg_temp.id('space_a1'), 'A1 Lane 1'
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'pool';
insert into public.space_hours (id, organization_id, location_id, space_id, day_of_week, opens_at, closes_at) values
  (pg_temp.id('hours_a1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 1, '06:00', '22:00'),
  (pg_temp.id('hours_a2'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('space_a2'), 1, '06:00', '22:00'),
  (pg_temp.id('hours_b1'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('space_b1'), 1, '06:00', '22:00');
insert into public.space_closures (id, organization_id, location_id, space_id, starts_at, ends_at) values
  (pg_temp.id('closure_a1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), '2030-01-01', '2030-01-02'),
  (pg_temp.id('closure_a2'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), null,                   '2030-01-01', '2030-01-02'),
  (pg_temp.id('closure_b1'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('space_b1'), '2030-01-01', '2030-01-02');

insert into public.people (id, organization_id, first_name, last_name) values
  (pg_temp.id('p_orgadmin_a'),  pg_temp.id('org_a'), 'Olive',  'OrgAdminA'),
  (pg_temp.id('p_locadmin_a1'), pg_temp.id('org_a'), 'Lou',    'LocAdminA1'),
  (pg_temp.id('p_manager_a1'),  pg_temp.id('org_a'), 'Mia',    'ManagerA1'),
  (pg_temp.id('p_staff_a1'),    pg_temp.id('org_a'), 'Sam',    'StaffA1'),
  (pg_temp.id('p_staff_a2'),    pg_temp.id('org_a'), 'Sue',    'StaffA2'),
  (pg_temp.id('p_disabled_a'),  pg_temp.id('org_a'), 'Dan',    'DisabledA'),
  (pg_temp.id('p_unassigned_a'),pg_temp.id('org_a'), 'Una',    'UnassignedA'),
  (pg_temp.id('p_orgadmin_b'),  pg_temp.id('org_b'), 'Bea',    'OrgAdminB'),
  (pg_temp.id('p_staff_b1'),    pg_temp.id('org_b'), 'Bo',     'StaffB1');
insert into public.accounts (id, organization_id, person_id, user_id, disabled_at)
select pg_temp.id('acct_' || v.k), pg_temp.id(v.org), pg_temp.id('p_' || v.k), pg_temp.id('u_' || v.k),
       case when v.k = 'disabled_a' then now() end
from (values ('orgadmin_a', 'org_a'), ('locadmin_a1', 'org_a'), ('manager_a1', 'org_a'), ('staff_a1', 'org_a'),
             ('staff_a2', 'org_a'), ('disabled_a', 'org_a'), ('orgadmin_b', 'org_b'), ('staff_b1', 'org_b')) v (k, org);
insert into public.role_assignments (id, organization_id, person_id, role_id, location_id) values
  (pg_temp.id('ra_orgadmin_a'),  pg_temp.id('org_a'), pg_temp.id('p_orgadmin_a'),  pg_temp.sys_role('admin'),   null),
  (pg_temp.id('ra_locadmin_a1'), pg_temp.id('org_a'), pg_temp.id('p_locadmin_a1'), pg_temp.sys_role('admin'),   pg_temp.id('loc_a1')),
  (pg_temp.id('ra_manager_a1'),  pg_temp.id('org_a'), pg_temp.id('p_manager_a1'),  pg_temp.sys_role('manager'), pg_temp.id('loc_a1')),
  (pg_temp.id('ra_staff_a1'),    pg_temp.id('org_a'), pg_temp.id('p_staff_a1'),    pg_temp.sys_role('staff'),   pg_temp.id('loc_a1')),
  (pg_temp.id('ra_staff_a2'),    pg_temp.id('org_a'), pg_temp.id('p_staff_a2'),    pg_temp.sys_role('staff'),   pg_temp.id('loc_a2')),
  (pg_temp.id('ra_disabled_a'),  pg_temp.id('org_a'), pg_temp.id('p_disabled_a'),  pg_temp.sys_role('staff'),   pg_temp.id('loc_a1')),
  (pg_temp.id('ra_orgadmin_b'),  pg_temp.id('org_b'), pg_temp.id('p_orgadmin_b'),  pg_temp.sys_role('admin'),   null),
  (pg_temp.id('ra_staff_b1'),    pg_temp.id('org_b'), pg_temp.id('p_staff_b1'),    pg_temp.sys_role('staff'),   pg_temp.id('loc_b1'));
insert into public.user_permissions (id, organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('up_a'), pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), null, 'reports', 'view'),
  (pg_temp.id('up_b'), pg_temp.id('org_b'), pg_temp.id('p_staff_b1'), null, 'reports', 'view');
insert into public.person_job_titles (id, organization_id, person_id, job_title_id, location_id) values
  (pg_temp.id('pjt_a'), pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('jt_a'), null),
  (pg_temp.id('pjt_b'), pg_temp.id('org_b'), pg_temp.id('p_staff_b1'), pg_temp.id('jt_b'), null);
-- END SHARED FIXTURE

-- ---------------------------------------------------------------------------
-- Helpers for this file (the same in 440, 450 and 460)
-- ---------------------------------------------------------------------------
-- v: the value of an expression as text ('' for null / void), or 'ERR <sqlstate> <message>'.
create function pg_temp.v(p_sql text) returns text language plpgsql as $f$
declare r text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.v(text) to public;
create function pg_temp.reset_limits() returns void language sql as $f$ delete from private.rate_limit_counters $f$;
-- t: p_hours after the start of the current hour (fixed for the whole transaction).
create function pg_temp.t(p_hours numeric) returns timestamptz language sql stable
as $f$ select date_trunc('hour', now()) + make_interval(secs => p_hours * 3600) $f$;
grant execute on function pg_temp.t(numeric) to public;
-- lt: a local date and time at A1 (America/New_York).
create function pg_temp.lt(p_date date, p_time time) returns timestamptz language sql stable
as $f$ select (p_date + p_time) at time zone 'America/New_York' $f$;
grant execute on function pg_temp.lt(date, time) to public;
-- today_a1: today's date at A1.
create function pg_temp.today_a1() returns date language sql stable
as $f$ select (now() at time zone 'America/New_York')::date $f$;
grant execute on function pg_temp.today_a1() to public;
-- bkt: the SQL of a create_booking call from p_from to p_to (a fresh submission id each time).
create function pg_temp.bkt(p_space text, p_title text, p_from timestamptz, p_to timestamptz, p_setup integer default 0,
                            p_cleanup integer default 0, p_kind text default 'practice', p_override boolean default false,
                            p_loc text default 'loc_a1')
returns text language sql volatile as $f$
  select format('public.create_booking(%L::uuid, %L::uuid, %L, %L, %L::timestamptz, %L::timestamptz, %L::uuid, %s, %s, null, null, %L::boolean)',
                pg_temp.id(p_loc), pg_temp.id(p_space), p_title, p_kind, p_from, p_to, gen_random_uuid(),
                p_setup, p_cleanup, p_override)
$f$;
grant execute on function pg_temp.bkt(text, text, timestamptz, timestamptz, integer, integer, text, boolean, text) to public;
-- bk: the same, from pg_temp.t(p_from) to pg_temp.t(p_to).
create function pg_temp.bk(p_space text, p_title text, p_from numeric, p_to numeric, p_setup integer default 0,
                           p_cleanup integer default 0, p_kind text default 'practice', p_override boolean default false,
                           p_loc text default 'loc_a1')
returns text language sql volatile as $f$
  select pg_temp.bkt(p_space, p_title, pg_temp.t(p_from), pg_temp.t(p_to), p_setup, p_cleanup, p_kind, p_override, p_loc)
$f$;
grant execute on function pg_temp.bk(text, text, numeric, numeric, integer, integer, text, boolean, text) to public;
-- bid: the id of the booking with this title; b: that booking (both with the owner's rights).
create function pg_temp.bid(p_title text) returns uuid language sql stable security definer set search_path = ''
as $f$ select b.id from public.bookings b where b.title = p_title $f$;
grant execute on function pg_temp.bid(text) to public;
create function pg_temp.b(p_title text) returns public.bookings language sql stable security definer set search_path = ''
as $f$ select b from public.bookings b where b.title = p_title $f$;
grant execute on function pg_temp.b(text) to public;
-- ocnt: rows of public.<table> matching a where clause, with the owner's rights.
create function pg_temp.ocnt(p_table text, p_where text default 'true') returns bigint language plpgsql security definer
set search_path = '' as $f$
declare n bigint;
begin
  execute format('select count(*) from public.%I where %s', p_table, p_where) into n;
  return n;
end $f$;
grant execute on function pg_temp.ocnt(text, text) to public;
-- evs: how many outbox events of a type are about a booking.
create function pg_temp.evs(p_type text, p_booking uuid) returns bigint language sql stable security definer set search_path = ''
as $f$ select count(*) from public.outbox_events e where e.type = p_type and e.entity_id = p_booking $f$;
grant execute on function pg_temp.evs(text, uuid) to public;
create temp table ids (k text primary key, id uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $f$ select id from ids where k = p_k $f$;
grant execute on function pg_temp.gid(text) to public;

-- Spaces of this file at A1, without opening hours (always open): Gym, with Court A and Court B under it (ADR-0006).
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('gym'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'Gym'
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'gym';
insert into public.spaces (id, organization_id, location_id, space_kind_id, parent_space_id, name)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, pg_temp.id('gym'), v.nm
from (values ('court_a', 'Court A'), ('court_b', 'Court B')) v (k, nm)
join public.space_kinds k on k.organization_id = pg_temp.id('org_a') and k.key = 'court';

-- ev_of: the latest outbox event of a type about a booking.
create function pg_temp.ev_of(p_type text, p_booking uuid) returns uuid language sql stable security definer set search_path = ''
as $f$ select e.id from public.outbox_events e where e.type = p_type and e.entity_id = p_booking order by e.created_at desc, e.id limit 1 $f$;
grant execute on function pg_temp.ev_of(text, uuid) to public;
-- ser: the SQL of a create_booking_series call at A1 (all or nothing unless p_skip).
create function pg_temp.ser(p_space text, p_title text, p_days integer[], p_time time, p_from date, p_to date, p_csid text,
                            p_skip boolean default false)
returns text language sql stable as $f$
  select format('(select row(s.*)::text from public.create_booking_series(p_location_id => %L::uuid, p_space_id => %L::uuid, '
                'p_title => %L, p_kind => %L, p_days_of_week => %L::integer[], p_start_time => %L::time, p_duration_minutes => 60, '
                'p_starts_on => %L::date, p_ends_on => %L::date, p_client_submission_id => %L::uuid, p_skip_conflicts => %L::boolean) s)',
                pg_temp.id('loc_a1'), pg_temp.id(p_space), p_title, 'program', p_days, p_time, p_from, p_to, pg_temp.id(p_csid), p_skip)
$f$;
grant execute on function pg_temp.ser(text, text, integer[], time, date, date, text, boolean) to public;
-- span: how a booking time reads in a clash message ("Fri Dec 11, 6:00 PM to 7:00 PM", A1 time).
create function pg_temp.span(p_from timestamptz, p_to timestamptz) returns text language sql stable
as $f$ select to_char(p_from at time zone 'America/New_York', 'Dy Mon FMDD, FMHH12:MI AM') || ' to '
              || to_char(p_to at time zone 'America/New_York', 'FMHH12:MI AM') $f$;
-- mk_shift: a shift of the gate position at A1, in the schedule of its week (made with p_status when missing).
create function pg_temp.mk_shift(p_person text, p_start timestamptz, p_end timestamptz, p_status text default 'published')
returns uuid language plpgsql as $f$
declare v_wk date; v_sc uuid; v_id uuid;
begin
  v_wk := (p_start at time zone 'America/New_York')::date;
  v_wk := v_wk - (extract(isodow from v_wk)::int - 1);
  select sc.id into v_sc from public.schedules sc where sc.location_id = pg_temp.id('loc_a1') and sc.week_start = v_wk;
  if v_sc is null then
    insert into public.schedules (id, organization_id, location_id, week_start, status, published_at)
    values (pg_temp.id('gate_schedule'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), v_wk, p_status,
            case when p_status = 'published' then now() end) returning id into v_sc;
  end if;
  insert into public.shifts (organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id)
  values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), v_sc, pg_temp.id('pos_gate'), p_start, p_end, pg_temp.id(p_person))
  returning id into v_id;
  return v_id;
end $f$;
-- gaps: the coverage gaps at A1 over the next 48 hours as (booking title, required, scheduled) text, as the caller.
create function pg_temp.gaps() returns text language plpgsql as $f$
declare r text;
begin
  select coalesce(string_agg(format('%s %s/%s', pg_temp.ttl(g.booking_id), g.scheduled, g.required), '; ' order by g.start_at), '')
  into r from public.coverage_gaps(pg_temp.id('loc_a1'), pg_temp.t(0), pg_temp.t(48)) g;
  return r;
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
create function pg_temp.ttl(p_booking uuid) returns text language sql stable security definer set search_path = ''
as $f$ select b.title from public.bookings b where b.id = p_booking $f$;
grant execute on function pg_temp.gaps(), pg_temp.ttl(uuid), pg_temp.span(timestamptz, timestamptz) to public;
-- D: three days from today at A1 (more than 48 hours ahead at any time of day, so outside the coverage window).
create function pg_temp.d(p_plus integer default 0) returns date language sql stable
as $f$ select pg_temp.today_a1() + 3 + p_plus $f$;
grant execute on function pg_temp.d(integer) to public;

-- ===========================================================================
-- Gate 1: Gym vs Gym, Gym vs Court A, Court A vs Court B (ADR-0006)
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bkt('gym', 'Gym league', pg_temp.lt(pg_temp.d(), '18:00'), pg_temp.lt(pg_temp.d(), '19:00'))),
  '^[0-9a-f-]{36}$', 'manager A1 books the whole Gym from 6 to 7 PM');
select is(pg_temp.ocnt('booking_space_holds', format('booking_id = %L and active', pg_temp.bid('Gym league'))), 3::bigint,
  'the booking holds the Gym and both of its courts');
select is(pg_temp.v(pg_temp.bkt('gym', 'Gym clash', pg_temp.lt(pg_temp.d(), '18:30'), pg_temp.lt(pg_temp.d(), '19:30'))),
  'ERR 23P01 Gym is already booked ' || pg_temp.span(pg_temp.lt(pg_temp.d(), '18:00'), pg_temp.lt(pg_temp.d(), '19:00')),
  'gate: Gym vs Gym clashes (23P01), in plain words that name the space and the booked time');
select is(pg_temp.bid('Gym clash'), null, 'and nothing was written');
select is(pg_temp.v(pg_temp.bkt('court_a', 'Court A in league', pg_temp.lt(pg_temp.d(), '18:45'), pg_temp.lt(pg_temp.d(), '19:15'))),
  'ERR 23P01 Gym is already booked ' || pg_temp.span(pg_temp.lt(pg_temp.d(), '18:00'), pg_temp.lt(pg_temp.d(), '19:00')),
  'gate: Court A during a Gym booking clashes (the Gym holds Court A), and the message names the Gym');
select matches(pg_temp.v(pg_temp.bkt('court_a', 'Court A open play', pg_temp.lt(pg_temp.d(), '12:00'), pg_temp.lt(pg_temp.d(), '13:00'))),
  '^[0-9a-f-]{36}$', 'Court A is booked from noon to 1 PM');
select matches(pg_temp.v(pg_temp.bkt('court_b', 'Court B open play', pg_temp.lt(pg_temp.d(), '12:00'), pg_temp.lt(pg_temp.d(), '13:00'))),
  '^[0-9a-f-]{36}$', 'gate: Court B at the same time is allowed (Court A vs Court B)');
select is(pg_temp.v(pg_temp.bkt('gym', 'Gym at noon', pg_temp.lt(pg_temp.d(), '12:30'), pg_temp.lt(pg_temp.d(), '13:30'))),
  'ERR 23P01 Court A is already booked ' || pg_temp.span(pg_temp.lt(pg_temp.d(), '12:00'), pg_temp.lt(pg_temp.d(), '13:00')),
  'gate: the whole Gym while a court is booked clashes (Gym vs Court A, the other way round)');
select is(pg_temp.ocnt('booking_space_holds', format('booking_id in (%L, %L) and active', pg_temp.bid('Court A open play'),
                                                    pg_temp.bid('Court B open play'))), 2::bigint,
  'a court booking holds only its court');

-- ===========================================================================
-- Gate 2: back to back without buffers is allowed; buffers cause a clash
-- ===========================================================================
select matches(pg_temp.v(pg_temp.bkt('court_a', 'Court A next', pg_temp.lt(pg_temp.d(), '13:00'), pg_temp.lt(pg_temp.d(), '14:00'))),
  '^[0-9a-f-]{36}$', 'gate: a booking that starts when the last one ends (no setup or cleanup) is allowed');
select matches(pg_temp.v(pg_temp.bkt('court_b', 'Court B lesson', pg_temp.lt(pg_temp.d(), '14:00'), pg_temp.lt(pg_temp.d(), '15:00'),
                                     p_cleanup => 30)),
  '^[0-9a-f-]{36}$', 'Court B lesson from 2 to 3 PM with 30 minutes of cleanup');
select is(pg_temp.ocnt('booking_space_holds', format('booking_id = %L and held_range = tstzrange(%L::timestamptz, %L::timestamptz)',
                                                    pg_temp.bid('Court B lesson'), pg_temp.lt(pg_temp.d(), '14:00'), pg_temp.lt(pg_temp.d(), '15:30'))),
  1::bigint, 'its hold runs to 3:30 PM (the cleanup is held too)');
select is(pg_temp.v(pg_temp.bkt('court_b', 'Court B right after', pg_temp.lt(pg_temp.d(), '15:00'), pg_temp.lt(pg_temp.d(), '16:00'))),
  'ERR 23P01 Court B is already booked ' || pg_temp.span(pg_temp.lt(pg_temp.d(), '14:00'), pg_temp.lt(pg_temp.d(), '15:00'))
  || ' (held ' || pg_temp.span(pg_temp.lt(pg_temp.d(), '14:00'), pg_temp.lt(pg_temp.d(), '15:30')) || ' with setup and cleanup)',
  'gate: a booking inside the other''s cleanup clashes, and the message shows the held time');
select is(pg_temp.v(pg_temp.bkt('court_b', 'Court B with setup', pg_temp.lt(pg_temp.d(), '16:00'), pg_temp.lt(pg_temp.d(), '17:00'),
                                p_setup => 31)),
  'ERR 23P01 Court B is already booked ' || pg_temp.span(pg_temp.lt(pg_temp.d(), '14:00'), pg_temp.lt(pg_temp.d(), '15:00'))
  || ' (held ' || pg_temp.span(pg_temp.lt(pg_temp.d(), '14:00'), pg_temp.lt(pg_temp.d(), '15:30')) || ' with setup and cleanup)',
  'gate: a setup time that reaches into the other''s cleanup clashes');
select matches(pg_temp.v(pg_temp.bkt('court_b', 'Court B with setup', pg_temp.lt(pg_temp.d(), '16:00'), pg_temp.lt(pg_temp.d(), '17:00'),
                                     p_setup => 30)),
  '^[0-9a-f-]{36}$', 'twin: a setup that ends where the cleanup ends is allowed');

-- ===========================================================================
-- Gate 3: a child space added under a parent with future bookings
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try(format($$insert into public.spaces (id, organization_id, location_id, space_kind_id, parent_space_id, name)
                               select %L, %L, %L, k.id, %L, 'Court C' from public.space_kinds k
                               where k.organization_id = %L and k.key = 'court'$$,
                             pg_temp.id('court_c'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('gym'), pg_temp.id('org_a'))),
  'ok', 'org admin A adds Court C under the Gym');
select is(pg_temp.ocnt('booking_space_holds', format('booking_id = %L and space_id = %L and active', pg_temp.bid('Gym league'), pg_temp.id('court_c'))),
  1::bigint, 'gate: the new court at once holds the Gym''s future booking');
select is(pg_temp.ocnt('booking_space_holds', format('space_id = %L', pg_temp.id('court_c'))), 1::bigint,
  'and only that one (court bookings are not copied)');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.bkt('court_c', 'Court C in league', pg_temp.lt(pg_temp.d(), '18:15'), pg_temp.lt(pg_temp.d(), '18:45'))),
  'ERR 23P01 Gym is already booked ' || pg_temp.span(pg_temp.lt(pg_temp.d(), '18:00'), pg_temp.lt(pg_temp.d(), '19:00')),
  'gate: so Court C cannot be booked during the Gym booking');
select matches(pg_temp.v(pg_temp.bkt('court_c', 'Court C morning', pg_temp.lt(pg_temp.d(), '09:00'), pg_temp.lt(pg_temp.d(), '10:00'))),
  '^[0-9a-f-]{36}$', 'twin: Court C is free at other times');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try(format('update public.spaces set parent_space_id = null where id = %L', pg_temp.id('court_c'))), '23514',
  'a space with future bookings cannot move out from under its parent (23514)');
select is(pg_temp.try(format('update public.spaces set parent_space_id = %L where id = %L', pg_temp.id('gym'), pg_temp.id('space_a1_lane'))),
  '23514', 'nor can a space move under a parent with future bookings');
select is(pg_temp.try(format('update public.spaces set parent_space_id = null where id = %L', pg_temp.id('space_a1_lane'))),
  'ok', 'twin: a space whose parent and itself have no bookings can move');

-- ===========================================================================
-- Gate 4: a series with one clash, all or nothing and skip
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bkt('court_a', 'Blocker', pg_temp.lt(pg_temp.d(7), '07:00'), pg_temp.lt(pg_temp.d(7), '08:00'))),
  '^[0-9a-f-]{36}$', 'a one-off booking of Court A at 7 AM a week after D');
select is(pg_temp.v(pg_temp.ser('court_a', 'Morning club', array[extract(isodow from pg_temp.d())::int], '07:00', pg_temp.d(), pg_temp.d(21), 'ser_1')),
  format('(,0,{%s},{},{})', pg_temp.d(7)),
  'gate: a 4-week series with one clash, all or nothing: no series, 0 bookings, and the clash date');
select is(pg_temp.ocnt('bookings', $$title = 'Morning club'$$) + pg_temp.ocnt('booking_series', $$title = 'Morning club'$$), 0::bigint,
  'and nothing was written (no series, no booking)');
select is(pg_temp.ocnt('outbox_events', format($$type = 'booking.confirmed' and created_at = now() and entity_id not in (select id from public.bookings)$$)),
  0::bigint, 'and no event of a rolled-back booking is left');
select matches(pg_temp.v(pg_temp.ser('court_a', 'Morning club', array[extract(isodow from pg_temp.d())::int], '07:00', pg_temp.d(), pg_temp.d(21), 'ser_2', true)),
  format('^\([0-9a-f-]{36},3,\{%s\},\{\},\{\}\)$', pg_temp.d(7)),
  'gate: the same series with skip: written, 3 bookings, the clash date skipped');
select is(pg_temp.ocnt('bookings', $$title = 'Morning club' and status = 'confirmed'$$), 3::bigint, 'three bookings of the series exist');
select is(pg_temp.ocnt('booking_series', format($$title = 'Morning club' and booking_count = 3 and skipped_clash_dates = '{%s}' and skipped_closed_dates = '{}'$$, pg_temp.d(7))),
  1::bigint, 'the series records its count and the skipped date');
select is(pg_temp.ocnt('outbox_events', $$type = 'booking.confirmed' and entity_id in (select id from public.bookings where title = 'Morning club')$$),
  3::bigint, 'each written booking emitted one booking.confirmed');
select is(pg_temp.ocnt('bookings', format($$title = 'Morning club' and (start_at at time zone 'America/New_York')::date = %L$$, pg_temp.d(7))),
  0::bigint, 'none on the clash date');
select is(pg_temp.v(pg_temp.ser('court_a', 'Morning club', array[extract(isodow from pg_temp.d())::int], '07:00', pg_temp.d(), pg_temp.d(21), 'ser_2', true)),
  pg_temp.v(format($$(select row(s.id, s.booking_count, s.skipped_clash_dates, s.skipped_closed_dates, s.skipped_dst_dates)::text from public.booking_series s where s.title = 'Morning club')$$)),
  'sending the same series again (same submission id) returns the first answer');
select is(pg_temp.ocnt('bookings', $$title = 'Morning club'$$), 3::bigint, 'and writes nothing more');

-- ===========================================================================
-- Gate 5: booking.confirmed makes its tasks exactly once; cancel cancels them
-- ===========================================================================
select pg_temp.act_as('postgres');
insert into public.task_templates (id, organization_id, location_id, title, default_priority) values
  (pg_temp.id('tt_nets'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Set up nets', 'high'),
  (pg_temp.id('tt_sweep'), pg_temp.id('org_a'), null, 'Sweep the floor', 'normal');
select pg_temp.act_as('u_manager_a1');
insert into ids values
  ('btt_nets', public.save_booking_task_template(pg_temp.id('loc_a1'), 'game', pg_temp.id('tt_nets'), 'before_start', 45)),
  ('btt_sweep', public.save_booking_task_template(pg_temp.id('loc_a1'), 'game', pg_temp.id('tt_sweep'), 'after_end', 15));
select is((select count(*) from ids where k like 'btt_%' and id is not null), 2::bigint, 'manager A1 sets two tasks for games: nets 45 min before, sweep 15 min after');
select matches(pg_temp.v(pg_temp.bkt('gym', 'Gym game', pg_temp.lt(pg_temp.d(1), '15:00'), pg_temp.lt(pg_temp.d(1), '17:00'), p_kind => 'game')),
  '^[0-9a-f-]{36}$', 'a game in the Gym');
select is(pg_temp.evs('booking.confirmed', pg_temp.bid('Gym game')), 1::bigint, 'it emitted one booking.confirmed');
select is((pg_temp.b('Gym game')).confirmed_event_id, pg_temp.ev_of('booking.confirmed', pg_temp.bid('Gym game')),
  'and recorded it as its confirmation');
select pg_temp.act_as('service_role');
select is(public.create_booking_tasks((pg_temp.b('Gym game')).confirmed_event_id), 2, 'gate: the handler makes the two tasks');
select is(public.create_booking_tasks((pg_temp.b('Gym game')).confirmed_event_id), 2, 'gate: the handler runs again: still the same two');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('tasks', format('source_event_id = %L', (pg_temp.b('Gym game')).confirmed_event_id)), 2::bigint,
  'gate: exactly two tasks exist for the booking');
select results_eq(format($$select title, priority, due_at, space_id, source_rule_id is null, status from public.tasks
                           where source_event_id = %L order by title$$, (pg_temp.b('Gym game')).confirmed_event_id),
  format($$values ('Set up nets'::text, 'high'::text, %L::timestamptz, %L::uuid, true, 'open'::text),
                  ('Sweep the floor', 'normal', %L::timestamptz, %L::uuid, true, 'open')$$,
         pg_temp.lt(pg_temp.d(1), '14:15'), pg_temp.id('gym'), pg_temp.lt(pg_temp.d(1), '17:15'), pg_temp.id('gym')),
  'each is due by its anchor and offset, at the booked space, from no workflow rule');
select is(pg_temp.ocnt('task_events', format($$kind = 'created' and task_id in (select id from public.tasks where source_event_id = %L)$$,
                                             (pg_temp.b('Gym game')).confirmed_event_id)), 2::bigint,
  'and has exactly one created history row');
select is(pg_temp.ocnt('outbox_events', format($$type = 'task.created' and entity_id in (select id from public.tasks where source_event_id = %L)$$,
                                               (pg_temp.b('Gym game')).confirmed_event_id)), 2::bigint,
  'and one task.created event');
select pg_temp.act_as('service_role');
select is(public.create_booking_tasks((pg_temp.b('Court A open play')).confirmed_event_id), 0, 'a practice (no booking tasks for practices) makes none');
select is(public.cancel_booking_tasks((pg_temp.b('Gym game')).confirmed_event_id), 0, 'cancel_booking_tasks ignores an event that is not booking.cancelled');

-- moved: the tasks follow
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.update_booking(%L::uuid, %L::uuid, %L, %L::timestamptz, %L::timestamptz, 0, 0, null, null)',
                           pg_temp.bid('Gym game'), pg_temp.id('gym'), 'Gym game', pg_temp.lt(pg_temp.d(2), '15:00'), pg_temp.lt(pg_temp.d(2), '17:00'))),
  '', 'the game moves a day later');
select is(pg_temp.evs('booking.rescheduled', pg_temp.bid('Gym game')), 1::bigint, 'one booking.rescheduled');
select pg_temp.act_as('service_role');
select is(public.move_booking_tasks(pg_temp.ev_of('booking.rescheduled', pg_temp.bid('Gym game'))), 2, 'the handler moves both tasks');
select is(public.move_booking_tasks(pg_temp.ev_of('booking.rescheduled', pg_temp.bid('Gym game'))), 0, 'run again: nothing more to move');
select pg_temp.act_as('postgres');
select results_eq(format($$select title, due_at from public.tasks where source_event_id = %L order by title$$, (pg_temp.b('Gym game')).confirmed_event_id),
  format($$values ('Set up nets'::text, %L::timestamptz), ('Sweep the floor', %L::timestamptz)$$,
         pg_temp.lt(pg_temp.d(2), '14:15'), pg_temp.lt(pg_temp.d(2), '17:15')),
  'both are due again relative to the new time');

-- cancelled: the tasks are cancelled
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.cancel_booking(%L)', pg_temp.bid('Gym game'))), '', 'the game is cancelled');
select pg_temp.act_as('service_role');
select is(public.cancel_booking_tasks(pg_temp.ev_of('booking.cancelled', pg_temp.bid('Gym game'))), 2, 'gate: cancel cancels both tasks');
select is(public.cancel_booking_tasks(pg_temp.ev_of('booking.cancelled', pg_temp.bid('Gym game'))), 0, 'run again: nothing left open');
select is(public.create_booking_tasks((pg_temp.b('Gym game')).confirmed_event_id), 0, 'a late booking.confirmed run for the cancelled booking makes nothing');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('tasks', format($$source_event_id = %L and status = 'cancelled'$$, (pg_temp.b('Gym game')).confirmed_event_id)), 2::bigint,
  'both tasks are cancelled, and there are still only two');
select is(pg_temp.ocnt('task_events', format($$kind = 'cancelled' and actor_person_id is null and task_id in (select id from public.tasks where source_event_id = %L)$$,
                                             (pg_temp.b('Gym game')).confirmed_event_id)), 2::bigint,
  'each has one cancelled history row by the system');

-- ===========================================================================
-- Gate 6: a coverage gap is reported, then gone once a published shift covers it; the sweep is idempotent
-- ===========================================================================
insert into public.positions (id, organization_id, location_id, name) values
  (pg_temp.id('pos_gate'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Gym attendant');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(format('public.save_coverage_rule(%L::uuid, %L::uuid, 2, null, %L::uuid)', pg_temp.id('loc_a1'), pg_temp.id('pos_gate'), pg_temp.id('gym'))),
  '^[0-9a-f-]{36}$', 'a coverage rule: 2 Gym attendants for every booking of the Gym or its courts');
select matches(pg_temp.v(pg_temp.bk('court_a', 'Soon practice', 20, 22)), '^[0-9a-f-]{36}$', 'a practice on Court A in 20 hours');
select is(pg_temp.gaps(), 'Soon practice 0/2', 'gate: the gap is reported (0 of 2 scheduled)');
select pg_temp.act_as('service_role');
select is(public.emit_coverage_gap_events(), 1, 'the sweep announces it once');
select is(public.emit_coverage_gap_events(), 0, 'gate: the sweep is idempotent (run again: nothing new)');
select pg_temp.act_as('postgres');
select is(pg_temp.evs('booking.coverage_gap', pg_temp.bid('Soon practice')), 1::bigint, 'one booking.coverage_gap event');
select is(pg_temp.ocnt('booking_coverage_alerts', format($$booking_id = %L and position_id = %L and required = 2 and scheduled = 0 and cleared_at is null
                                                          and event_id = %L$$, pg_temp.bid('Soon practice'), pg_temp.id('pos_gate'),
                                                         pg_temp.ev_of('booking.coverage_gap', pg_temp.bid('Soon practice')))),
  1::bigint, 'and one open alert that names it');
select pg_temp.act_as('service_role');
select ok(exists (select 1 from public.worker_coverage_gap_recipients(pg_temp.ev_of('booking.coverage_gap', pg_temp.bid('Soon practice'))) r
                  where r.person_id = pg_temp.id('p_manager_a1')),
  'the manager is told');
select ok(not exists (select 1 from public.worker_coverage_gap_recipients(pg_temp.ev_of('booking.coverage_gap', pg_temp.bid('Soon practice'))) r
                      where r.person_id in (pg_temp.id('p_staff_a1'), pg_temp.id('p_staff_a2'), pg_temp.id('p_orgadmin_b'))),
  'staff and the other organization are not');

-- two people on a draft schedule do not count
select pg_temp.act_as('postgres');
insert into ids values
  ('sh_staff', pg_temp.mk_shift('p_staff_a1', pg_temp.t(19), pg_temp.t(23), 'draft')),
  ('sh_mgr', pg_temp.mk_shift('p_manager_a1', pg_temp.t(19), pg_temp.t(21), 'draft'));
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.gaps(), 'Soon practice 0/2', 'shifts on a draft schedule do not cover it');
select pg_temp.act_as('postgres');
update public.schedules set status = 'published', published_at = now() where id = pg_temp.id('gate_schedule');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.gaps(), 'Soon practice 1/2', 'published: still a gap, 1 of 2 (the manager leaves an hour before the end)');
select pg_temp.act_as('service_role');
select is(public.emit_coverage_gap_events(), 0, 'the sweep does not announce the same gap again');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('booking_coverage_alerts', 'cleared_at is null'), 1::bigint, 'its alert stays open');
update public.shifts set ends_at = pg_temp.t(23) where id = pg_temp.gid('sh_mgr');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.gaps(), '', 'gate: with two people on published shifts for the whole time the gap is gone');
select pg_temp.act_as('service_role');
select is(public.emit_coverage_gap_events(), 0, 'the sweep announces nothing');
select is((select count(*) from public.worker_coverage_gap_recipients(pg_temp.ev_of('booking.coverage_gap', pg_temp.bid('Soon practice')))),
  0::bigint, 'and the old event now tells nobody');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('booking_coverage_alerts', 'cleared_at is not null'), 1::bigint, 'the sweep cleared the alert');
select pg_temp.act_as('service_role');
select is(public.emit_coverage_gap_events(), 0, 'run again: still nothing');
select pg_temp.act_as('postgres');
update public.shifts set status = 'cancelled', cancelled_at = now() where id = pg_temp.gid('sh_mgr');
select pg_temp.act_as('service_role');
select is(public.emit_coverage_gap_events(), 1, 'a gap that comes back is announced again (once)');
select is(public.emit_coverage_gap_events(), 0, 'and only once');
select pg_temp.act_as('postgres');
select is(pg_temp.evs('booking.coverage_gap', pg_temp.bid('Soon practice')), 2::bigint, 'two booking.coverage_gap events in all');

select * from finish();
rollback;
