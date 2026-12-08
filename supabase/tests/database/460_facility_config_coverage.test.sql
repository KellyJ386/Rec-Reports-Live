-- Phase 5a configuration and coverage (20261211000100_facility_schedule): booking task templates and coverage rules
-- (RPCs by level and across organizations, limits, RLS), coverage_gaps, admin_attention's coverage_gaps_48h, the
-- coverage sweep (window, limit, per-location hourly cap), the worker functions (service only), and an archived child
-- space whose restore clashes with its parent's bookings.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(112);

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

-- stt: the SQL of a save_booking_task_template call at a location.
create function pg_temp.stt(p_loc text, p_kind text, p_tt text, p_anchor text default 'before_start', p_offset integer default 30,
                            p_id uuid default null)
returns text language sql stable as $f$
  select format('public.save_booking_task_template(%L::uuid, %L, %L::uuid, %L, %L::integer, %L::uuid)',
                pg_temp.id(p_loc), p_kind, pg_temp.id(p_tt), p_anchor, p_offset, p_id)
$f$;
grant execute on function pg_temp.stt(text, text, text, text, integer, uuid) to public;
-- scr: the SQL of a save_coverage_rule call at a location.
create function pg_temp.scr(p_loc text, p_pos text, p_min integer, p_kind text default null, p_space text default null,
                            p_rule uuid default null)
returns text language sql stable as $f$
  select format('public.save_coverage_rule(%L::uuid, %L::uuid, %L::integer, %L, %L::uuid, null, %L::uuid)',
                pg_temp.id(p_loc), pg_temp.id(p_pos), p_min, p_kind, case when p_space is not null then pg_temp.id(p_space) end, p_rule)
$f$;
grant execute on function pg_temp.scr(text, text, integer, text, text, uuid) to public;
-- att: admin_attention's coverage_gaps_48h at a location, or the error.
create function pg_temp.att(p_loc text) returns text language plpgsql as $f$
declare r text;
begin
  select coalesce(a.coverage_gaps_48h::text, 'null') into r from public.admin_attention(pg_temp.id(p_loc)) a;
  return r;
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.att(text) to public;
-- ngaps: how many coverage gaps the caller sees at a location over the next 48 hours, or the error.
create function pg_temp.ngaps(p_loc text) returns text language plpgsql as $f$
declare r text;
begin
  select count(*)::text into r from public.coverage_gaps(pg_temp.id(p_loc), pg_temp.t(0), pg_temp.t(48));
  return r;
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.ngaps(text) to public;
create function pg_temp.ev_of(p_type text, p_booking uuid) returns uuid language sql stable security definer set search_path = ''
as $f$ select e.id from public.outbox_events e where e.type = p_type and e.entity_id = p_booking order by e.created_at desc, e.id limit 1 $f$;
grant execute on function pg_temp.ev_of(text, uuid) to public;

select pg_temp.act_as('postgres');
insert into public.task_templates (id, organization_id, location_id, title) values
  (pg_temp.id('tt_a1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Set up chairs'),
  (pg_temp.id('tt_org'), pg_temp.id('org_a'), null, 'Check the doors'),
  (pg_temp.id('tt_a2'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'A2 only'),
  (pg_temp.id('tt_b1'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), 'B1 chairs');
insert into public.task_templates (id, organization_id, location_id, title, archived_at) values
  (pg_temp.id('tt_old'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Old task', now());
insert into public.positions (id, organization_id, location_id, name) values
  (pg_temp.id('pos_a1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Court monitor'),
  (pg_temp.id('pos_a2'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'A2 monitor'),
  (pg_temp.id('pos_b1'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), 'B1 monitor');
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('b_court'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), k.id, 'B court'
from public.space_kinds k where k.organization_id = pg_temp.id('org_b') and k.key = 'court';

-- ===========================================================================
-- save_booking_task_template / archive_booking_task_template
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_a1')), '^[0-9a-f-]{36}$', 'manager A1 (facility_schedule admin) adds a task for rentals');
insert into ids values ('btt_chairs', (select id from public.booking_task_templates where task_template_id = pg_temp.id('tt_a1')));
select matches(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_org', 'after_end', 0)), '^[0-9a-f-]{36}$', 'an organization-wide task template is fine too');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_a1')), 'ERR 22023 that task is already made for this kind of booking', 'the same task twice for one kind is refused');
select matches(pg_temp.v(pg_temp.stt('loc_a1', 'game', 'tt_a1')), '^[0-9a-f-]{36}$', 'twin: the same task for another kind is fine');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_a2')), 'ERR 22023 unknown task template', 'a task template of another location is refused');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_b1')), 'ERR 22023 unknown task template', 'a task template of another organization is refused');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_old')), 'ERR 22023 unknown task template', 'an archived task template is refused');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'party', 'tt_a1')), 'ERR 22023 choose a kind of booking', 'an unknown kind is refused');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_a1', 'during')), 'ERR 22023 choose before the start or after the end', 'an unknown anchor is refused');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_a1', 'before_start', 1441)), 'ERR 22023 the offset is 0 to 1440 minutes', 'an offset over a day is refused');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_a1', 'after_end', 60, pg_temp.gid('btt_chairs'))), pg_temp.gid('btt_chairs')::text,
  'the manager changes its anchor and offset');
