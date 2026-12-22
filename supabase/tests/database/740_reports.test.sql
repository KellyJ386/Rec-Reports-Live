-- Slice 7d (20261222000400_reports): the report RPCs (counts per day, type, space, category; a month of fixture data at
-- A1 reports correctly, rows just outside the month left out), who may read them (reports view AND view on the source
-- module, the module switches, other organizations, anon), the range limits (400 days for reports, 366 for exports),
-- and report_export (the levels per report, accidents for accidents admins only, no free text or injury details, the
-- 2,000-row cut, one audit view row per export, the report_export write limit).
-- Independent of supabase/seed.sql: every assertion reads the fixture locations only.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(71);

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
-- f: the value of a scalar statement as text ('null' for NULL), or 'SQLSTATE message' when it fails.
create function pg_temp.f(p_sql text) returns text language plpgsql as $$
declare r text;
begin
  execute p_sql into r;
  return coalesce(r, 'null');
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.f(text) to public;
-- r: a report of A1 for November 2026 (the fixture month), as jsonb, as the current role.
create function pg_temp.r(p_fn text, p_loc text default 'loc_a1', p_from date default '2026-11-01', p_to date default '2026-11-30')
returns jsonb language plpgsql as $$
declare v jsonb;
begin
  execute format('select public.%I(%L, %L, %L)', p_fn, pg_temp.id(p_loc), p_from, p_to) into v;
  return v;
end $$;
grant execute on function pg_temp.r(text, text, date, date) to public;
-- x: an export of A1 as the current role.
create function pg_temp.x(p_report text, p_from date default '2026-11-01', p_to date default '2026-11-30', p_format text default 'csv')
returns jsonb language sql as $$
  select public.report_export(pg_temp.id('loc_a1'), p_report, p_from, p_to, p_format) $$;
grant execute on function pg_temp.x(text, date, date, text) to public;
create function pg_temp.fill(p_action text, p_user text) returns bigint language sql as $$
  select count(public.consume_rate_limit('write.' || p_action, pg_temp.id(p_user)::text, w.max_hits, w.window_seconds))
  from private.write_limits() w cross join generate_series(1, w.max_hits) where w.action = p_action $$;
create function pg_temp.lk(p_kind text, p_key text) returns uuid language sql stable security definer set search_path = '' as $$
  select k.id from public.incident_lookups k where k.organization_id = pg_temp.id('org_a') and k.kind = p_kind and k.key = p_key $$;
