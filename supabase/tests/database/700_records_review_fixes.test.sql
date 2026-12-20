-- Records lane review fixes (20261222000700_records_review_fixes): restricted archives and the accidents export need
-- aal2 (H1); the work order purge keeps a held work order and its problem report and finishes (H2); the purge deletes
-- only what it archived, unchanged (M1); one failed batch is recorded and skipped (L2); organization-scope holds are
-- released only by organization admins (M2); audit log deletions: aal2, 24 hours between approvals, a second approver
-- whose account and grant predate the proposal, and a first-approval notice (M3); audit rows of a record under a
-- record hold are neither proposed nor destroyed (L1).
-- Every count is filtered to this file's fixture rows (CI loads the mock seed first).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(70);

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
-- Owner's-rights reads of what the purge left (the API roles cannot read these).
create function pg_temp.n(p_sql text) returns bigint language plpgsql security definer set search_path = '' as $$
declare r bigint;
begin
  execute p_sql into r;
  return r;
end $$;
grant execute on function pg_temp.n(text) to public;
-- One run of the job, as the server key; the totals land in runs under a name.
create temp table runs (k text primary key, batches integer, archived integer, purged integer, queued integer, failed integer);
grant all on runs to public;
create function pg_temp.run(p_k text) returns text language plpgsql as $$
begin
  perform pg_temp.act_as('service_role');
  insert into runs select p_k, r.batches, r.archived, r.purged, r.queued, r.failed from public.worker_run_retention(100000, 50) r;
  perform pg_temp.act_as('postgres');
  return 'ok';
end $$;
grant execute on function pg_temp.run(text) to public;

-- A second organization admin of org A (for the two-admin rule).
insert into auth.users (id, email) values (pg_temp.id('u_orgadmin2_a'), 'orgadmin2-a@test.invalid');
insert into public.people (id, organization_id, first_name, last_name) values (pg_temp.id('p_orgadmin2_a'), pg_temp.id('org_a'), 'Otto', 'OrgAdmin2A');
insert into public.accounts (id, organization_id, person_id, user_id)
values (pg_temp.id('acct_orgadmin2_a'), pg_temp.id('org_a'), pg_temp.id('p_orgadmin2_a'), pg_temp.id('u_orgadmin2_a'));
insert into public.role_assignments (id, organization_id, person_id, role_id, location_id)
values (pg_temp.id('ra_orgadmin2_a'), pg_temp.id('org_a'), pg_temp.id('p_orgadmin2_a'), pg_temp.sys_role('admin'), null);

-- Keep periods with auto purge for the types this file purges.
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.f(format('select public.set_retention_setting(%L, null, %L, 365, true)', pg_temp.id('org_a'), v.t)),
               '^[0-9a-f-]{36}$', 'setup: ' || v.t || ' kept 365 days with auto purge')
from (values ('work_orders'), ('headcounts'), ('tasks')) v (t);
select pg_temp.act_as('postgres');

-- ===========================================================================
-- H2: a held work order and its problem report survive; the job finishes
-- ===========================================================================
set session_replication_role = replica;
-- Held: a done work order and the problem report it came from (they point at each other).
insert into public.maintenance_requests (id, organization_id, location_id, space_id, summary, urgency, status, work_order_id,
                                         reported_by_person_id, client_submission_id, triaged_at, created_at, updated_at)