select is(pg_temp.ocnt('booking_task_templates', format($$id = %L and anchor = 'after_end' and offset_minutes = 60$$, pg_temp.gid('btt_chairs'))), 1::bigint, 'and it is saved');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'game', 'tt_a1', 'after_end', 60, pg_temp.gid('btt_chairs'))), 'ERR 22023 the kind and the task template cannot change',
  'the kind cannot change');
select is(pg_temp.v(format('public.archive_booking_task_template(%L)', pg_temp.gid('btt_chairs'))), '', 'the manager archives it');
select matches(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_a1')), '^[0-9a-f-]{36}$', 'and may add the same task again');
select is(pg_temp.v(format('public.archive_booking_task_template(%L, false)', pg_temp.gid('btt_chairs'))),
  'ERR 22023 that task is already made for this kind of booking', 'so the old one cannot be restored');
-- at most 5 per location and kind
select pg_temp.act_as('postgres');
insert into public.task_templates (id, organization_id, location_id, title)
select pg_temp.id('tt_n' || n), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Task ' || n from generate_series(1, 4) n;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_n1')) ~ '^[0-9a-f-]{36}$' and pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_n2')) ~ '^[0-9a-f-]{36}$'
          and pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_n3')) ~ '^[0-9a-f-]{36}$', true, 'rentals now have 5 tasks');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'rental', 'tt_n4')), 'ERR 23514 at most 5 tasks per kind of booking', 'a sixth is refused');
-- who may
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'program', 'tt_a1')), 'ERR 42501 not allowed', 'staff A1 (view) cannot add a booking task');
select is(pg_temp.v(format('public.archive_booking_task_template(%L)', pg_temp.gid('btt_chairs'))), 'ERR 42501 not allowed', 'nor archive one');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'facility_schedule', 'admin');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'program', 'tt_a1')), 'ERR 22023 unknown task template',
  'staff A1 with facility_schedule admin but without tasks admin cannot use a task template they cannot read');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_staff_a1') and module_key = 'facility_schedule';
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'program', 'tt_a1')), 'ERR 42501 not allowed', 'staff A2 cannot');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'program', 'tt_a1')), 'ERR 42501 not allowed', 'org admin B cannot add one at A1');
select is(pg_temp.v(pg_temp.stt('loc_b1', 'program', 'tt_b1', 'before_start', 30, pg_temp.gid('btt_chairs'))), 'ERR 42501 not allowed',
  'nor change an A1 row through B1');
select is(pg_temp.v(format('public.archive_booking_task_template(%L)', pg_temp.gid('btt_chairs'))), 'ERR 42501 not allowed', 'nor archive it');
select matches(pg_temp.v(pg_temp.stt('loc_b1', 'program', 'tt_b1')), '^[0-9a-f-]{36}$', 'twin: org admin B adds one at B1');
select pg_temp.act_as('anon');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'program', 'tt_a1')), 'ERR 42501 permission denied for function save_booking_task_template', 'anon cannot call it');
select pg_temp.act_as('service_role');
select is(pg_temp.v(pg_temp.stt('loc_a1', 'program', 'tt_a1')), 'ERR 42501 not signed in', 'the server key without a user is refused');

