-- Slice 7e (20261222000500_report_emails): who gets which period (only differences from the default are stored; the
-- default is the location's reports admins), the settings RPCs and their checks, the daily sweep (weeks on the
-- organization's first weekday, months on the 1st, quarters, the year, the 2-day catch-up, reports switched off, a
-- location created after the period; running it twice sends nothing twice), and the handler's service-only worker
-- functions (place, recipients, counts-only summary, one notification per recipient by app and email, never twice).
-- Independent of supabase/seed.sql: every assertion reads the fixture locations only.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(73);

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

-- Helpers (this file only).
create function pg_temp.f(p_sql text) returns text language plpgsql as $$
declare r text;
begin
  execute p_sql into r;
  return coalesce(r, 'null');
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.f(text) to public;
-- fx: the fixture locations (every assertion about runs and events reads these only, so a seeded database changes nothing).
create function pg_temp.fx() returns uuid[] language sql immutable as $$
  select array[pg_temp.id('loc_a1'), pg_temp.id('loc_a2'), pg_temp.id('loc_b1')] $$;
grant execute on function pg_temp.fx() to public;
create function pg_temp.runs(p_where text default 'true') returns bigint language plpgsql security definer set search_path = '' as $$
declare n bigint;
begin
  execute 'select count(*) from public.period_report_runs r where r.location_id = any (pg_temp.fx()) and ' || p_where into n;
  return n;
end $$;
create function pg_temp.events() returns bigint language sql stable security definer set search_path = '' as $$
  select count(*) from public.outbox_events e where e.type = 'period_report.due' and e.location_id = any (pg_temp.fx()) $$;
create function pg_temp.sweep(p_now timestamptz) returns integer language sql security definer set search_path = '' as $$
  select private.emit_period_reports_due(p_now, 5000) $$;
create function pg_temp.ev(p_loc text, p_period text, p_start date) returns uuid language sql stable security definer set search_path = '' as $$
  select r.event_id from public.period_report_runs r where r.location_id = pg_temp.id(p_loc) and r.period = p_period and r.start_date = p_start $$;
grant execute on function pg_temp.runs(text), pg_temp.events(), pg_temp.sweep(timestamptz), pg_temp.ev(text, text, date) to public;

-- The fixture locations exist since Jan 1, 2026, except B1 (since Dec 10, 2026); org A's week starts on Monday, org B's on Sunday.
set session_replication_role = replica;
update public.locations set created_at = timestamptz '2026-01-01 00:00+00' where id in (pg_temp.id('loc_a1'), pg_temp.id('loc_a2'));
update public.locations set created_at = timestamptz '2026-12-10 12:00+00' where id = pg_temp.id('loc_b1');
set session_replication_role = origin;
update public.organization_settings set week_starts_on = 1 where organization_id = pg_temp.id('org_a');
update public.organization_settings set week_starts_on = 0 where organization_id = pg_temp.id('org_b');

-- ===========================================================================
-- Settings: only differences from the default are stored
-- ===========================================================================
-- Default recipients at A1: the reports admins (org admin A, location admin A1). Manager A1 and staff A1 have reports view.
select pg_temp.act_as('u_orgadmin_a');
select is((select string_agg(name || ':' || is_default_recipient || week || month || quarter || year, ', ' order by name)
           from public.period_report_people(pg_temp.id('loc_a1'))),
  'Lou LocAdminA1:truetruetruetruetrue, Mia ManagerA1:falsefalsefalsefalsefalse, Olive OrgAdminA:truetruetruetruetrue, Sam StaffA1:falsefalsefalsefalsefalse',
  'period_report_people: the people with reports view at A1, the admins getting every period by default (no staff A2, no disabled account)');
select is(pg_temp.f($$select public.set_period_report_recipient(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), 'month', true)$$), '',
  'a reports admin turns the monthly email on for manager A1');
select is((select enabled::text from public.period_report_recipients where person_id = pg_temp.id('p_manager_a1') and period = 'month'), 'true',
  'that difference is stored');
select is(pg_temp.f($$select public.set_period_report_recipient(pg_temp.id('loc_a1'), pg_temp.id('p_orgadmin_a'), 'month', false)$$), '',
  'the org admin turns their own monthly email off');
