-- Phase 4a (20261208000100): module switches. location_modules is read-only for every API role; set_location_module
-- decides who may switch; a module that is off at a location gives tenants none there (one core: person_effective_level).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(60);

-- Independent of supabase/seed.sql: clear the mock Phase 2 business rows a seeded database may hold, so counts below see only this file's rows.
-- Triggers are skipped (replica role) so neither the audit log nor the append-only guards see the cleanup; children go first.
set session_replication_role = replica;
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

-- BEGIN P4A SETUP: byte-identical in every Phase 4a file (310-340). Helpers and owner-made forms.
-- f: the value of a scalar statement as text ('null' for NULL), or 'SQLSTATE message' when it fails.
create function pg_temp.f(p_sql text) returns text language plpgsql as $$
declare r text;
begin
  execute p_sql into r;
  return coalesce(r, 'null');
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.f(text) to public;
-- fd: 'ok', or the SQLSTATE, message and DETAIL of a failing statement
create function pg_temp.fd(p_sql text) returns text language plpgsql as $$
declare v_detail text;
begin
  execute p_sql;
  return 'ok';
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail;
  return sqlstate || ' ' || sqlerrm || coalesce(' [' || nullif(v_detail, '') || ']', '');
end $$;
grant execute on function pg_temp.fd(text) to public;
create temp table ids (k text primary key, v uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $$ select v from ids where k = p_k $$;
grant execute on function pg_temp.gid(text) to public;
-- Use up a person's write limit for an action in the current window (owner only; the next call is refused).
create function pg_temp.fill(p_action text, p_user text) returns bigint language sql as $$
  select count(public.consume_rate_limit('write.' || p_action, pg_temp.id(p_user)::text, w.max_hits, w.window_seconds))
  from private.write_limits() w cross join generate_series(1, w.max_hits) where w.action = p_action $$;
-- A published form made with the owner's rights: template id('ft_<key>'), version 1 id('fv_<key>').
create function pg_temp.mkform(p_key text, p_org text, p_loc text, p_kind text, p_fields jsonb) returns void language sql as $$
  insert into public.form_templates (id, organization_id, location_id, kind, name)
  values (pg_temp.id('ft_' || p_key), pg_temp.id(p_org), case when p_loc is not null then pg_temp.id(p_loc) end, p_kind, 'Form ' || p_key);
  insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at)
  values (pg_temp.id('fv_' || p_key), pg_temp.id(p_org), pg_temp.id('ft_' || p_key), 1, p_fields, 'published', now());
$$;
-- END P4A SETUP


-- ===========================================================================
-- 1. The table: RLS on, reads only, no direct writes
-- ===========================================================================
select ok((select relrowsecurity from pg_class where oid = 'public.location_modules'::regclass), 'location_modules: row level security is on');
select is((select string_agg(r.rolname, ',' order by r.rolname) from pg_roles r where r.rolname in ('anon', 'authenticated', 'service_role')
            and has_table_privilege(r.rolname, 'public.location_modules', 'insert,update,delete,truncate,references,trigger')), null,
  'location_modules: no API role has any write privilege');
select is((select string_agg(r.rolname, ',' order by r.rolname) from pg_roles r where r.rolname in ('anon', 'authenticated', 'service_role')
            and has_table_privilege(r.rolname, 'public.location_modules', 'select')), 'authenticated',
  'location_modules: readable by authenticated (through RLS) only, never by anon or service_role (20261208000200 L5)');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd($$insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks', false)$$),
  '42501 permission denied for table location_modules', 'an org admin cannot write a switch directly (use set_location_module)');
select pg_temp.act_as('service_role');
select is(pg_temp.fd($$insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks', false)$$),
  '42501 permission denied for table location_modules', 'nor can the server key');
select pg_temp.act_as('postgres');
select is(pg_temp.f($$insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'people_roles', false)$$),
  '23514 new row for relation "location_modules" violates check constraint "location_modules_core_always_on"', 'a core module cannot be off, even for the owner (CHECK)');