-- ===========================================================================
-- save_coverage_rule / archive_coverage_rule
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a1', 1, 'game', 'gym')), '^[0-9a-f-]{36}$', 'manager A1 adds a rule: 1 court monitor for games in the Gym');
insert into ids values ('rule_game', (select id from public.coverage_rules where position_id = pg_temp.id('pos_a1') and booking_kind = 'game'));
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a1', 3, 'game', 'gym')), 'ERR 22023 a rule like that already exists', 'the same rule twice is refused');
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a2', 1)), 'ERR 22023 unknown position', 'a position of another location is refused');
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_b1', 1)), 'ERR 22023 unknown position', 'a position of another organization is refused');
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a1', 1, null, 'space_a2')), 'ERR 22023 unknown space at this location', 'a space of another location is refused');
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a1', 0)), 'ERR 22023 the minimum is 1 to 20 people', 'a minimum of 0 is refused');
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a1', 21)), 'ERR 22023 the minimum is 1 to 20 people', 'a minimum over 20 is refused');
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a1', 1, 'party')), 'ERR 22023 choose a kind of booking', 'an unknown kind is refused');
select is(pg_temp.v(format('public.save_coverage_rule(%L::uuid, %L::uuid, 1, null, %L::uuid, %L::uuid)', pg_temp.id('loc_a1'), pg_temp.id('pos_a1'), pg_temp.id('gym'),
                           (select k.id from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'gym'))),
  'ERR 22023 choose a space or a kind of space, not both', 'a space and a kind of space together are refused');
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a1', 2, 'game', 'gym', pg_temp.gid('rule_game'))), pg_temp.gid('rule_game')::text, 'the manager raises the minimum to 2');
select is(pg_temp.v(format('public.archive_coverage_rule(%L)', pg_temp.gid('rule_game'))), '', 'and archives the rule');
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a1', 2, 'game', 'gym', pg_temp.gid('rule_game'))), 'ERR 22023 this coverage rule is archived', 'an archived rule cannot change');
select is(pg_temp.v(format('public.archive_coverage_rule(%L, false)', pg_temp.gid('rule_game'))), '', 'and restores it');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a1', 1)), 'ERR 42501 not allowed', 'staff A1 cannot add a coverage rule');
select is(pg_temp.v(format('public.archive_coverage_rule(%L)', pg_temp.gid('rule_game'))), 'ERR 42501 not allowed', 'nor archive one');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a1', 1)), 'ERR 42501 not allowed', 'org admin B cannot add one at A1');
select is(pg_temp.v(pg_temp.scr('loc_b1', 'pos_b1', 1, null, null, pg_temp.gid('rule_game'))), 'ERR 42501 not allowed', 'nor change an A1 rule through B1');
select is(pg_temp.v(format('public.archive_coverage_rule(%L)', pg_temp.gid('rule_game'))), 'ERR 42501 not allowed', 'nor archive it');
select matches(pg_temp.v(pg_temp.scr('loc_b1', 'pos_b1', 1)), '^[0-9a-f-]{36}$', 'twin: org admin B adds one at B1');
select pg_temp.act_as('anon');
select is(pg_temp.v(pg_temp.scr('loc_a1', 'pos_a1', 1)), 'ERR 42501 permission denied for function save_coverage_rule', 'anon cannot call it');

-- ===========================================================================
-- Reads (RLS): booking_task_templates by facility_schedule admin; coverage rules and alerts by facility admin or staff_schedule edit
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('booking_task_templates'), pg_temp.ocnt('booking_task_templates', format('location_id = %L', pg_temp.id('loc_a1'))),
  'the manager sees every A1 booking task');
select is(pg_temp.cnt('coverage_rules'), pg_temp.ocnt('coverage_rules', format('location_id = %L', pg_temp.id('loc_a1'))), 'and every A1 coverage rule');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('booking_task_templates') + pg_temp.cnt('coverage_rules'), 0::bigint, 'staff A1 (view) sees neither');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'staff_schedule', 'edit');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('coverage_rules'), pg_temp.ocnt('coverage_rules', format('location_id = %L', pg_temp.id('loc_a1'))),
  'staff A1 with staff_schedule edit sees the coverage rules (the scheduler fills the gaps)');
select is(pg_temp.cnt('booking_task_templates'), 0::bigint, 'but still not the booking tasks');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_staff_a1') and module_key = 'staff_schedule';
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('booking_task_templates', format('organization_id = %L', pg_temp.id('org_a')))
          + pg_temp.cnt('coverage_rules', format('organization_id = %L', pg_temp.id('org_a')))
          + pg_temp.cnt('booking_coverage_alerts', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint,
  'org admin B sees nothing of org A');