select is((select enabled::text from public.period_report_recipients where person_id = pg_temp.id('p_orgadmin_a') and period = 'month'), 'false',
  'turning a default recipient off is stored as enabled = false');
select is(pg_temp.f($$select public.set_period_report_recipient(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), 'week', true)$$), '', 'manager A1 weekly on');
select is(pg_temp.f($$select public.set_period_report_recipient(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), 'week', false)$$), '', '... and off again');
select is((select count(*) from public.period_report_recipients where person_id = pg_temp.id('p_manager_a1') and period = 'week'), 0::bigint,
  'back to the default: the row is removed');
select is((select string_agg(name || ':' || month, ', ' order by name) from public.period_report_people(pg_temp.id('loc_a1'))),
  'Lou LocAdminA1:true, Mia ManagerA1:true, Olive OrgAdminA:false, Sam StaffA1:false', 'period_report_people shows the settings in force');
select is(pg_temp.f($$select public.set_period_report_recipient(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a2'), 'month', true)$$),
  '22023 this person cannot see reports at this location', 'someone without reports view at the location cannot be turned on');
select is(pg_temp.f($$select public.set_period_report_recipient(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), 'fortnight', true)$$),
  '22023 pick week, month, quarter or year', 'an unknown period is refused');
select is(pg_temp.f($$select public.set_period_report_recipient(pg_temp.id('loc_a1'), pg_temp.id('p_staff_b1'), 'month', true)$$),
  '42501 not allowed', 'a person of another organization is refused');
select is(pg_temp.try($$insert into public.period_report_recipients (organization_id, location_id, person_id, period, enabled)
                        values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), 'year', true)$$), '42501',
  'no direct insert, even for an admin');
select is(pg_temp.affected($$update public.period_report_recipients set enabled = true where location_id = pg_temp.id('loc_a1')$$), -1::bigint,
  'no direct update');
select is(pg_temp.affected($$delete from public.period_report_recipients where location_id = pg_temp.id('loc_a1')$$), -1::bigint, 'no direct delete');

select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f($$select public.set_period_report_recipient(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), 'year', true)$$),
  '42501 not allowed', 'reports view is not enough to change the settings');
select is(pg_temp.f($$select count(*) from public.period_report_people(pg_temp.id('loc_a1'))$$), '42501 not allowed',
  '... or to list them');
select is(pg_temp.cnt('period_report_recipients'), 1::bigint, 'manager A1 reads only their own setting');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('period_report_recipients'), 0::bigint, 'staff A1 reads no one else''s settings');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.f($$select public.set_period_report_recipient(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), 'year', true)$$),
  '42501 not allowed', 'other organization: org admin B cannot change A1''s settings');
select is(pg_temp.cnt('period_report_recipients', 'location_id = ' || quote_literal(pg_temp.id('loc_a1'))), 0::bigint,
  'other organization: org admin B reads none of A1''s settings');
select pg_temp.act_as('postgres');
select cmp_ok((select count(public.consume_rate_limit('write.report_email_config', pg_temp.id('u_locadmin_a1')::text, 120, 600))
               from generate_series(1, 120)), '>', 0::bigint, 'spend the settings limit of location admin A1');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f($$select public.set_period_report_recipient(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), 'year', true)$$),
  'PT429 slow down', 'the settings have a write limit (120 per 10 minutes)');

-- ===========================================================================
-- The sweep: due days, catch-up, idempotency
-- ===========================================================================
select pg_temp.act_as('postgres');
-- Monday Dec 21, 2026, noon in New York: org A's week (Monday start) Dec 14-20 is due today; org B's (Sunday start)
-- Dec 13-19 was due yesterday (inside the 2-day catch-up). Nothing else is due.
select cmp_ok(pg_temp.sweep('2026-12-21 17:00+00'), '>=', 3, 'the sweep emits the due weeks');
select is(pg_temp.runs(), 3::bigint, 'one run per fixture location');
select is(pg_temp.runs($$r.location_id = pg_temp.id('loc_a1') and r.period = 'week' and r.start_date = '2026-12-14' and r.end_date = '2026-12-20'$$), 1::bigint,
  'A1: the week starting on the organization''s first weekday (Monday Dec 14 to Sunday Dec 20)');