grant execute on function pg_temp.lk(text, text) to public;
-- export audit rows of A1 (owner's rights)
create function pg_temp.export_audits(p_report text) returns bigint language sql stable security definer set search_path = '' as $$
  select count(*) from public.audit_log a where a.action = 'view' and a.row_id = pg_temp.id('loc_a1')::text
    and a.new_row ->> 'report' = p_report and a.new_row ? 'exported' $$;
grant execute on function pg_temp.export_audits(text) to public;

-- ===========================================================================
-- A month of fixture data at A1 (America/New_York), November 2026, written with the owner's rights and the
-- triggers off (the timestamps triggers would stamp created_at with now()). Each table also gets rows just
-- outside the month (Oct 31 23:30 and Dec 1 00:10 local), which no November report may count.
-- ===========================================================================
set session_replication_role = replica;
insert into public.form_templates (id, organization_id, location_id, kind, name) values
  (pg_temp.id('rft'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Opening check');
insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at) values
  (pg_temp.id('rfv'), pg_temp.id('org_a'), pg_temp.id('rft'), 1,
   '[{"key":"deck_clear","label":"Deck clear","type":"pass_fail"}]'::jsonb, 'published', now());
insert into public.checklist_assignments (id, organization_id, location_id, template_id, days_of_week, due_time, window_minutes) values
  (pg_temp.id('rca'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rft'), '{1,2,3,4,5,6,7}', time '09:00', 60);
-- Nov 1-20 done on time, 21-25 done late, 26-30 missed (due 09:00 local).
insert into public.checklist_runs (organization_id, location_id, assignment_id, template_version_id, due_at, opens_at, status,
                                   answers, completed_by_person_id, completed_at, missed_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rca'), pg_temp.id('rfv'), d.due, d.due - interval '60 minutes',
       case when d.n <= 25 then 'completed' else 'missed' end,
       case when d.n <= 25 then '{"deck_clear":"pass"}'::jsonb end,
       case when d.n <= 25 then pg_temp.id('p_staff_a1') end,
       case when d.n <= 20 then d.due - interval '10 minutes' when d.n <= 25 then d.due + interval '20 minutes' end,
       case when d.n > 25 then d.due + interval '61 minutes' end
from (select n, (('2026-11-' || lpad(n::text, 2, '0') || ' 09:00')::timestamp at time zone 'America/New_York') as due
      from generate_series(1, 30) n) d;
-- Outside the month: due Oct 31 23:30 and Dec 1 00:10 local (missed).
insert into public.checklist_runs (organization_id, location_id, assignment_id, template_version_id, due_at, opens_at, status, missed_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rca'), pg_temp.id('rfv'), v.due, v.due - interval '60 minutes', 'missed', v.due + interval '61 minutes'
from (values (timestamptz '2026-10-31 23:30-04'), (timestamptz '2026-12-01 00:10-05')) v (due);
-- Two filled in on the spot on Nov 15.
insert into public.checklist_runs (organization_id, location_id, template_version_id, status, answers, completed_by_person_id, completed_at,
                                   client_submission_id, failed_keys)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rfv'), 'completed', '{"deck_clear":"fail"}'::jsonb, pg_temp.id('p_staff_a1'),
       timestamptz '2026-11-15 14:00-05' + make_interval(mins => n), gen_random_uuid(), '{deck_clear}'
from generate_series(1, 2) n;

-- Incidents: 3 in November (2 slips, 1 theft), 1 on Dec 1; one accident in November with injury details.
insert into public.incidents (id, organization_id, location_id, kind, space_id, occurred_at, reported_by_person_id, incident_type_id,
                              severity_id, summary, client_submission_id, created_at)
select pg_temp.id('rinc_' || v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incident', pg_temp.id('space_a1'), v.at,
       pg_temp.id('p_staff_a1'), (select k.id from public.incident_lookups k where k.organization_id = pg_temp.id('org_a') and k.kind = 'incident_type' order by k.sort_order, k.key limit 1 offset v.t),
       (select k.id from public.incident_lookups k where k.organization_id = pg_temp.id('org_a') and k.kind = 'severity' order by k.sort_order, k.key limit 1),
       'SECRET-SUMMARY incident ' || v.k, gen_random_uuid(), v.at
from (values ('1', timestamptz '2026-11-02 10:00-05', 0), ('2', timestamptz '2026-11-02 11:00-05', 0),
             ('3', timestamptz '2026-11-20 16:00-05', 1), ('4', timestamptz '2026-12-01 00:10-05', 0)) v (k, at, t);
insert into public.incidents (id, organization_id, location_id, kind, space_id, occurred_at, reported_by_person_id, summary,
                              client_submission_id, created_at)
values (pg_temp.id('racc'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'accident', pg_temp.id('space_a1'), timestamptz '2026-11-09 12:00-05',
        pg_temp.id('p_staff_a1'), 'SECRET-SUMMARY accident', gen_random_uuid(), timestamptz '2026-11-09 12:30-05');
insert into public.incident_sensitive_details (organization_id, location_id, incident_id, injured_name, injured_age, is_minor,
                                               body_parts, injury_types, treatment_level, description)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('racc'), 'SECRET-INJURED Person', 40, false,
        '{knee_left}', '{bruise}', 'first_aid', 'SECRET-INJURY bruised knee');

-- Daily log: 10 entries in November (2 handoffs, 1 correction), 1 on Dec 1.
insert into public.daily_log_entries (id, organization_id, location_id, business_date, author_person_id, category_id, body, is_handoff,
                                      client_submission_id, created_at)
select gen_random_uuid(), pg_temp.id('org_a'), pg_temp.id('loc_a1'), date '2026-11-01' + n - 1, pg_temp.id('p_staff_a1'),
       (select c.id from public.daily_log_categories c where c.organization_id = pg_temp.id('org_a') order by c.sort_order, c.key limit 1),
       'SECRET-BODY entry ' || n, n in (3, 7), gen_random_uuid(), (date '2026-11-01' + n - 1)::timestamp at time zone 'America/New_York' + interval '12 hours'
from generate_series(1, 10) n;
insert into public.daily_log_entries (organization_id, location_id, business_date, author_person_id, category_id, body,
                                      client_submission_id, created_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), date '2026-12-01', pg_temp.id('p_staff_a1'),
       (select c.id from public.daily_log_categories c where c.organization_id = pg_temp.id('org_a') order by c.sort_order, c.key limit 1),
       'SECRET-BODY december', gen_random_uuid(), timestamptz '2026-12-01 12:00-05';

-- Headcounts at the main pool: 10, 20, 30 on Nov 5 and 30 over a capacity of 25 on Nov 6; one on Dec 1.
insert into public.headcounts (organization_id, location_id, space_id, counted_at, count, capacity, over_capacity, entered_by_person_id,
                               note, client_submission_id, created_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), v.at, v.n, v.cap, v.cap is not null and v.n > v.cap,
       pg_temp.id('p_staff_a1'), 'SECRET-NOTE', gen_random_uuid(), v.at
from (values (timestamptz '2026-11-05 10:00-05', 10, null::integer), (timestamptz '2026-11-05 12:00-05', 20, null),
             (timestamptz '2026-11-05 14:00-05', 30, null), (timestamptz '2026-11-06 14:00-05', 30, 25),
             (timestamptz '2026-12-01 00:10-05', 99, null)) v (at, n, cap);

-- Tasks due in November: 2 done on time, 1 done late, 1 still open (overdue now), 1 cancelled (left out).
insert into public.tasks (organization_id, location_id, title, instructions, status, due_at, completed_at, cancelled_at, created_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Task ' || v.k, 'SECRET-INSTRUCTIONS', v.st, v.due,
       case when v.st = 'done' then v.done end, case when v.st = 'cancelled' then v.due end, v.due - interval '1 day'
from (values ('1', 'done', timestamptz '2026-11-03 12:00-05', timestamptz '2026-11-03 11:00-05'),
             ('2', 'done', timestamptz '2026-11-04 12:00-05', timestamptz '2026-11-04 11:59-05'),
             ('3', 'done', timestamptz '2026-11-05 12:00-05', timestamptz '2026-11-05 13:00-05'),
             ('4', 'open', timestamptz '2026-11-10 12:00-05', null),
             ('5', 'cancelled', timestamptz '2026-11-11 12:00-05', null)) v (k, st, due, done);

-- Bookings at the main pool: 2 hours and 1.5 hours confirmed, 1 hour cancelled; one on Dec 1.
insert into public.bookings (organization_id, location_id, space_id, title, kind, start_at, end_at, status, contact_name, contact_note,
                             created_by_person_id, client_submission_id, cancelled_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Booking ' || v.k, 'rental', v.s, v.e, v.st,
       'SECRET-CONTACT Name', 'SECRET-CONTACT-NOTE', pg_temp.id('p_manager_a1'), gen_random_uuid(),
       case when v.st = 'cancelled' then v.s end
from (values ('1', timestamptz '2026-11-07 10:00-05', timestamptz '2026-11-07 12:00-05', 'confirmed'),
             ('2', timestamptz '2026-11-08 10:00-05', timestamptz '2026-11-08 11:30-05', 'confirmed'),
             ('3', timestamptz '2026-11-09 10:00-05', timestamptz '2026-11-09 11:00-05', 'cancelled'),
             ('4', timestamptz '2026-12-01 10:00-05', timestamptz '2026-12-01 11:00-05', 'confirmed')) v (k, s, e, st);

-- Work orders: 3 opened in November (one done on Nov 20, one open and overdue since Nov 25), one opened on Dec 1.
insert into public.work_orders (organization_id, location_id, space_id, source, title, description, priority, due_on, status,
                                completed_at, created_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'manual', 'Work order ' || v.k, 'SECRET-DESCRIPTION', v.pr,
       v.due, v.st, case when v.st = 'done' then timestamptz '2026-11-20 12:00-05' end, v.at
from (values ('1', timestamptz '2026-11-02 09:00-05', 'normal', date '2026-11-30', 'done'),
             ('2', timestamptz '2026-11-12 09:00-05', 'high', date '2026-11-25', 'open'),
             ('3', timestamptz '2026-11-28 09:00-05', 'normal', null::date, 'on_hold'),
             ('4', timestamptz '2026-12-01 00:10-05', 'normal', null::date, 'open')) v (k, at, pr, due, st);

-- Time punches of staff A1: 8 hours less a 30-minute break, 4 hours, and one fixed punch with a reason; one on Dec 1.
insert into public.time_punches (id, organization_id, location_id, person_id, clock_in_at, clock_out_at, break_minutes, source,
                                 client_submission_id, created_by_person_id)
values (pg_temp.id('rtp1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), timestamptz '2026-11-03 09:00-05',
        timestamptz '2026-11-03 17:00-05', 30, 'app', gen_random_uuid(), null),
       (pg_temp.id('rtp2'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), timestamptz '2026-11-04 09:00-05',
        timestamptz '2026-11-04 13:00-05', 0, 'admin_fix', null, pg_temp.id('p_manager_a1')),
       (pg_temp.id('rtp3'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), timestamptz '2026-12-01 09:00-05',
        timestamptz '2026-12-01 10:00-05', 0, 'app', gen_random_uuid(), null);
insert into public.time_punch_edits (organization_id, location_id, punch_id, old_clock_in_at, old_clock_out_at, old_break_minutes,
                                     new_clock_in_at, new_clock_out_at, new_break_minutes, reason, edited_by_person_id)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rtp1'), timestamptz '2026-11-03 09:05-05', timestamptz '2026-11-03 17:00-05', 30,
        timestamptz '2026-11-03 09:00-05', timestamptz '2026-11-03 17:00-05', 30, 'SECRET-FIX-REASON', pg_temp.id('p_manager_a1'));

-- October at A1 holds 2,005 headcounts, for the export cap.
insert into public.headcounts (organization_id, location_id, space_id, counted_at, count, entered_by_person_id, client_submission_id, created_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), timestamptz '2026-10-01 08:00-04' + make_interval(mins => n),
       n % 50, pg_temp.id('p_staff_a1'), gen_random_uuid(), timestamptz '2026-10-01 08:00-04' + make_interval(mins => n)
from generate_series(1, 2005) n;
set session_replication_role = origin;

-- Who is who at A1: org admin A and loc admin A1 hold every module (admin); manager A1: reports view, accidents edit,
-- time_clock / tasks / maintenance / incidents admin; staff A1: reports view (fixture override), checklists / incidents /
-- tasks / time_clock edit, and accidents none at A1 (an override set here); staff A2: no reports (and works at A2);
-- org admin B and staff B1: org B.
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'accidents', 'none');

-- ===========================================================================
-- Allow: a month of data reports correctly
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.r('report_checklists') -> 'totals', '{"late": 5, "missed": 5, "on_time": 20, "on_the_spot": 2}'::jsonb,
  'checklists: November at A1 has 20 on time, 5 late, 5 missed and 2 on the spot (the runs just outside the month are left out)');
select is(jsonb_array_length(pg_temp.r('report_checklists') -> 'days'), 30, 'checklists: one row per day of the range, zeros included');
select is((select d from jsonb_array_elements(pg_temp.r('report_checklists') -> 'days') d where d ->> 'day' = '2026-11-15'),
  '{"day": "2026-11-15", "late": 0, "missed": 0, "on_time": 1, "on_the_spot": 2}'::jsonb, 'checklists: Nov 15 has its run on time and the two on the spot');
select is((pg_temp.r('report_incidents') ->> 'total')::int, 3, 'incidents: 3 in November (Dec 1 left out, the accident not counted)');
select is((select d from jsonb_array_elements(pg_temp.r('report_incidents') -> 'days') d where d ->> 'day' = '2026-11-02') ->> 'count', '2',
  'incidents: two on Nov 2');
select is((select sum((t ->> 'count')::int) from jsonb_array_elements(pg_temp.r('report_incidents') -> 'by_type') t)::int, 3,
  'incidents: counted by type');
select is(jsonb_array_length(pg_temp.r('report_incidents') -> 'by_type'), 2, 'incidents: two types used');
select is(pg_temp.r('report_daily_log') - 'days' - 'by_category', '{"total": 10, "handoffs": 2, "corrections": 0}'::jsonb,
  'daily log: 10 entries and 2 handoffs in November');
select is(pg_temp.r('report_headcounts') - 'days' - 'spaces' - 'space_days', '{"peak": 30, "total": 4, "over_capacity": 1}'::jsonb,
  'headcounts: 4 counts, peak 30, 1 over capacity');
select is((pg_temp.r('report_headcounts') -> 'spaces' -> 0) - 'space_id',
  '{"peak": 30, "space": "A1 Main Pool", "counts": 4, "average": 22.5, "over_capacity": 1}'::jsonb, 'headcounts: average and peak per space');
select is((select d - 'space_id' from jsonb_array_elements(pg_temp.r('report_headcounts') -> 'space_days') d where d ->> 'day' = '2026-11-05'),
  '{"day": "2026-11-05", "peak": 30, "space": "A1 Main Pool", "counts": 3, "average": 20.0}'::jsonb, 'headcounts: average and peak per space per day');
select is(pg_temp.r('report_tasks') -> 'totals', '{"open": 0, "overdue": 1, "done_late": 1, "done_on_time": 2}'::jsonb,
  'tasks: 2 done on time, 1 late, 1 overdue; the cancelled one left out');
select is(pg_temp.r('report_bookings') - 'days' - 'spaces', '{"hours": 3.50, "total": 2}'::jsonb, 'bookings: 2 confirmed bookings, 3.5 hours');
select is(pg_temp.r('report_bookings') -> 'spaces' -> 0 ->> 'hours', '3.50', 'bookings: hours per space');
select is(pg_temp.r('report_work_orders') - 'days' - 'by_source' - 'by_priority' - 'open_now',
  '{"done": 1, "opened": 3, "done_late": 0, "overdue_now": 1}'::jsonb, 'work orders: 3 opened, 1 done, 1 overdue now');
select is(pg_temp.r('report_time_clock') - 'days' - 'people', '{"open": 0, "hours": 11.50, "punches": 2}'::jsonb,
  'time clock: 2 punches, 11.5 hours worked (break taken off)');
select is(pg_temp.r('report_time_clock') -> 'people',
  jsonb_build_array(jsonb_build_object('name', 'Sam StaffA1', 'hours', 11.50, 'punches', 2, 'person_id', pg_temp.id('p_staff_a1'))),
  'time clock: a time_clock admin sees hours per person');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.r('report_time_clock') -> 'people', 'null'::jsonb, 'time clock: anyone else gets no names (people is null)');
select is((pg_temp.r('report_time_clock') ->> 'hours'), '11.50', 'time clock: ... but the same hours');
select pg_temp.act_as('u_orgadmin_a');
select is((pg_temp.r('report_accidents') ->> 'total')::int, 1, 'accidents: an accidents viewer sees the count');
select is(pg_temp.r('report_accidents') -> 'by_type', '[]'::jsonb, 'accidents: no type list');

-- Counts and labels only: no summary, injury detail, body, note, instruction, contact, description or fix reason.
select is((select count(*) from unnest(array['report_checklists', 'report_incidents', 'report_accidents', 'report_daily_log', 'report_headcounts',
                                             'report_tasks', 'report_bookings', 'report_work_orders', 'report_time_clock']) fn
           where pg_temp.r(fn)::text like '%SECRET%'), 0::bigint, 'no report carries any free text of its rows');

-- ===========================================================================
-- Deny
-- ===========================================================================
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.f($$select public.report_checklists(pg_temp.id('loc_a2'), '2026-11-01', '2026-11-30')$$), '42501 not allowed',
  'no reports view: staff A2 cannot read a report of their own location');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f($$select public.report_accidents(pg_temp.id('loc_a1'), '2026-11-01', '2026-11-30')$$), '42501 not allowed',
  'reports view but no view on the source module: staff A1 cannot read the accident report');
select isnt(pg_temp.f($$select public.report_checklists(pg_temp.id('loc_a1'), '2026-11-01', '2026-11-30')$$), '42501 not allowed',
  'twin: staff A1 reads the checklist report');
select pg_temp.act_as('u_manager_a1');
select is((pg_temp.r('report_accidents') ->> 'total')::int, 1, 'twin: manager A1 (accidents edit) reads the accident count');
select pg_temp.act_as('postgres');
insert into public.location_modules (organization_id, location_id, module_key, enabled)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'daily_log', false);
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f($$select public.report_daily_log(pg_temp.id('loc_a1'), '2026-11-01', '2026-11-30')$$), '42501 not allowed',
  'a module switched off at the location: no report of it');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1') and module_key = 'daily_log';
insert into public.location_modules (organization_id, location_id, module_key, enabled)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'reports', false);
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f($$select public.report_checklists(pg_temp.id('loc_a1'), '2026-11-01', '2026-11-30')$$), '42501 not allowed',
  'reports switched off at the location: no report at all');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1') and module_key = 'reports';
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.f($$select public.report_checklists(pg_temp.id('loc_a1'), '2026-11-01', '2026-11-30')$$), '42501 not allowed',
  'other organization: org admin B reads no report of A1');