select is(pg_temp.cnt('booking_task_templates') + pg_temp.cnt('coverage_rules'), 2::bigint, 'twin: and its own B1 rows');
select pg_temp.act_as('anon');
select is(pg_temp.cnt('booking_task_templates') + pg_temp.cnt('coverage_rules') + pg_temp.cnt('booking_coverage_alerts'), -3::bigint,
  'anon has no privilege on the three tables');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('booking_task_templates') + pg_temp.cnt('coverage_rules') + pg_temp.cnt('booking_coverage_alerts'), -3::bigint,
  'nor the server key');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.affected($$update public.coverage_rules set min_staff = 5$$), -1::bigint, 'the org admin cannot update a coverage rule directly');
select is(pg_temp.affected('delete from public.booking_task_templates'), -1::bigint, 'nor delete a booking task');
select is(pg_temp.affected('delete from public.booking_coverage_alerts'), -1::bigint, 'nor delete an alert');

-- ===========================================================================
-- coverage_gaps, admin_attention, the sweep and the worker functions
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bk('gym', 'Gym game soon', 10, 12, p_kind => 'game')), '^[0-9a-f-]{36}$', 'a game in the Gym in 10 hours (rule: 2 court monitors)');
select matches(pg_temp.v(pg_temp.bk('court_a', 'Court practice soon', 12, 13)), '^[0-9a-f-]{36}$', 'and a practice on Court A right after it');
select is(pg_temp.ngaps('loc_a1'), '1', 'coverage_gaps: one gap (the game; the rule is for games only, so not the practice)');
select results_eq(format($$select booking_id, kind, position_id, required, scheduled from public.coverage_gaps(%L, %L, %L)$$,
                         pg_temp.id('loc_a1'), pg_temp.t(0), pg_temp.t(48)),
  format($$values (%L::uuid, 'game'::text, %L::uuid, 2, 0)$$, pg_temp.bid('Gym game soon'), pg_temp.id('pos_a1')),
  'it names the booking, kind, position and counts only');
select is(pg_temp.att('loc_a1'), '1', 'admin_attention: coverage_gaps_48h is 1 for the manager');
select is(pg_temp.v(format('(select count(*) from public.coverage_gaps(%L, %L, %L))', pg_temp.id('loc_a1'), pg_temp.t(0), pg_temp.t(24 * 32))),
  'ERR 22023 look at most 31 days at a time', 'coverage_gaps looks at most 31 days at a time');
select is(pg_temp.v(format('(select count(*) from public.coverage_gaps(%L, %L, %L))', pg_temp.id('loc_a1'), pg_temp.t(2), pg_temp.t(1))),
  'ERR 22023 invalid time', 'and refuses a window that ends before it starts');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.att('loc_a1') || ' ' || pg_temp.att('loc_a2'), '1 0', 'the org admin: 1 at A1, 0 at A2');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.ngaps('loc_a1'), 'ERR 42501 not allowed', 'staff A1 cannot read coverage gaps');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'staff_schedule', 'edit'),
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'tasks', 'admin');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.ngaps('loc_a1'), '1', 'with staff_schedule edit they can');
select is(pg_temp.att('loc_a1'), 'null', 'but admin_attention''s coverage count stays null (facility_schedule admin only)');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_staff_a1') and module_key in ('staff_schedule', 'tasks');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.ngaps('loc_a1'), 'ERR 42501 not allowed', 'staff A2 cannot read A1 gaps');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.ngaps('loc_a1'), 'ERR 42501 not allowed', 'org admin B cannot read A1 gaps');
select is(pg_temp.ngaps('loc_b1'), '0', 'twin: org admin B reads B1 (no gap)');
select is(pg_temp.att('loc_b1'), '0', 'and its admin_attention shows 0');
select pg_temp.act_as('anon');
select is(pg_temp.ngaps('loc_a1'), 'ERR 42501 permission denied for function coverage_gaps', 'anon cannot call coverage_gaps');

-- module switch
select pg_temp.act_as('postgres');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'facility_schedule', false);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.att('loc_a1'), 'null', 'with facility_schedule off at A1 the coverage count is null');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1');

