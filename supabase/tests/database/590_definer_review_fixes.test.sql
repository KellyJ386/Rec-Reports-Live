-- Function review fixes (20261221000200_definer_review_fixes): Restricted accident data needs two-step sign-in
-- (aal2) whatever the role's rank (M1), the photo finish checks before it locks (L1), and the write limits on
-- update_own_profile (L2) and create_person_with_assignment (L3).
-- Needs a storage schema (the Supabase stack, or the stub in scripts/db/local-supabase-shim.sql).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(33);

-- Independent of supabase/seed.sql: clear the business rows a seeded database may hold that this file counts.
set session_replication_role = replica;
delete from public.work_order_photos;
delete from public.incident_photos;
delete from public.work_order_updates;
delete from public.work_orders;
delete from public.maintenance_requests;
delete from public.incident_history;
delete from public.incident_sensitive_details;
delete from public.incident_parties;
delete from public.incidents;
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

-- Helpers (this file only).
create function pg_temp.f(p_sql text) returns text language plpgsql as $$
declare r text;
begin
  execute p_sql into r;
  return coalesce(r, 'null');
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.f(text) to public;
create temp table ids (k text primary key, v uuid);
create temp table paths (k text primary key, p text);
grant all on ids, paths to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $$ select v from ids where k = p_k $$;
create function pg_temp.gp(p_k text) returns text language sql stable as $$ select p from paths where k = p_k $$;
grant execute on function pg_temp.gid(text), pg_temp.gp(text) to public;
create function pg_temp.res(p_k text, p_fn text, p_item uuid, p_csid uuid default gen_random_uuid()) returns text
language plpgsql as $$
declare r record;
begin
  execute format('select * from public.%I(%L, %L)', p_fn, p_item, p_csid) into r;
  insert into ids values (p_k, r.photo_id) on conflict (k) do update set v = excluded.v;
  insert into paths values (p_k, r.storage_path) on conflict (k) do update set p = excluded.p;
  return 'ok';
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.res(text, text, uuid, uuid) to public;
create function pg_temp.put(p_bucket text, p_name text, p_size bigint default 120000, p_mime text default 'image/jpeg')
returns text language plpgsql as $$
begin
  insert into storage.objects (bucket_id, name, metadata)
  values (p_bucket, p_name, jsonb_build_object('size', p_size, 'mimetype', p_mime));
  return 'ok';
exception when others then return sqlstate;
end $$;
grant execute on function pg_temp.put(text, text, bigint, text) to public;
create function pg_temp.fill(p_action text, p_user text) returns bigint language sql as $$
  select count(public.consume_rate_limit('write.' || p_action, pg_temp.id(p_user)::text, w.max_hits, w.window_seconds))
  from private.write_limits() w cross join generate_series(1, w.max_hits) where w.action = p_action $$;
create function pg_temp.lk(p_org text, p_kind text, p_key text) returns uuid language sql stable security definer set search_path = '' as $$
  select k.id from public.incident_lookups k where k.organization_id = pg_temp.id(p_org) and k.kind = p_kind and k.key = p_key $$;
grant execute on function pg_temp.lk(text, text, text) to public;
-- views: audit_log 'view' rows about a report (owner's rights).
create function pg_temp.views(p_incident uuid) returns bigint language sql stable security definer set search_path = '' as $$
  select count(*) from public.audit_log a where a.action = 'view' and a.table_name = 'incidents' and a.row_id = p_incident::text $$;
grant execute on function pg_temp.views(uuid) to public;
create function pg_temp.passes() returns bigint language sql stable security definer set search_path = '' as $$
  select count(*) from private.incident_photo_view_grants $$;
grant execute on function pg_temp.passes() to public;

-- Staff A1 reports (accidents edit). Manager A1 (rank 50, below the admin tier) gets an accidents = admin override:
-- the case the review found, where rank alone did not ask for two-step sign-in.
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'accidents', 'edit'),
  (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), 'accidents', 'admin');

select pg_temp.act_as('u_staff_a1');
insert into ids values ('inc', pg_temp.f(format('select public.submit_incident(%L, now() - interval %L, %L, %L, %L, %L)',
  pg_temp.id('loc_a1'), '10 minutes', pg_temp.lk('org_a', 'incident_type', 'property_damage'), pg_temp.lk('org_a', 'severity', 'low'),
  'Loose tile by the pool', gen_random_uuid()))::uuid);
insert into ids values ('acc', pg_temp.f(format('select public.submit_accident(%L, now() - interval %L, %L, %L, %L)',
  pg_temp.id('loc_a1'), '10 minutes', 'Fell near the pool',
  '{"injured_name":"Pat Doe","injured_age":34,"is_minor":false,"body_parts":["knee_left"],"injury_types":["bruise"],"treatment_level":"first_aid","description":"Slipped on the wet deck"}',
  gen_random_uuid()))::uuid);
select (pg_temp.res('a1', 'begin_incident_photo', pg_temp.gid('acc'))) is not null as setup;
select (pg_temp.put('incident-photos', pg_temp.gp('a1'))) is not null as setup;
select pg_temp.act_as('postgres');
select ok(pg_temp.gid('inc') is not null and pg_temp.gid('acc') is not null and pg_temp.gid('a1') is not null,
  '(setup) staff A1 reported an incident and an accident, and reserved and uploaded an accident photo');