-- ===========================================================================
-- 2. Who may switch
-- ===========================================================================
create temp table sw (n int, who text, aal text, loc text, expect text, note text);
grant all on sw to public;
insert into sw values
  (1,  'anon',          'aal2', 'loc_a1', '42501 permission denied for function set_location_module', 'anon has no execute'),
  (2,  'service_role',  'aal2', 'loc_a1', '42501 not signed in', 'the server key without a user'),
  (3,  'u_staff_a1',    'aal2', 'loc_a1', '42501 not allowed', 'staff (locations_spaces view)'),
  (4,  'u_manager_a1',  'aal2', 'loc_a1', '42501 not allowed', 'a manager (locations_spaces edit)'),
  (5,  'u_locadmin_a1', 'aal2', 'loc_a2', '42501 not allowed', 'a location admin at another location'),
  (6,  'u_orgadmin_b',  'aal2', 'loc_a1', '42501 not allowed', 'another organization''s admin'),
  (7,  'u_orgadmin_a',  'aal1', 'loc_a1', '42501 not allowed', 'an org admin at aal1'),
  (8,  'u_noaccount',   'aal2', 'loc_a1', '42501 not allowed', 'a user with no account'),
  (9,  'u_orgadmin_a',  'aal2', 'nowhere', '42501 not allowed', 'an unknown location (same refusal)');
create temp table sw_got (n int, got text);
grant all on sw_got to public;
do $$
declare r record;
begin
  for r in select * from sw order by n loop
    perform pg_temp.act_as(r.who, r.aal);
    insert into sw_got values (r.n, pg_temp.fd(format('select public.set_location_module(%L, %L, false)', pg_temp.id(r.loc), 'tasks')));
  end loop;
  perform pg_temp.act_as('postgres');
end $$;
select is((select got from sw_got g where g.n = sw.n), sw.expect, 'set_location_module refused: ' || sw.note) from sw order by n;
select is((select count(*) from public.location_modules), 0::bigint, 'no switch row was written by the refused calls');

select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'tasks', false)$$), '42501 only an organization admin can turn a module off',
  'the location admin of A1 cannot turn tasks off at A1 (20261208000200 M2: only an organization admin turns a module off)');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'no_such_module', false)$$), '22023 unknown module', 'an unknown module is refused');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'tasks', null)$$), '22023 choose on or off', 'on or off must be given');
select is(pg_temp.fd(format('select public.set_location_module(%L, %L, false)', pg_temp.id('loc_a1'), k)), '22023 this module cannot be turned off',
  'the core module ' || k || ' cannot be turned off') from unnest(array['locations_spaces', 'people_roles', 'audit_log']) k;
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'audit_log', true)$$), 'ok', 'turning a core module on is fine (a no-op)');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'tasks', false)$$), 'ok', 'twin: the org admin turns tasks off at A1');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a2'), 'checklists', false)$$), 'ok', 'twin: an org admin switches at any location of the organization');
select pg_temp.act_as('postgres');
select results_eq($$select location_id, module_key, enabled, updated_by_person_id from public.location_modules where module_key in ('tasks', 'checklists') order by module_key$$,
  $$values (pg_temp.id('loc_a2'), 'checklists'::text, false, pg_temp.id('p_orgadmin_a')), (pg_temp.id('loc_a1'), 'tasks', false, pg_temp.id('p_orgadmin_a'))$$,
  'the switch rows: off, at the right location, with who changed them');

-- ===========================================================================
-- 3. Effect: off means none for tenants at that location; nothing else changes
-- ===========================================================================
insert into public.tasks (id, organization_id, location_id, title) values
  (pg_temp.id('t_a1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'A1 task'),
  (pg_temp.id('t_a2'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'A2 task');
select pg_temp.act_as('u_staff_a1');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks'), 'none'::public.permission_level, 'staff A1: tasks is none at A1 (off there)');
select is(public.has_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks', 'none'), true, 'but staff A1 is still a member at A1 (has_permission none stays true)');
select is(public.has_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks', 'view'), false, 'and has no view');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'communications'), 'edit'::public.permission_level, 'other modules at A1 are unchanged');
select is((select count(*) from public.tasks where id = pg_temp.id('t_a1')), 0::bigint, 'the A1 task is hidden from staff A1');
select is(pg_temp.fd($$select public.create_task(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'New')$$), '42501 not allowed', 'and staff A1 cannot create a task at A1');
select pg_temp.act_as('u_orgadmin_a');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks'), 'none'::public.permission_level, 'an org admin also gets none for tasks at A1');
select is(public.effective_permission(pg_temp.id('org_a'), null, 'tasks'), 'admin'::public.permission_level, 'organization scope (location null) is unchanged');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'tasks'), 'admin'::public.permission_level, 'and A2 is unchanged');
select is(public.person_effective_permission(pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'tasks'), 'none'::public.permission_level,
  'person_effective_permission agrees (staff A1 at A1: none)');
select is((select count(*) from public.tasks where id in (pg_temp.id('t_a1'), pg_temp.id('t_a2'))), 1::bigint, 'the org admin sees the A2 task, not the A1 task');
select pg_temp.act_as('u_staff_a2');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'checklists'), 'none'::public.permission_level, 'checklists off at A2: staff A2 gets none');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'tasks'), 'edit'::public.permission_level, 'staff A2 keeps tasks at A2');
select pg_temp.act_as('u_platform');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks'), 'admin'::public.permission_level, 'a platform admin keeps admin (the shortcut is unchanged)');
select pg_temp.act_as('postgres');
select is((select count(*) from public.tasks where id = pg_temp.id('t_a1')), 1::bigint, 'turning a module off deletes nothing');