select is(pg_temp.f($$select public.report_export(pg_temp.id('loc_a1'), 'checklists', '2026-11-01', '2026-11-30', 'csv')$$), '42501 not allowed',
  'other organization: org admin B exports nothing of A1');
select is(pg_temp.f($$select public.report_checklists(gen_random_uuid(), '2026-11-01', '2026-11-30')$$), '42501 not allowed',
  'an unknown location is refused the same way');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.f($$select public.report_checklists(pg_temp.id('loc_a1'), '2026-11-01', '2026-11-30')$$), '42501 not allowed',
  'other organization: staff B1 (reports view in org B) reads no report of A1');
select pg_temp.act_as('anon');
select is(pg_temp.try($$select public.report_checklists(pg_temp.id('loc_a1'), '2026-11-01', '2026-11-30')$$), '42501', 'anon cannot call a report');
select is(pg_temp.try($$select public.report_export(pg_temp.id('loc_a1'), 'checklists', '2026-11-01', '2026-11-30', 'csv')$$), '42501', 'anon cannot export');
select pg_temp.act_as('service_role');
select is(pg_temp.try($$select public.report_checklists(pg_temp.id('loc_a1'), '2026-11-01', '2026-11-30')$$), '42501', 'service_role cannot call a report');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.f($$select public.report_checklists(pg_temp.id('loc_a1'), '2026-11-01', '2026-11-30')$$), '42501 not allowed',
  'a signed-in user with no account is refused');