select is(pg_temp.runs($$r.location_id = pg_temp.id('loc_b1') and r.period = 'week' and r.start_date = '2026-12-13' and r.end_date = '2026-12-19'$$), 1::bigint,
  'B1: org B''s week starts on Sunday (Dec 13 to Dec 19), sent the next day within the catch-up window');
select is(pg_temp.events(), 3::bigint, 'one period_report.due event per run');
select is((select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k
           where e.id = pg_temp.ev('loc_a1', 'week', '2026-12-14')),
  'end_date,location_id,period,run_id,start_date', 'the event carries ids, the period and the dates only');
select is((select e.payload ->> 'start_date' || '/' || (e.payload ->> 'end_date') || '/' || (e.payload ->> 'period') || '/' || e.entity_table
           from public.outbox_events e where e.id = pg_temp.ev('loc_a1', 'week', '2026-12-14')),
  '2026-12-14/2026-12-20/week/period_report_runs', 'the event names the run and its dates');
select is(pg_temp.sweep('2026-12-21 17:00+00') - pg_temp.sweep('2026-12-21 17:00+00'), 0, 'running it again emits nothing');
select is(pg_temp.runs() || '/' || pg_temp.events(), '3/3', 'still one run and one event each');
select pg_temp.sweep('2026-12-22 17:00+00');
select pg_temp.sweep('2026-12-23 17:00+00');
select is(pg_temp.runs() || '/' || pg_temp.events(), '3/3', 'the catch-up days do not send the same week again');

-- Months: due on the 1st with a 2-day catch-up. Dec 4 is too late for November; Dec 3 is not.
select pg_temp.sweep('2026-12-04 17:00+00');
select is(pg_temp.runs($$r.period = 'month'$$), 0::bigint, 'three days late: November is no longer sent');
select pg_temp.sweep('2026-12-03 17:00+00');
select is(pg_temp.runs($$r.period = 'month' and r.start_date = '2026-11-01' and r.end_date = '2026-11-30'$$), 2::bigint,
  'two days late: November is sent for A1 and A2, not for B1 (created after November ended)');
-- Jan 1, 2027: the month of December, the fourth quarter and the year 2026 are all due.
select pg_temp.sweep('2027-01-01 17:00+00');
select is(pg_temp.runs($$r.location_id = pg_temp.id('loc_a1') and r.start_date >= '2026-01-01' and r.period <> 'week'$$), 4::bigint,
  'A1 on Jan 1: November, December, Q4 and the year');
select is(pg_temp.runs($$r.location_id = pg_temp.id('loc_a1') and r.period = 'quarter' and r.start_date = '2026-10-01' and r.end_date = '2026-12-31'$$),
  1::bigint, 'the quarter is Oct 1 to Dec 31');
select is(pg_temp.runs($$r.location_id = pg_temp.id('loc_a1') and r.period = 'year' and r.start_date = '2026-01-01' and r.end_date = '2026-12-31'$$),
  1::bigint, 'the year is Jan 1 to Dec 31');
select is(pg_temp.runs($$r.location_id = pg_temp.id('loc_b1') and r.period in ('month', 'quarter', 'year')$$), 3::bigint,
  'B1 on Jan 1: December, Q4 and the year (it existed for part of each)');
select is(pg_temp.runs($$r.period = 'quarter' and r.start_date = '2026-07-01'$$), 0::bigint, 'no quarter is due on a day that does not start one');
-- Reports switched off at A2: nothing is due there.
insert into public.location_modules (organization_id, location_id, module_key, enabled)
values (pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'reports', false);
select pg_temp.sweep('2027-02-01 17:00+00');
select is(pg_temp.runs($$r.location_id = pg_temp.id('loc_a2') and r.start_date = '2027-01-01'$$), 0::bigint, 'reports off at A2: no email is due there');
select is(pg_temp.runs($$r.location_id = pg_temp.id('loc_a1') and r.start_date = '2027-01-01' and r.period = 'month'$$), 1::bigint, 'twin: A1 gets January');
select is((select count(*) from public.period_report_runs r join public.outbox_events e on e.id = r.event_id
           where r.location_id = any (pg_temp.fx())), pg_temp.events(), 'every run has its one event, and every event its run');