-- the sweep
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v('public.emit_coverage_gap_events()'), 'ERR 42501 permission denied for function emit_coverage_gap_events', 'a user cannot run the sweep');
select pg_temp.act_as_service('u_manager_a1');
select matches(pg_temp.v('public.emit_coverage_gap_events()'), '^ERR 42501', 'nor the server key carrying a user''s token');
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.emit_coverage_gap_events(interval '15 days')$$), 'ERR 22023 invalid window', 'a window over 14 days is refused');
select is(pg_temp.v('public.emit_coverage_gap_events(interval ''48 hours'', 0)'), 'ERR 22023 invalid limit', 'a limit of 0 is refused');
select is(public.emit_coverage_gap_events(interval '5 hours'), 0, 'a 5-hour window does not reach the game in 10 hours');
select is(public.emit_coverage_gap_events(), 1, 'the default 48 hours does: one event');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('outbox_events', format($$type = 'booking.coverage_gap' and entity_id = %L and payload->>'position_id' = %L
                                                and (payload->>'required')::int = 2 and (payload->>'scheduled')::int = 0
                                                and not payload ? 'title' and not payload ? 'contact_name'$$,
                                              pg_temp.bid('Gym game soon'), pg_temp.id('pos_a1'))),
  1::bigint, 'its payload has the ids and counts, no title or contact');
-- the per-location hourly cap: 30
select pg_temp.act_as('postgres');
update private.rate_limit_counters set hits = 30 where bucket like '%coverage_gap%' and window_end > now();
select is((select count(*) from private.rate_limit_counters where bucket like '%coverage_gap%' and window_end > now() and hits = 30), 1::bigint,
  'the A1 coverage counter (one per location) is set to the cap of 30');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bk('court_b', 'Court B game soon', 14, 15, p_kind => 'game')), '^[0-9a-f-]{36}$', 'a game on Court B (child of the Gym): another gap');
select pg_temp.act_as('service_role');
select is(public.emit_coverage_gap_events(), 0, 'over the hourly cap of the location the sweep holds it back');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('booking_coverage_alerts', format('booking_id = %L', pg_temp.bid('Court B game soon'))), 0::bigint,
  'and records no alert, so a later run announces it');
select pg_temp.reset_limits();
select pg_temp.act_as('service_role');
select is(public.emit_coverage_gap_events(), 1, 'the next window: announced');

-- worker_coverage_gap_recipients / worker_booking_for_event
select is((select string_agg(r.reason, ',' order by r.reason) from public.worker_coverage_gap_recipients(pg_temp.ev_of('booking.coverage_gap', pg_temp.bid('Gym game soon'))) r
           where r.person_id = pg_temp.id('p_manager_a1')), 'scheduler', 'the manager is told once, as a scheduler');
select ok((select bool_and(r.person_id not in (pg_temp.id('p_staff_a1'), pg_temp.id('p_staff_a2'), pg_temp.id('p_orgadmin_b'), pg_temp.id('p_staff_b1')))
           from public.worker_coverage_gap_recipients(pg_temp.ev_of('booking.coverage_gap', pg_temp.bid('Gym game soon'))) r),
  'staff, A2 staff and org B are never told');
select is((select count(*) from public.worker_coverage_gap_recipients(pg_temp.ev_of('booking.confirmed', pg_temp.bid('Gym game soon')))), 0::bigint,
  'another event type tells nobody');
select results_eq(format($$select booking_id, location_name, space_name, title, kind, status from public.worker_booking_for_event(%L)$$,
                         pg_temp.ev_of('booking.confirmed', pg_temp.bid('Gym game soon'))),
  format($$values (%L::uuid, 'A1 Arena'::text, 'Gym'::text, 'Gym game soon'::text, 'game'::text, 'confirmed'::text)$$, pg_temp.bid('Gym game soon')),
  'worker_booking_for_event gives the booking with its place names');
select is((select count(*) from public.worker_booking_for_event(pg_temp.id('no_such_event'))), 0::bigint, 'an unknown event gives nothing');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('(select count(*) from public.worker_booking_for_event(%L))', pg_temp.ev_of('booking.confirmed', pg_temp.bid('Gym game soon')))),
  'ERR 42501 permission denied for function worker_booking_for_event', 'a user cannot call worker_booking_for_event');