values (pg_temp.id('r7_req_h'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Held leak', 'normal', 'accepted',
        pg_temp.id('r7_wo_h'), pg_temp.id('p_staff_a1'), gen_random_uuid(), '2020-03-04 13:00+00', '2020-03-04 12:00+00', '2020-03-04 12:00+00'),
       (pg_temp.id('r7_req_p'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Free leak', 'normal', 'accepted',
        pg_temp.id('r7_wo_p'), pg_temp.id('p_staff_a1'), gen_random_uuid(), '2020-03-07 13:00+00', '2020-03-07 12:00+00', '2020-03-07 12:00+00');
insert into public.work_orders (id, organization_id, location_id, space_id, source, source_request_id, title, priority, status,
                                completed_at, created_at, updated_at)
values (pg_temp.id('r7_wo_h'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'request', pg_temp.id('r7_req_h'),
        'Fix held leak', 'normal', 'done', '2020-03-06 12:00+00', '2020-03-05 12:00+00', '2020-03-05 12:00+00'),
       (pg_temp.id('r7_wo_p'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'request', pg_temp.id('r7_req_p'),
        'Fix free leak', 'normal', 'done', '2020-03-09 12:00+00', '2020-03-08 12:00+00', '2020-03-08 12:00+00');
insert into public.headcounts (organization_id, location_id, space_id, counted_at, count, over_capacity, entered_by_person_id,
                               client_submission_id, created_at, updated_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), timestamptz '2020-03-01 12:00+00' + (g - 1) * interval '1 day',
       10 + g, false, pg_temp.id('p_staff_a1'), gen_random_uuid(),
       timestamptz '2020-03-01 12:00+00' + (g - 1) * interval '1 day', timestamptz '2020-03-01 12:00+00' + (g - 1) * interval '1 day'
from generate_series(1, 3) g;
set session_replication_role = origin;
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.f(format('select public.place_legal_hold(%L, null, %L, %L, null, null, %L)', pg_temp.id('org_a'), 'work_orders',
                                pg_temp.id('r7_wo_h'), 'Claim about the held leak')),
               '^[0-9a-f-]{36}$', 'org admin A holds one work order');
select pg_temp.act_as('postgres');

select is(pg_temp.run('h2'), 'ok', 'run h2 completes (it used to abort on the foreign key)');
select is((select failed from runs where k = 'h2'), 0, 'run h2: no batch failed');
select is(pg_temp.n(format('select count(*) from public.work_orders where id = %L', pg_temp.id('r7_wo_h'))), 1::bigint,
          'the held work order survives');
select is(pg_temp.n(format('select count(*) from public.maintenance_requests where id = %L and work_order_id = %L',
                           pg_temp.id('r7_req_h'), pg_temp.id('r7_wo_h'))), 1::bigint, 'and so does the problem report it came from');
select is(pg_temp.n(format('select count(*) from public.work_orders where id = %L', pg_temp.id('r7_wo_p'))), 0::bigint,
          'a work order with no hold is purged');
select is(pg_temp.n(format('select count(*) from public.maintenance_requests where id = %L', pg_temp.id('r7_req_p'))), 0::bigint,
          'with its problem report');
select is(pg_temp.n(format($q$select count(*) from public.headcounts where organization_id = %L and counted_at < '2021-01-01'$q$, pg_temp.id('org_a'))),
          0::bigint, 'other record types still purge in the same run (headcounts)');
select is(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'work_orders'
                     and position(%L in csv) > 0 and position(%L in csv) > 0$q$, pg_temp.id('org_a'), pg_temp.id('r7_wo_h'), pg_temp.id('r7_wo_p'))),
          1::bigint, 'both work orders are in the archive (the held one once, marked held)');
select is(pg_temp.run('h2b'), 'ok', 'run h2b right after');
select results_eq($$select archived, purged, failed from runs where k = 'h2b'$$, $$values (0, 0, 0)$$,
                  'run h2b archives, purges and fails nothing (the held work order is kept, not looked at again)');

-- ===========================================================================
-- L2: a failed batch is rolled back alone, recorded with its SQLSTATE, and skipped
-- ===========================================================================
set session_replication_role = replica;
insert into public.headcounts (id, organization_id, location_id, space_id, counted_at, count, over_capacity, entered_by_person_id,
                               client_submission_id, created_at, updated_at)
values (pg_temp.id('r7_hc_boom'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), '2020-04-02 12:00+00', 999, false,
        pg_temp.id('p_staff_a1'), gen_random_uuid(), '2020-04-02 12:00+00', '2020-04-02 12:00+00');
insert into public.tasks (id, organization_id, location_id, title, status, priority, completed_at, created_at, updated_at)
values (pg_temp.id('r7_task_l2'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'R7 old task', 'done', 'normal',
        '2020-04-02 13:00+00', '2020-04-02 12:00+00', '2020-04-02 12:00+00');
set session_replication_role = origin;
create function public.rr7_boom() returns trigger language plpgsql as $$
begin
  raise exception 'forced failure for a test';
end $$;
create trigger rr7_boom before delete on public.headcounts for each row when (old.count = 999) execute function public.rr7_boom();
create temp table before_l2 as select count(*) as n from private.retention_archives
  where organization_id = pg_temp.id('org_a') and record_type = 'headcounts';

select is(pg_temp.run('l2'), 'ok', 'run l2 completes although one batch raises');
select is((select failed from runs where k = 'l2'), 1, 'run l2 counts one failed batch');
select is(pg_temp.n(format('select count(*) from public.headcounts where id = %L', pg_temp.id('r7_hc_boom'))), 1::bigint,
          'the failed batch is rolled back: its headcount is still there');
select is(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'headcounts'$q$,
                           pg_temp.id('org_a'))), (select n from before_l2), 'and its archive was not kept');