-- the same call again changes nothing; turning it back on restores access
create temp table au0 as select count(*) as n from public.audit_log where table_name = 'location_modules';
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'tasks', false)$$), 'ok', 'switching off again is accepted');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log where table_name = 'location_modules'), (select n from au0), 'and writes nothing (no audit row)');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'tasks', true)$$), 'ok', 'the location admin turns tasks back on');
select pg_temp.act_as('u_staff_a1');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks'), 'edit'::public.permission_level, 'staff A1 has tasks edit at A1 again');
select is((select count(*) from public.tasks where id = pg_temp.id('t_a1')), 1::bigint, 'and sees the A1 task again');
select pg_temp.act_as('postgres');
select is((select enabled from public.location_modules where location_id = pg_temp.id('loc_a1') and module_key = 'tasks'), true, 'the row is kept, now on');

-- ===========================================================================
-- 4. Reads of the switch rows
-- ===========================================================================
create temp table rdm (who text, aal text, expect text, note text);
insert into rdm values
  ('u_staff_a1',    'aal2', '2/0', 'staff A1: the A1 rows (tasks, audit_log)'),
  ('u_staff_a2',    'aal2', '1/0', 'staff A2: the A2 row only'),
  ('u_orgadmin_a',  'aal2', '3/0', 'org admin A: every row of A'),
  ('u_orgadmin_b',  'aal2', '0/0', 'org admin B: nothing of A'),
  ('u_platform',    'aal2', '3/0', 'platform admin: all'),
  ('u_orgadmin_a',  'aal1', '0/0', 'org admin A at aal1: nothing'),
  ('u_noaccount',   'aal2', '0/0', 'no account: nothing'),
  ('anon',          'aal2', '-1/-1', 'anon: no privilege');
grant all on rdm to public;
create temp table rdm_got (who text, aal text, got text);
grant all on rdm_got to public;
do $$
declare r record;
begin
  for r in select * from rdm loop
    perform pg_temp.act_as(r.who, r.aal);
    insert into rdm_got values (r.who, r.aal, pg_temp.cnt('location_modules', format('organization_id = %L', pg_temp.id('org_a'))) || '/'
                                            || pg_temp.cnt('location_modules', format('organization_id = %L', pg_temp.id('org_b'))));
  end loop;
  perform pg_temp.act_as('postgres');
end $$;
select is((select g.got from rdm_got g where g.who = r.who and g.aal = r.aal), r.expect, 'location_modules reads: ' || r.note) from rdm r;

-- ===========================================================================
-- 5. Immutability, audit, write limit
-- ===========================================================================
select is(pg_temp.fd($$update public.location_modules set module_key = 'daily_log' where location_id = pg_temp.id('loc_a1') and module_key = 'tasks'$$),
  '23514 location_modules.module_key cannot be changed', 'the module of a switch row never changes (owner included)');
select is(pg_temp.fd($$update public.location_modules set location_id = pg_temp.id('loc_a2') where location_id = pg_temp.id('loc_a1') and module_key = 'tasks'$$),
  '23514 location_modules.location_id cannot be changed', 'nor its location');
select is((select count(*) from public.audit_log where table_name = 'location_modules' and actor_person_id = pg_temp.id('p_locadmin_a1')
           and location_id = pg_temp.id('loc_a1')), 2::bigint, 'each real change is audited with the actor (insert audit_log on, update tasks back on)');
select pg_temp.fill('module_switch', 'u_orgadmin_a');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'daily_log', false)$$), 'PT429 slow down', 'past the module_switch limit: PT429');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'daily_log', true)$$), 'ok', 'twin: another person is not limited');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