select is(pg_temp.v(format('(select count(*) from public.worker_coverage_gap_recipients(%L))', pg_temp.ev_of('booking.coverage_gap', pg_temp.bid('Gym game soon')))),
  'ERR 42501 permission denied for function worker_coverage_gap_recipients', 'nor worker_coverage_gap_recipients');
select is(pg_temp.v(format('public.create_booking_tasks(%L)', pg_temp.ev_of('booking.confirmed', pg_temp.bid('Gym game soon')))),
  'ERR 42501 permission denied for function create_booking_tasks', 'nor create_booking_tasks');
select is(pg_temp.v(format('public.move_booking_tasks(%L)', pg_temp.ev_of('booking.confirmed', pg_temp.bid('Gym game soon')))),
  'ERR 42501 permission denied for function move_booking_tasks', 'nor move_booking_tasks');
select is(pg_temp.v(format('public.cancel_booking_tasks(%L)', pg_temp.ev_of('booking.confirmed', pg_temp.bid('Gym game soon')))),
  'ERR 42501 permission denied for function cancel_booking_tasks', 'nor cancel_booking_tasks');
select pg_temp.act_as_service('u_manager_a1');
select matches(pg_temp.v(format('public.create_booking_tasks(%L)', pg_temp.ev_of('booking.confirmed', pg_temp.bid('Gym game soon')))), '^ERR 42501',
  'the server key carrying a user''s token is refused by create_booking_tasks');
select matches(pg_temp.v(format('(select count(*) from public.worker_booking_for_event(%L))', pg_temp.ev_of('booking.confirmed', pg_temp.bid('Gym game soon')))), '^ERR 42501',
  'and by worker_booking_for_event');
select pg_temp.act_as('anon');
select is(pg_temp.v(format('public.cancel_booking_tasks(%L)', pg_temp.id('x'))), 'ERR 42501 permission denied for function cancel_booking_tasks', 'anon cannot call them');

-- booking tasks of the game (two A1 tasks for games: tt_a1 from earlier, archived row excluded)
select pg_temp.act_as('service_role');
select is(public.create_booking_tasks(pg_temp.ev_of('booking.confirmed', pg_temp.bid('Gym game soon'))), 1, 'the game gets its one game task');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('tasks', format($$source_event_id = %L and task_template_id = %L and organization_id = %L and location_id = %L$$,
                                       pg_temp.ev_of('booking.confirmed', pg_temp.bid('Gym game soon')), pg_temp.id('tt_a1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'))),
  1::bigint, 'in the booking''s organization and location');

-- ===========================================================================
-- Spaces: restoring an archived child that clashes with the parent's bookings
-- ===========================================================================
-- Since 20261211000200 (M1) a space with future bookings cannot be archived (470 tests that); this
-- section stands for a space archived before that migration, so the trigger is off for the archive.
select pg_temp.act_as('postgres');
alter table public.spaces disable trigger spaces_booking_archive;
update public.spaces set archived_at = now() where id = pg_temp.id('court_b');
alter table public.spaces enable trigger spaces_booking_archive;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.ocnt('booking_space_holds', format('space_id = %L and active', pg_temp.id('court_b'))), 2::bigint,
  'Court B (now archived) keeps its holds (its own game, and the Gym game''s)');
select matches(pg_temp.v(pg_temp.bk('gym', 'Gym while B archived', 14, 15)), '^[0-9a-f-]{36}$',
  'with Court B archived the Gym can be booked at the time of Court B''s game');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(format('public.archive_booking_task_template(%L)', pg_temp.id('none'))), 'ERR 42501 not allowed', 'an unknown booking task id is refused');
select is(pg_temp.try(format('update public.spaces set archived_at = null where id = %L', pg_temp.id('court_b'))), '23P01',
  'restoring Court B is refused (23P01): its game clashes with the Gym booking');
select is(pg_temp.v(format('(select archived_at is not null from public.spaces where id = %L)', pg_temp.id('court_b'))), 'true', 'Court B stays archived');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.cancel_booking(%L)', pg_temp.bid('Gym while B archived'))), '', 'the Gym booking is cancelled');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try(format('update public.spaces set archived_at = null where id = %L', pg_temp.id('court_b'))), 'ok', 'now Court B can be restored');
select is(pg_temp.ocnt('booking_space_holds', format('space_id = %L and active', pg_temp.id('court_b'))), 2::bigint,
  'and it holds its own game and the Gym''s future game');

select * from finish();
rollback;