select is(pg_temp.n(format('select count(*) from public.tasks where id = %L', pg_temp.id('r7_task_l2'))), 0::bigint,
          'the other record types of the run still purge (tasks)');
select results_eq(format($q$select last_error_code, last_error_at is not null from private.retention_archive_state
                    where organization_id = %L and location_id = %L and record_type = 'headcounts'$q$, pg_temp.id('org_a'), pg_temp.id('loc_a1')),
                  $$values ('P0001'::text, true)$$, 'the failure is recorded: SQLSTATE and time only');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format($q$select last_error_code from public.retention_overview(%L) where record_type = 'headcounts'$q$, pg_temp.id('org_a'))),
          'P0001', 'the retention overview shows the failed batch to organization admins');
select is(pg_temp.f(format($q$select count(*) from public.retention_overview(%L) where last_error_code is not null$q$, pg_temp.id('org_a'))),
          '1', 'only on that record type');
select pg_temp.act_as('postgres');
drop trigger rr7_boom on public.headcounts;
drop function public.rr7_boom();
select is(pg_temp.run('l2b'), 'ok', 'run l2b after the cause is gone');
select results_eq($$select purged, failed from runs where k = 'l2b'$$, $$values (1, 0)$$, 'run l2b purges the headcount and fails nothing');
select is(pg_temp.n(format($q$select count(*) from private.retention_archive_state where organization_id = %L and record_type = 'headcounts'
                     and last_error_code is not null$q$, pg_temp.id('org_a'))), 0::bigint, 'a successful batch clears the failure');

-- ===========================================================================
-- M1: a row whose children changed after it was archived is not purged this run
-- ===========================================================================
set session_replication_role = replica;
insert into public.tasks (id, organization_id, location_id, title, status, priority, completed_at, created_at, updated_at)
values (pg_temp.id('r7_task_m1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'R7 changing task', 'done', 'normal',
        '2020-05-02 13:00+00', '2020-05-02 12:00+00', '2020-05-02 12:00+00'),
       (pg_temp.id('r7_task_m2'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'R7 still task', 'done', 'normal',
        '2020-05-03 13:00+00', '2020-05-03 12:00+00', '2020-05-03 12:00+00');
set session_replication_role = origin;
-- Stands in for a concurrent writer: while the batch writes its archive (after it read the rows, before it deletes
-- them), a new event is added to one of the tasks.
create function public.rr7_touch() returns trigger language plpgsql as $$
begin
  if new.record_type = 'tasks' then
    insert into public.task_events (organization_id, location_id, task_id, kind)
    values (md5('rec-reports-test-fixture:org_a')::uuid, md5('rec-reports-test-fixture:loc_a1')::uuid,
            md5('rec-reports-test-fixture:r7_task_m1')::uuid, 'created');
  end if;
  return new;
end $$;
create trigger rr7_touch after insert on private.retention_archives for each row execute function public.rr7_touch();
select is(pg_temp.run('m1'), 'ok', 'run m1 (a task gains an event between its archive and its delete)');
select is(pg_temp.n(format('select count(*) from public.tasks where id = %L', pg_temp.id('r7_task_m1'))), 1::bigint,
          'the changed task is not purged (its archive no longer matches it)');
select is(pg_temp.n(format('select count(*) from public.task_events where task_id = %L', pg_temp.id('r7_task_m1'))), 1::bigint,
          'nor is the new event');
select is(pg_temp.n(format('select count(*) from public.tasks where id = %L', pg_temp.id('r7_task_m2'))), 0::bigint,
          'the unchanged task of the same batch is purged');
select is((select failed from runs where k = 'm1'), 0, 'run m1: no batch failed');
drop trigger rr7_touch on private.retention_archives;
drop function public.rr7_touch();
select is(pg_temp.run('m1b'), 'ok', 'run m1b (nothing changes it now)');
select is(pg_temp.n(format('select count(*) from public.tasks where id = %L', pg_temp.id('r7_task_m1'))), 0::bigint,
          'the task is purged on the next run');
select is(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'tasks'
                     and position(%L in csv) > 0 and csv like '%%""events"": [{%%'$q$, pg_temp.id('org_a'), pg_temp.id('r7_task_m1'))),
          1::bigint, 'after an archive that holds it with its new event');