-- ===========================================================================
-- The handler's worker functions: place, recipients, summary, send (once)
-- ===========================================================================
-- November data at A1: two headcounts and a checklist run done on time.
set session_replication_role = replica;
insert into public.headcounts (organization_id, location_id, space_id, counted_at, count, entered_by_person_id, note, client_submission_id, created_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), v.at, v.n, pg_temp.id('p_staff_a1'), 'SECRET-NOTE', gen_random_uuid(), v.at
from (values (timestamptz '2026-11-05 10:00-05', 12), (timestamptz '2026-11-06 10:00-05', 40)) v (at, n);
set session_replication_role = origin;

select pg_temp.act_as('service_role');
select is((select location_name || '/' || location_timezone || '/' || period || '/' || start_date || '/' || end_date || '/' || coalesce(sent_at::text, 'unsent')
           from public.worker_period_report_for_event(pg_temp.ev('loc_a1', 'month', '2026-11-01'))),
  'A1 Arena/America/New_York/month/2026-11-01/2026-11-30/unsent', 'worker_period_report_for_event: the place, period and dates');
select is((select string_agg(person_id::text, ',' order by person_id) from public.worker_period_report_recipients(pg_temp.ev('loc_a1', 'month', '2026-11-01'))),
  (select string_agg(x::text, ',' order by x) from unnest(array[pg_temp.id('p_locadmin_a1'), pg_temp.id('p_manager_a1')]) x),
  'recipients: the default admins less the one who turned it off, plus the one turned on');
select is((select string_agg(person_id::text, ',' order by person_id) from public.worker_period_report_recipients(pg_temp.ev('loc_a1', 'week', '2026-12-14'))),
  (select string_agg(x::text, ',' order by x) from unnest(array[pg_temp.id('p_orgadmin_a'), pg_temp.id('p_locadmin_a1')]) x),
  'recipients of the week: the default admins only');
select is((select array_length(modules, 1) from public.worker_period_report_recipients(pg_temp.ev('loc_a1', 'month', '2026-11-01'))
           where person_id = pg_temp.id('p_locadmin_a1')), 9, 'an admin may see all nine reports');
select is((select summary -> 'headcounts' from (select public.worker_period_report_summary(pg_temp.ev('loc_a1', 'month', '2026-11-01')) as summary) s),
  '{"peak": 40, "total": 2, "over_capacity": 0}'::jsonb, 'the summary counts the month at A1');
select is((select count(*) from jsonb_object_keys(public.worker_period_report_summary(pg_temp.ev('loc_a1', 'month', '2026-11-01')))), 9::bigint,
  'the summary has one entry per report whose module is on');
select is(public.worker_period_report_summary(pg_temp.ev('loc_a1', 'month', '2026-11-01'))::text like '%SECRET%', false, 'the summary carries no free text');
select is(public.worker_period_report_summary(pg_temp.ev('loc_a1', 'month', '2026-11-01')) -> 'time_clock' ? 'people', false, 'the summary names nobody');

select is(public.worker_send_period_report(pg_temp.ev('loc_a1', 'month', '2026-11-01'),
            array[pg_temp.id('p_locadmin_a1'), pg_temp.id('p_manager_a1'), pg_temp.id('p_staff_a2'), pg_temp.id('p_staff_b1')],
            'Monthly report for A1 Arena: November 2026', 'At a glance' || chr(10) || '- Headcounts: 2 counts, peak 40', '/app/reports'),
  2, 'send: one notification per recipient; anyone who is not one is skipped');
select pg_temp.act_as('postgres');
select is((select count(*) from public.notifications n where n.source_event_id = pg_temp.ev('loc_a1', 'month', '2026-11-01') and n.kind = 'period_report'),
  2::bigint, 'two notifications');
select is((select string_agg(d.channel || ':' || d.status, ',' order by d.channel) from public.notification_deliveries d
           join public.notifications n on n.id = d.notification_id
           where n.source_event_id = pg_temp.ev('loc_a1', 'month', '2026-11-01') and n.person_id = pg_temp.id('p_manager_a1')),
  'email:pending,in_app:sent,push:skipped', 'each goes in the app and by email, never by push');