-- Range limits
select pg_temp.act_as('u_manager_a1');
select is(jsonb_array_length(pg_temp.r('report_checklists', 'loc_a1', '2026-01-01', date '2026-01-01' + 399) -> 'days'), 400, 'a report may cover 400 days');
select is(pg_temp.f($$select public.report_checklists(pg_temp.id('loc_a1'), '2026-01-01', date '2026-01-01' + 400)$$),
  '22023 a report covers at most 400 days', '401 days is refused');
select is(pg_temp.f($$select public.report_tasks(pg_temp.id('loc_a1'), '2026-11-30', '2026-11-01')$$),
  '22023 the end date is before the start date', 'an end before the start is refused');
select is(pg_temp.f($$select public.report_tasks(pg_temp.id('loc_a1'), null, '2026-11-01')$$),
  '22023 pick a start and an end date', 'a missing date is refused');
select is(pg_temp.f($$select public.report_tasks(pg_temp.id('loc_a1'), '-infinity', '2026-11-01')$$),
  '22023 pick a start and an end date', 'an infinite date is refused');

-- ===========================================================================
-- Exports
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.x('checklists') - 'rows', jsonb_build_object('location_name', 'A1 Arena', 'timezone', 'America/New_York', 'row_count', 32, 'truncated', false),
  'export: the 32 checklist runs of November at A1, not cut');