-- ===========================================================================
-- M2: who releases a hold
-- ===========================================================================
create temp table holds (k text primary key, v uuid);
grant all on holds to public;
select pg_temp.act_as('u_orgadmin_a');
insert into holds select 'org1', public.place_legal_hold(pg_temp.id('org_a'), pg_temp.id('loc_a1'), null, null, '2031-01-01', '2031-01-02', 'Org admin hold at A1');
insert into holds select 'org2', public.place_legal_hold(pg_temp.id('org_a'), pg_temp.id('loc_a1'), null, null, '2031-02-01', '2031-02-02', 'Second org admin hold at A1');
select pg_temp.act_as('u_locadmin_a1');
insert into holds select 'loc1', public.place_legal_hold(pg_temp.id('org_a'), pg_temp.id('loc_a1'), null, null, '2031-03-01', '2031-03-02', 'Location admin hold');
insert into holds select 'loc2', public.place_legal_hold(pg_temp.id('org_a'), pg_temp.id('loc_a1'), null, null, '2031-04-01', '2031-04-02', 'Second location admin hold');
select pg_temp.act_as('postgres');
select results_eq($$select k, placed_scope from public.legal_holds h join holds on holds.v = h.id order by k$$,
                  $$values ('loc1'::text, 'location'::text), ('loc2', 'location'), ('org1', 'organization'), ('org2', 'organization')$$,
                  'each hold records the scope its placer held');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f(format('select public.release_legal_hold(%L, %L)', (select v from holds where k = 'org1'), 'Not my hold')),
          '42501 not allowed', 'a location admin cannot release a hold an organization admin placed at their location');
select is(pg_temp.f(format('select public.release_legal_hold(%L, %L)', (select v from holds where k = 'loc1'), 'Matter closed')),
          '', 'a location admin releases a hold placed at location scope');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select public.release_legal_hold(%L, %L)', (select v from holds where k = 'org1'), 'Matter closed')),
          '', 'an organization admin releases an organization-scope hold');
select is(pg_temp.f(format('select public.release_legal_hold(%L, %L)', (select v from holds where k = 'loc2'), 'Matter closed')),
          '', 'and a location-scope one');
select pg_temp.act_as('postgres');
select isnt(pg_temp.try(format($q$update public.legal_holds set placed_scope = 'location' where id = %L$q$, (select v from holds where k = 'org2'))),
            'ok', 'placed_scope cannot be changed afterwards (even by the owner)');
select is(pg_temp.try(format($q$insert into public.legal_holds (organization_id, scope, from_date, until_date, covers_from, covers_until,
                                 reason, placed_by_person_id, placed_scope)
                                 values (%L, 'range', '2031-05-01', '2031-05-01', '2031-05-01', '2031-05-02', 'Bad scope', %L, 'location')$q$,
                              pg_temp.id('org_a'), pg_temp.id('p_orgadmin_a'))),
          '23514', 'a location-scope hold always has a location');