-- ===========================================================================
-- L1. finish_incident_photo checks the uploader before it locks
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('a1'))), '42501 not allowed', 'someone else cannot finish the photo');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('a1'))), '42501 not allowed', 'nor another organization');
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', gen_random_uuid())), '42501 not allowed', 'an unknown id gets the same answer');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('a1'))), '', 'the uploader finishes it');
select pg_temp.act_as('postgres');
select is((select status from public.incident_photos where id = pg_temp.gid('a1')), 'ready', 'the photo is ready');
select is(pg_temp.views(pg_temp.gid('acc')), 0::bigint, '(setup) no view rows yet');

-- ===========================================================================
-- M1. Restricted accident data at aal1 (rank below the admin tier, admin by override)
-- ===========================================================================
select pg_temp.act_as('u_manager_a1', 'aal1');
select is(pg_temp.f(format('select count(*) from public.get_accident_details(%L)', pg_temp.gid('acc'))), '42501 not allowed',
  'aal1: get_accident_details is refused for an accidents admin by override');
select is(pg_temp.f(format('select public.open_incident_photo(%L)', pg_temp.gid('a1'))), '42501 not allowed',
  'aal1: an accident photo cannot be opened');
select is(pg_temp.f(format('select public.record_incident_export(%L)', pg_temp.gid('acc'))), '42501 not allowed',
  'aal1: an accident PDF cannot be recorded');
select is(pg_temp.f(format('select public.remove_incident_photo(%L)', pg_temp.gid('a1'))), '42501 not allowed',
  'aal1: an accident photo cannot be removed');
select pg_temp.act_as('u_manager_a1', 'none');
select is(pg_temp.f(format('select count(*) from public.get_accident_details(%L)', pg_temp.gid('acc'))), '42501 not allowed',
  'a JWT with no aal claim counts as aal1');
select pg_temp.act_as('postgres');
select is(pg_temp.views(pg_temp.gid('acc')), 0::bigint, 'nothing refused wrote a view row');
select is(pg_temp.passes(), 0::bigint, 'nor a read pass');
select is((select status from public.incident_photos where id = pg_temp.gid('a1')), 'ready', 'and the photo was not removed');

select pg_temp.act_as('u_manager_a1', 'aal1');
select is(pg_temp.f(format('select public.record_incident_export(%L)', pg_temp.gid('inc'))), '',
  'aal1: an incident (not an accident) PDF is still recorded for an incidents admin');
select pg_temp.act_as('u_staff_a1', 'aal1');
select is(pg_temp.f(format('select count(*) from public.get_accident_details(%L)', pg_temp.gid('acc'))), '42501 not allowed',
  'the reporter still cannot read the injury details');

select pg_temp.act_as('u_manager_a1', 'aal2');
select is(pg_temp.f(format('select count(*) from public.get_accident_details(%L)', pg_temp.gid('acc'))), '1',
  'aal2: the same person reads the injury details');
select is(pg_temp.f(format('select public.open_incident_photo(%L)', pg_temp.gid('a1'))), pg_temp.gp('a1'), 'aal2: opens the photo');
select is(pg_temp.f(format('select public.record_incident_export(%L)', pg_temp.gid('acc'))), '', 'aal2: records the PDF');
select pg_temp.act_as('postgres');
select is(pg_temp.views(pg_temp.gid('acc')), 3::bigint, 'each of the three wrote one view row');
select is(pg_temp.passes(), 1::bigint, 'the open gave one read pass');

select pg_temp.act_as('u_orgadmin_a', 'aal2');
select is(pg_temp.f(format('select count(*) from public.get_accident_details(%L)', pg_temp.gid('acc'))), '1',
  'the organization admin at aal2 still reads them');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.f(format('select count(*) from public.get_accident_details(%L)', pg_temp.gid('acc'))), '42501 not allowed',
  'and not at aal1');
select pg_temp.act_as('u_platform', 'aal2');
select is(pg_temp.f(format('select count(*) from public.get_accident_details(%L)', pg_temp.gid('acc'))), '1',
  'a platform admin at aal2 reads them');
select pg_temp.act_as('u_manager_a1', 'aal2');
select is(pg_temp.f(format('select public.remove_incident_photo(%L)', pg_temp.gid('a1'))), pg_temp.gp('a1'),
  'aal2: the accidents admin removes the photo');

-- ===========================================================================
-- L2, L3. Write limits
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.update_own_profile(%L, %L, null)', pg_temp.id('org_a'), 'Sam')), pg_temp.id('p_staff_a1')::text,
  'update_own_profile works under the limit');
select pg_temp.act_as('postgres');
select is(pg_temp.fill('profile_edit', 'u_staff_a1'), 30::bigint, '(setup) profile_edit used up (30 per 10 minutes)');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.update_own_profile(%L, %L, null)', pg_temp.id('org_a'), 'Sammy')), 'PT429 slow down',
  'then update_own_profile is refused with PT429');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.f(format('select public.update_own_profile(%L, %L, null)', pg_temp.id('org_a'), 'Ari')), pg_temp.id('p_staff_a2')::text,
  'the limit is per person');

select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f(format('select public.create_person_with_assignment(%L, %L, %L, %L, %L) is not null',
  pg_temp.id('org_a'), 'New', 'Hire', pg_temp.sys_role('staff'), pg_temp.id('loc_a1'))), 'true',
  'create_person_with_assignment works under the limit');
select pg_temp.act_as('postgres');
select is(pg_temp.fill('person_create', 'u_locadmin_a1'), 60::bigint, '(setup) person_create used up (60 per 10 minutes)');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f(format('select public.create_person_with_assignment(%L, %L, %L, %L, %L)',
  pg_temp.id('org_a'), 'Other', 'Hire', pg_temp.sys_role('staff'), pg_temp.id('loc_a1'))), 'PT429 slow down',
  'then it is refused with PT429');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