select is(pg_temp.x('checklists') -> 'rows' -> 0, jsonb_build_object('due_at', timestamptz '2026-11-30 09:00-05', 'space', null, 'result', 'missed',
  'checklist', 'Opening check', 'completed_at', null, 'failed_items', 0), 'export: newest first, dates, labels and counts only');
select is(pg_temp.export_audits('checklists'), 2::bigint, 'export: every call wrote one audit view row');
select pg_temp.act_as('postgres');
select is((select a.new_row - 'from' - 'to' from public.audit_log a where a.row_id = pg_temp.id('loc_a1')::text and a.new_row ->> 'report' = 'checklists'
           order by a.id desc limit 1),
  '{"rows": 32, "report": "checklists", "exported": "csv", "truncated": false}'::jsonb, 'export: the audit row names the report, format, rows and cut, no value');
select is((select a.actor_person_id from public.audit_log a where a.new_row ->> 'report' = 'checklists' and a.row_id = pg_temp.id('loc_a1')::text
           order by a.id desc limit 1), pg_temp.id('p_manager_a1'), 'export: the audit row names who exported');
select pg_temp.act_as('u_manager_a1');
select is((select count(*) from unnest(array['checklists', 'incidents', 'daily_log', 'headcounts', 'tasks', 'bookings', 'work_orders', 'time_clock']) r
           where pg_temp.x(r)::text like '%SECRET%'), 0::bigint,
  'export: no free text, contact, description, note, instruction or fix reason in any export');