-- ===========================================================================
-- L1: audit rows of a record under a record hold are not proposed
-- ===========================================================================
set session_replication_role = replica;
insert into public.tasks (id, organization_id, location_id, title, status, priority, created_at, updated_at)
values (pg_temp.id('r7_task_b'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), 'R7 held task B', 'open', 'normal', now(), now());
insert into public.audit_log (occurred_at, organization_id, actor_role, action, table_schema, table_name, row_id, new_row) values
  ('2015-02-10 12:00+00', pg_temp.id('org_b'), 'postgres', 'insert', 'public', 'spaces', 'r7-b-plain', '{"name":"Old space"}'),
  ('2015-02-11 12:00+00', pg_temp.id('org_b'), 'postgres', 'insert', 'public', 'tasks', pg_temp.id('r7_task_b')::text, '{"title":"R7 held task B"}'),
  ('2015-02-12 12:00+00', pg_temp.id('org_b'), 'postgres', 'insert', 'public', 'task_events', 'r7-b-event',
   jsonb_build_object('task_id', pg_temp.id('r7_task_b')));
set session_replication_role = origin;
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.f(format('select public.place_legal_hold(%L, null, %L, %L, null, null, %L)', pg_temp.id('org_b'), 'tasks',
                                pg_temp.id('r7_task_b'), 'Claim about task B')), '^[0-9a-f-]{36}$', 'org admin B holds one task');
select pg_temp.act_as('postgres');
select is(private.retention_queue_audit(pg_temp.id('org_b'), now() - interval '2555 days', 100), 1,
          'the audit log queue proposes one row: not the held task''s own row, nor its event''s');
select is((select string_agg(a.row_id, ',') from public.audit_log a
           join private.audit_destruction_rows r on a.id = any (r.row_ids)
           join public.audit_destructions d on d.id = r.destruction_id
           where d.organization_id = pg_temp.id('org_b') and d.status = 'pending'),
          'r7-b-plain', 'only the plain row is in the proposal');

-- ===========================================================================
-- M3: approving an audit log deletion
-- ===========================================================================
set session_replication_role = replica;
insert into public.tasks (id, organization_id, location_id, title, status, priority, created_at, updated_at)
values (pg_temp.id('r7_task_a'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'R7 task A held later', 'open', 'normal', now(), now());
insert into public.audit_log (occurred_at, organization_id, actor_role, action, table_schema, table_name, row_id, new_row) values
  ('2015-03-10 12:00+00', pg_temp.id('org_a'), 'postgres', 'insert', 'public', 'spaces', 'r7-a-plain', '{"name":"Old space A"}'),
  ('2015-03-11 12:00+00', pg_temp.id('org_a'), 'postgres', 'insert', 'public', 'tasks', pg_temp.id('r7_task_a')::text, '{"title":"R7 task A"}');
insert into public.audit_destructions (id, organization_id, covers_from, covers_until, row_count, archive_ids, requested_at)
values (pg_temp.id('r7_dest'), pg_temp.id('org_a'), '2015-03-10 12:00+00', '2015-03-11 12:00+00', 2, '{}', now() - interval '3 days');
insert into private.audit_destruction_rows (destruction_id, row_ids)
select pg_temp.id('r7_dest'), array_agg(a.id) from public.audit_log a
where a.organization_id = pg_temp.id('org_a') and a.row_id in ('r7-a-plain', pg_temp.id('r7_task_a')::text);
set session_replication_role = origin;
-- After the proposal, the task is placed under a record hold (its audit row must survive the destruction).
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.f(format('select public.place_legal_hold(%L, null, %L, %L, null, null, %L)', pg_temp.id('org_a'), 'tasks',
                                pg_temp.id('r7_task_a'), 'Claim about task A')), '^[0-9a-f-]{36}$', 'org admin A holds task A after the proposal');

select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', pg_temp.id('r7_dest'))), '42501 not allowed',
          'approve at aal1: refused');
select is(pg_temp.f(format('select public.cancel_audit_destruction(%L)', pg_temp.id('r7_dest'))), '42501 not allowed',
          'cancel at aal1: refused');