select is((select recipient_count || '/' || (sent_at is not null) from public.period_report_runs where event_id = pg_temp.ev('loc_a1', 'month', '2026-11-01')),
  '2/true', 'the run records how many got it and when');
create temp table first_sent as select sent_at from public.period_report_runs where event_id = pg_temp.ev('loc_a1', 'month', '2026-11-01');
select pg_temp.act_as('service_role');
select is(public.worker_send_period_report(pg_temp.ev('loc_a1', 'month', '2026-11-01'),
            array[pg_temp.id('p_locadmin_a1'), pg_temp.id('p_manager_a1')],
            'Monthly report for A1 Arena: November 2026', 'At a glance', '/app/reports'),
  2, 'send again (a retried handler): the same two people');
select pg_temp.act_as('postgres');
select is((select count(*) from public.notifications n where n.source_event_id = pg_temp.ev('loc_a1', 'month', '2026-11-01')), 2::bigint,
  'nothing is sent twice: still two notifications');
select is((select count(*) from public.notification_deliveries d join public.notifications n on n.id = d.notification_id
           where n.source_event_id = pg_temp.ev('loc_a1', 'month', '2026-11-01')), 6::bigint, '... and six deliveries');
select is((select r.sent_at = f.sent_at from public.period_report_runs r, first_sent f where r.event_id = pg_temp.ev('loc_a1', 'month', '2026-11-01')),
  true, 'the first send time is kept');
select pg_temp.act_as('service_role');
select is(public.worker_send_period_report(pg_temp.ev('loc_a1', 'week', '2026-12-14'), array[]::uuid[], 'Weekly report', null, '/app/reports'), 0,
  'a run with nobody to tell records zero');
select pg_temp.act_as('postgres');
select is((select recipient_count from public.period_report_runs r where r.event_id = pg_temp.ev('loc_a1', 'week', '2026-12-14')), 0,
  '... as recipient_count 0');
select pg_temp.act_as('service_role');
select is(pg_temp.try($$select count(*) from public.period_report_runs$$), '42501', 'service_role reads no run table directly (worker functions only)');
select is(pg_temp.f($$select public.worker_send_period_report(gen_random_uuid(), array[]::uuid[], 'x', null, '/app/reports')$$),
  '22023 no such report run', 'an unknown event is refused');
select is((select count(*) from public.worker_period_report_for_event(gen_random_uuid())), 0::bigint, 'an unknown event has no place');

-- Service only
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try($$select public.emit_period_report_events(10)$$), '42501', 'a signed-in admin cannot run the sweep');
select is(pg_temp.try($$select public.worker_period_report_summary(pg_temp.ev('loc_a1', 'month', '2026-11-01'))$$), '42501',
  'a signed-in admin cannot read the summary');
select is(pg_temp.try($$select public.worker_send_period_report(pg_temp.ev('loc_a1', 'month', '2026-11-01'), array[]::uuid[], 'x', null, null)$$), '42501',
  'a signed-in admin cannot send');
select pg_temp.act_as_service('u_orgadmin_a');
select is(pg_temp.try($$select count(*) from public.worker_period_report_recipients(pg_temp.ev('loc_a1', 'month', '2026-11-01'))$$), '42501',
  'service_role carrying a user JWT is refused');
select pg_temp.act_as('service_role');
select isnt(pg_temp.try($$select public.emit_period_report_events(1)$$), '42501', 'twin: the server key runs the sweep');

-- Runs: reports admins at the location only.
select pg_temp.act_as('u_orgadmin_a');
select cmp_ok(pg_temp.cnt('period_report_runs', 'location_id = ' || quote_literal(pg_temp.id('loc_a1'))), '>', 0::bigint, 'a reports admin reads the runs');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('period_report_runs'), 0::bigint, 'reports view does not read the runs');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('period_report_runs', 'location_id = ' || quote_literal(pg_temp.id('loc_a1'))), 0::bigint, 'other organization: no runs of A1');
select is(pg_temp.try($$insert into public.period_report_runs (organization_id, location_id, period, start_date, end_date)
                        values (pg_temp.id('org_b'), pg_temp.id('loc_b1'), 'week', '2031-01-05', '2031-01-11')$$), '42501',
  'no direct insert of a run');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