select is((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.x('time_clock') -> 'rows' -> 0) k),
  'added_by_admin,break_minutes,clock_in_at,clock_out_at,hours,person', 'export: time clock rows name the person for a time_clock admin, no reason');
select is((pg_temp.x('time_clock') -> 'rows' -> 0) ->> 'hours', '4.00', 'export: hours worked per punch');
select is((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.x('bookings') -> 'rows' -> 0) k),
  'end_at,hours,kind,space,start_at,status,title', 'export: bookings carry no contact');
select is((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.x('work_orders') -> 'rows' -> 0) k),
  'asset,completed_at,created_at,due_on,priority,source,space,status,title', 'export: work orders carry no description or note');
select is(pg_temp.f($$select public.report_export(pg_temp.id('loc_a1'), 'accidents', '2026-11-01', '2026-11-30', 'csv')$$), '42501 not allowed',
  'export: accidents only for accidents admins (manager A1 refused)');
select pg_temp.act_as('u_orgadmin_a');
select is((pg_temp.x('accidents') ->> 'row_count')::int, 1, 'export: an accidents admin exports the accident');
select is((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.x('accidents') -> 'rows' -> 0) k),
  'activity,occurred_at,reported_at,severity,space,status', 'export: an accident row has no summary and no injury details');
select is(pg_temp.x('accidents')::text like '%SECRET%', false, 'export: nothing of the injury details or the summary');
select pg_temp.act_as('postgres');
select is((select a.new_row ->> 'kind' from public.audit_log a where a.new_row ->> 'report' = 'accidents' and a.row_id = pg_temp.id('loc_a1')::text
           order by a.id desc limit 1), 'accident', 'export: the accident export audit row is marked as an accident (only accidents admins read it)');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f($$select public.report_export(pg_temp.id('loc_a1'), 'incidents', '2026-11-01', '2026-11-30', 'csv')$$), '42501 not allowed',
  'export: incidents need incidents admin (staff A1 refused)');