select pg_temp.act_as('u_orgadmin_a', 'none');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', pg_temp.id('r7_dest'))), '42501 not allowed',
          'approve with no aal claim: refused');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', pg_temp.id('r7_dest'))), 'approved',
          'org admin A approves first (aal2)');
select pg_temp.act_as('postgres');
select results_eq(format($q$select count(*), min(e.payload::text) from public.outbox_events e
                    where e.type = 'audit_destruction.approved_once' and e.entity_table = 'audit_destructions' and e.entity_id = %L$q$, pg_temp.id('r7_dest')),
                  format($q$values (1::bigint, %L::text)$q$, jsonb_build_object('destruction_id', pg_temp.id('r7_dest'))::text),
                  'the first approval emits one audit_destruction.approved_once event with the destruction id only');
create temp table r7_ev as select e.id from public.outbox_events e
  where e.type = 'audit_destruction.approved_once' and e.entity_id = pg_temp.id('r7_dest');
grant select on r7_ev to public;
select pg_temp.act_as('service_role');
select results_eq(format('select person_id, reason from public.worker_audit_destruction_recipients(%L)', (select id from r7_ev)),
                  $$values (pg_temp.id('p_orgadmin2_a'), 'audit_log_admin'::text)$$,
                  'the drain tells the other organization audit_log admins (not the first approver, not location admins, not org B)');
select pg_temp.act_as_service('u_orgadmin_a');
select is(pg_temp.try(format('select count(*) from public.worker_audit_destruction_recipients(%L)', (select id from r7_ev))), '42501',
          'the recipients function refuses a caller carrying a user JWT');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try(format('select count(*) from public.worker_audit_destruction_recipients(%L)', (select id from r7_ev))), '42501',
          'and a signed-in admin');

select pg_temp.act_as('u_orgadmin2_a');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', pg_temp.id('r7_dest'))),
          '22023 the second approval opens 24 hours after the first', 'the second approval right away: refused');
select pg_temp.act_as('postgres');
update public.audit_destructions set first_approved_at = now() - interval '25 hours' where id = pg_temp.id('r7_dest');
select pg_temp.act_as('u_orgadmin2_a');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', pg_temp.id('r7_dest'))),
          '42501 only an admin who had audit log admin before this deletion was proposed can give the second approval',
          'after 24 hours, an admin whose account is newer than the proposal: refused');
select pg_temp.act_as('postgres');
set session_replication_role = replica;
update public.people set created_at = now() - interval '30 days' where id = pg_temp.id('p_orgadmin2_a');
update public.accounts set created_at = now() - interval '30 days' where id = pg_temp.id('acct_orgadmin2_a');
update public.role_assignments set created_at = now() - interval '30 days', updated_at = now() - interval '30 days'
where id = pg_temp.id('ra_orgadmin2_a');
update public.role_default_permissions set created_at = now() - interval '30 days', updated_at = now() - interval '30 days'
where role_id = pg_temp.sys_role('admin') and module_key = 'audit_log';
set session_replication_role = origin;
-- Their audit_log admin now comes from an override made after the proposal.
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level)
values (pg_temp.id('org_a'), pg_temp.id('p_orgadmin2_a'), null, 'audit_log', 'admin');
select pg_temp.act_as('u_orgadmin2_a');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', pg_temp.id('r7_dest'))),
          '42501 only an admin who had audit log admin before this deletion was proposed can give the second approval',
          'an old account whose grant (an override) is newer than the proposal: refused');
select pg_temp.act_as('postgres');
delete from public.user_permissions where organization_id = pg_temp.id('org_a') and person_id = pg_temp.id('p_orgadmin2_a')
  and module_key = 'audit_log';
select is(private.audit_admin_granted_before(pg_temp.id('org_a'), pg_temp.id('p_orgadmin2_a'), now() - interval '3 days'), true,
          'with the override gone, their grant comes from a role assignment older than the proposal');
select pg_temp.act_as('u_orgadmin2_a');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', pg_temp.id('r7_dest'))), 'destroyed',
          'that admin gives the second approval: destroyed');
select pg_temp.act_as('postgres');
select results_eq(format($q$select status, destroyed_count from public.audit_destructions where id = %L$q$, pg_temp.id('r7_dest')),
                  $$values ('destroyed'::text, 1)$$, 'one row destroyed');
select is((select string_agg(row_id, ',') from public.audit_log where organization_id = pg_temp.id('org_a')
             and row_id in ('r7-a-plain', pg_temp.id('r7_task_a')::text)),
          pg_temp.id('r7_task_a')::text, 'the audit row of the task held since the proposal survives the destruction');
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_audit_destruction_recipients((select id from r7_ev))), 0::bigint,
          'once destroyed, the notice has nobody to tell');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- H1: restricted archives and the accidents export need aal2, whatever the role's rank
-- ===========================================================================
-- Staff A1 (a low rank, no second factor) gets explicit accidents and tasks admin at A1.
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'accidents', 'admin'),
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'tasks', 'admin');
insert into private.retention_archives (id, organization_id, location_id, record_type, access, month, covers_from, covers_until,
                                        row_count, byte_size, sha256, csv)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), v.t, v.a, '2015-06-01', '2015-06-10 12:00+00', '2015-06-10 12:00+00',
       1, octet_length(v.c), encode(sha256(convert_to(v.c, 'UTF8')), 'hex'), v.c
from (values ('r7_arch_acc', 'accidents', 'restricted', 'record_type,id' || chr(13) || chr(10) || '"accidents","x"' || chr(13) || chr(10)),
             ('r7_arch_task', 'tasks', 'module', 'record_type,id' || chr(13) || chr(10) || '"tasks","y"' || chr(13) || chr(10))) v (k, t, a, c);
select pg_temp.act_as('u_staff_a1', 'aal1');
select is(pg_temp.f(format('select sha256 from public.download_retention_archive(%L)', pg_temp.id('r7_arch_acc'))), '42501 not allowed',
          'a low-rank person with accidents admin, at aal1: the restricted accidents archive is refused');
select matches(pg_temp.f(format('select sha256 from public.download_retention_archive(%L)', pg_temp.id('r7_arch_task'))), '^[0-9a-f]{64}$',
               'twin: the same person at aal1 still downloads a module archive (tasks admin)');
select is(pg_temp.f(format($q$select public.report_export(%L, 'accidents', current_date - 30, current_date, 'csv') ->> 'truncated'$q$,
                           pg_temp.id('loc_a1'))), '42501 not allowed', 'and the accidents export is refused at aal1');
select is(pg_temp.f(format($q$select public.report_export(%L, 'tasks', current_date - 30, current_date, 'csv') ->> 'truncated'$q$,
                           pg_temp.id('loc_a1'))), 'false', 'twin: another export is not');
select pg_temp.act_as('u_staff_a1', 'none');
select is(pg_temp.f(format('select sha256 from public.download_retention_archive(%L)', pg_temp.id('r7_arch_acc'))), '42501 not allowed',
          'a JWT with no aal claim counts as aal1');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log where table_name = 'retention_archives' and row_id = pg_temp.id('r7_arch_acc')::text),
          0::bigint, 'a refused download writes no audit row');
select is(private.can_download_archive(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'accidents', 'restricted'), false,
          'the download check answers false outside a signed-in aal2 session');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.f(format('select sha256 from public.download_retention_archive(%L)', pg_temp.id('r7_arch_acc'))), '^[0-9a-f]{64}$',
               'the same person at aal2 downloads the restricted accidents archive');
select is(pg_temp.f(format($q$select public.report_export(%L, 'accidents', current_date - 30, current_date, 'csv') ->> 'truncated'$q$,
                           pg_temp.id('loc_a1'))), 'false', 'and exports accidents at aal2');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log where table_name = 'retention_archives' and row_id = pg_temp.id('r7_arch_acc')::text
             and action = 'view' and actor_person_id = pg_temp.id('p_staff_a1')), 1::bigint, 'the allowed download writes its audit view row');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