select is(pg_temp.f($$select public.report_export(pg_temp.id('loc_a1'), 'time_clock', '2026-11-01', '2026-11-30', 'csv')$$), '42501 not allowed',
  'export: time clock rows need time_clock admin (staff A1 refused)');
select is(pg_temp.f($$select public.report_export(pg_temp.id('loc_a1'), 'tasks', '2026-11-01', '2026-11-30', 'csv')$$), '42501 not allowed',
  'export: tasks need tasks admin (staff A1 refused)');
select is((pg_temp.x('checklists') ->> 'row_count')::int, 32, 'twin: staff A1 (checklists view) exports the checklist runs');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.x('headcounts', '2026-10-01', '2026-10-31') - 'rows',
  jsonb_build_object('location_name', 'A1 Arena', 'timezone', 'America/New_York', 'row_count', 2000, 'truncated', true),
  'export: at most 2,000 rows, and it says when it was cut');
select is((pg_temp.x('headcounts', '2026-10-01', '2026-10-31') -> 'rows' -> 0 ->> 'count')::int, 2005 % 50, 'export: the cut keeps the newest rows');
select is(pg_temp.f($$select public.report_export(pg_temp.id('loc_a1'), 'checklists', '2026-01-01', date '2026-01-01' + 366, 'csv')$$),
  '22023 an export covers at most 366 days', 'export: 367 days is refused');
select is((pg_temp.x('checklists', '2026-01-01', date '2026-01-01' + 365) ->> 'row_count')::int, 34, 'export: 366 days is allowed');
select is(pg_temp.f($$select public.report_export(pg_temp.id('loc_a1'), 'checklists', '2026-11-01', '2026-11-30', 'docx')$$),
  '22023 unknown file type', 'export: an unknown file type is refused');
select is(pg_temp.f($$select public.report_export(pg_temp.id('loc_a1'), 'secrets', '2026-11-01', '2026-11-30', 'csv')$$),
  '22023 unknown report', 'export: an unknown report is refused');
select pg_temp.act_as('postgres');
select cmp_ok(pg_temp.fill('report_export', 'u_manager_a1'), '>', 0::bigint, 'spend the report_export limit of manager A1');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f($$select public.report_export(pg_temp.id('loc_a1'), 'checklists', '2026-11-01', '2026-11-30', 'csv')$$), 'PT429 slow down',
  'export: the report_export write limit holds');
select isnt(pg_temp.f($$select public.report_checklists(pg_temp.id('loc_a1'), '2026-11-01', '2026-11-30')$$), 'PT429 slow down',
  'reports themselves are not limited');

-- No table here, and no direct way around the functions.
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try($$select private.report_checklists_data(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'UTC', '2026-11-01', '2026-11-30')$$), '42501',
  'the private data functions are not callable by users');
select pg_temp.act_as('service_role');
select is(pg_temp.try($$select private.report_export_rows(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'UTC', '2026-11-01', '2026-11-30', 'checklists', 5)$$), '42501',
  'the private export rows are not callable by service_role');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
