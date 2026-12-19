-- Slice 4d (20261214000100_photos_and_incident_pdf): photos on incidents, accidents and work orders (reserve, upload
-- to the exact path, finish with the file checked, read, remove), the storage.objects policies of the two private
-- buckets, accident photos Restricted (accidents admins only, every open audited, a one-minute read pass), the
-- photo limits, the module switch, no direct writes, and record_incident_export.
-- Needs a storage schema (the Supabase stack, or the stub in scripts/db/local-supabase-shim.sql).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(116);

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
-- f: the value of a scalar statement as text ('null' for NULL), or 'SQLSTATE message' when it fails.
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
-- res: reserve a photo with a fresh submission id as the current role; remember its id and path under p_k.
-- Returns 'ok' or the error.
create function pg_temp.res(p_k text, p_fn text, p_item uuid, p_csid uuid default gen_random_uuid()) returns text
language plpgsql as $$
declare r record;
begin
  execute format('select * from public.%I(%L, %L)', p_fn, p_item, p_csid) into r;
  insert into ids values (p_k, r.photo_id) on conflict (k) do update set v = excluded.v;
  insert into paths values (p_k, r.storage_path) on conflict (k) do update set p = excluded.p;
  insert into ids values (p_k || '_csid', p_csid) on conflict (k) do update set v = excluded.v;
  return 'ok';
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.res(text, text, uuid, uuid) to public;
-- put: upload a file as the current role (an INSERT into storage.objects, as the Storage API does).
create function pg_temp.put(p_bucket text, p_name text, p_size bigint default 120000, p_mime text default 'image/jpeg')
returns text language plpgsql as $$
begin
  insert into storage.objects (bucket_id, name, metadata)
  values (p_bucket, p_name, jsonb_build_object('size', p_size, 'mimetype', p_mime));
  return 'ok';
exception when others then return sqlstate;
end $$;
-- sees: files of that name the current role can read; gone: files deleted by the current role.
create function pg_temp.sees(p_name text) returns bigint language sql as $$
  select count(*) from storage.objects o where o.name = p_name $$;
create function pg_temp.gone(p_name text) returns bigint language plpgsql as $$
declare n bigint;
begin
  -- Newer Supabase storage schemas refuse direct SQL deletes unless this is set (the Storage API sets it).
  perform set_config('storage.allow_delete_query', 'true', true);
  delete from storage.objects o where o.name = p_name;
  get diagnostics n = row_count;
  return n;
exception when insufficient_privilege then return -1;
end $$;
grant execute on function pg_temp.put(text, text, bigint, text), pg_temp.sees(text), pg_temp.gone(text) to public;
create function pg_temp.fill(p_action text, p_user text) returns bigint language sql as $$
  select count(public.consume_rate_limit('write.' || p_action, pg_temp.id(p_user)::text, w.max_hits, w.window_seconds))
  from private.write_limits() w cross join generate_series(1, w.max_hits) where w.action = p_action $$;
create function pg_temp.lk(p_org text, p_kind text, p_key text) returns uuid language sql stable security definer set search_path = '' as $$
  select k.id from public.incident_lookups k where k.organization_id = pg_temp.id(p_org) and k.kind = p_kind and k.key = p_key $$;
grant execute on function pg_temp.lk(text, text, text) to public;
-- audits: audit_log 'view' rows about a report (owner's rights).
create function pg_temp.audits(p_incident uuid, p_what text) returns bigint language sql stable security definer set search_path = '' as $$
  select count(*) from public.audit_log a where a.action = 'view' and a.table_name = 'incidents' and a.row_id = p_incident::text
    and (a.new_row ->> 'viewed' = p_what or a.new_row ->> 'exported' = p_what) $$;
grant execute on function pg_temp.audits(uuid, text) to public;
create function pg_temp.module(p_loc text, p_module text, p_on boolean) returns void language sql as $$
  insert into public.location_modules (organization_id, location_id, module_key, enabled)
  select l.organization_id, l.id, p_module, p_on from public.locations l where l.id = pg_temp.id(p_loc)
  on conflict (location_id, module_key) do update set enabled = excluded.enabled $$;

-- Who is who at A1 (seeded defaults plus overrides):
--   staff A1     incidents edit, accidents edit (raised from none), maintenance edit: the reporter and a work order owner
--   manager A1   incidents admin, accidents view (override), maintenance admin
--   loc admin A1 incidents admin, accidents edit (override): NOT an accidents admin
--   org admin A  accidents admin (org scope)
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'accidents', 'edit'),
  (pg_temp.id('org_a'), pg_temp.id('p_locadmin_a1'), pg_temp.id('loc_a1'), 'accidents', 'edit'),
  (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), 'accidents', 'view');

select ok(to_regclass('storage.objects') is not null, '(setup) a storage schema is present');
select is((select count(*) from storage.buckets b where b.id in ('incident-photos', 'work-order-photos') and b.public = false),
  2::bigint, 'two private buckets: incident-photos and work-order-photos');

-- Reports by staff A1: an incident and an accident.
select pg_temp.act_as('u_staff_a1');
insert into ids values ('inc', pg_temp.f(format('select public.submit_incident(%L, now() - interval %L, %L, %L, %L, %L)',
  pg_temp.id('loc_a1'), '10 minutes', pg_temp.lk('org_a', 'incident_type', 'property_damage'), pg_temp.lk('org_a', 'severity', 'low'),
  'Loose tile by the pool', gen_random_uuid()))::uuid);
insert into ids values ('acc', pg_temp.f(format('select public.submit_accident(%L, now() - interval %L, %L, %L, %L)',
  pg_temp.id('loc_a1'), '10 minutes', 'Fell near the pool',
  '{"injured_name":"Pat Doe","injured_age":34,"is_minor":false,"body_parts":["knee_left"],"injury_types":["bruise"],"treatment_level":"first_aid","description":"Slipped on the wet deck"}',
  gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select ok(pg_temp.gid('inc') is not null and pg_temp.gid('acc') is not null, '(setup) staff A1 reported an incident and an accident');

-- ===========================================================================
-- 1. Reserve (begin_incident_photo)
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.res('i1', 'begin_incident_photo', pg_temp.gid('inc')), 'ok', 'the reporter reserves a photo of their incident');
select is(pg_temp.gp('i1'), pg_temp.id('org_a')::text || '/' || pg_temp.gid('inc')::text || '/' || pg_temp.gid('i1')::text || '.jpg',
  'the path is <organization>/<report>/<photo>.jpg');
select is(pg_temp.f(format('select photo_id from public.begin_incident_photo(%L, %L)', pg_temp.gid('inc'), pg_temp.gid('i1_csid'))),
  pg_temp.gid('i1')::text, 'the same submission id again returns the same reservation');
select is(pg_temp.cnt('incident_photos', format('id = %L', pg_temp.gid('i1'))), 1::bigint, 'the uploader sees their reserved photo');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('incident_photos', format('id = %L', pg_temp.gid('i1'))), 0::bigint, 'an incidents admin does not see a reservation that is not finished');
select is(pg_temp.res('m1', 'begin_incident_photo', pg_temp.gid('inc')), 'ok', 'an incidents admin at the location may add a photo');
select is(pg_temp.f(format('select photo_id from public.begin_incident_photo(%L, %L)', pg_temp.gid('inc'), pg_temp.gid('i1_csid'))) not in (pg_temp.gid('i1')::text),
  true, 'another person sending the same submission id gets their own reservation, never the first one');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.res('x', 'begin_incident_photo', pg_temp.gid('inc')), '42501 not allowed', 'staff of another location: refused');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.res('x', 'begin_incident_photo', pg_temp.gid('inc')), '42501 not allowed', 'another organization: refused');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.res('x', 'begin_incident_photo', pg_temp.gid('inc')), '42501 not allowed', 'signed in with no account: refused');
select pg_temp.act_as('anon');
select is(pg_temp.res('x', 'begin_incident_photo', pg_temp.gid('inc')), '42501 permission denied for function begin_incident_photo', 'anon cannot call it');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select photo_id from public.begin_incident_photo(%L, null)', pg_temp.gid('inc'))),
  '22023 a submission id is required', 'a submission id is required');
select is(pg_temp.res('x', 'begin_incident_photo', gen_random_uuid()), '42501 not allowed', 'an unknown report: refused');

-- ===========================================================================
-- 2. Upload (storage.objects INSERT policy) and finish
-- ===========================================================================
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('i1'))), '22023 the photo did not arrive',
  'finishing before the file is uploaded: refused');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.put('incident-photos', pg_temp.gp('i1')), '42501', 'nobody else may upload to a reserved path');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.put('incident-photos', pg_temp.id('org_a')::text || '/' || pg_temp.gid('inc')::text || '/' || gen_random_uuid()::text || '.jpg'),
  '42501', 'the reporter may not upload to a path they did not reserve');
select is(pg_temp.put('work-order-photos', pg_temp.gp('i1')), '42501', 'nor to the reserved path in the other bucket');
select is(pg_temp.put('incident-photos', pg_temp.gp('i1')), 'ok', 'the uploader uploads to the reserved path');
select is(pg_temp.put('incident-photos', pg_temp.gp('i1')), '23505', 'a second upload to the same path fails (no overwrite)');
select is(pg_temp.affected(format('update storage.objects set metadata = %L where name = %L', '{"size":1}', pg_temp.gp('i1'))),
  0::bigint, 'nobody may change an uploaded file (no UPDATE policy)');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('i1'))), '42501 not allowed', 'only the uploader finishes it');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('i1'))), '', 'the uploader finishes it');
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('i1'))), '', 'finishing again changes nothing');
select pg_temp.act_as('postgres');
select is((select status || ' ' || byte_size from public.incident_photos where id = pg_temp.gid('i1')), 'ready 120000',
  'the photo is ready with the file''s size');
select is(pg_temp.put('incident-photos', pg_temp.gp('i1') || 'x'), 'ok', '(setup, owner) a stray file');

-- A file that is not a JPEG, or is too big, is refused at finish.
select pg_temp.act_as('u_staff_a1');
select (pg_temp.res('png', 'begin_incident_photo', pg_temp.gid('inc'))) is not null as setup;
select (pg_temp.put('incident-photos', pg_temp.gp('png'), 5000, 'image/png')) is not null as setup;
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('png'))), '22023 a photo must be a JPEG of at most 2 MB',
  'a PNG is refused');
select (pg_temp.res('big', 'begin_incident_photo', pg_temp.gid('inc'))) is not null as setup;
select (pg_temp.put('incident-photos', pg_temp.gp('big'), 2097153)) is not null as setup;
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('big'))), '22023 a photo must be a JPEG of at most 2 MB',
  'a file over 2 MB is refused');

-- A reservation lasts 15 minutes.
select (pg_temp.res('old', 'begin_incident_photo', pg_temp.gid('inc'))) is not null as setup;
select pg_temp.act_as('postgres');
set session_replication_role = replica;
update public.incident_photos set created_at = now() - interval '16 minutes' where id = pg_temp.gid('old');
set session_replication_role = origin;
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.put('incident-photos', pg_temp.gp('old')), '42501', 'an expired reservation cannot be uploaded to');
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('old'))), '22023 this upload took too long; add the photo again',
  'nor finished');
select is(pg_temp.f(format('select photo_id from public.begin_incident_photo(%L, %L)', pg_temp.gid('inc'), pg_temp.gid('old_csid'))),
  '22023 this upload took too long; add the photo again', 'nor handed out again by a replay');

-- ===========================================================================
-- 3. Reading an incident photo
-- ===========================================================================
select is(pg_temp.sees(pg_temp.gp('i1')), 1::bigint, 'the reporter reads the file');
select is(pg_temp.f(format('select public.open_incident_photo(%L)', pg_temp.gid('i1'))), pg_temp.gp('i1'), 'the reporter opens it');
select is(pg_temp.sees(pg_temp.gp('i1') || 'x'), 0::bigint, 'a file with no photo row is read by nobody');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.sees(pg_temp.gp('i1')), 1::bigint, 'an incidents admin reads the file');
select is(pg_temp.cnt('incident_photos', format('id = %L', pg_temp.gid('i1'))), 1::bigint, 'and sees the finished photo');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.sees(pg_temp.gp('i1')), 0::bigint, 'staff of another location cannot read the file');
select is(pg_temp.cnt('incident_photos'), 0::bigint, 'nor see any photo row');
select is(pg_temp.f(format('select public.open_incident_photo(%L)', pg_temp.gid('i1'))), '42501 not allowed', 'nor open it');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.sees(pg_temp.gp('i1')), 0::bigint, 'another organization cannot read the file');
select pg_temp.act_as('anon');
select is(pg_temp.sees(pg_temp.gp('i1')), 0::bigint, 'anon cannot read the file');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.open_incident_photo(%L)', pg_temp.gid('png'))), '42501 not allowed', 'a photo that is not finished cannot be opened');
-- A file replaced after it was finished (as Storage would, for an upsert through a signed upload URL) is read by nobody.
select is(pg_temp.res('rep', 'begin_incident_photo', pg_temp.gid('inc')), 'ok', '(setup) another photo');
select is(pg_temp.put('incident-photos', pg_temp.gp('rep')), 'ok', '(setup) uploaded');
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('rep'))), '', '(setup) finished');
select is(pg_temp.sees(pg_temp.gp('rep')), 1::bigint, '(setup) readable');
select pg_temp.act_as('postgres');
update storage.objects set metadata = '{"size": 120000, "mimetype": "image/jpeg", "eTag": "\"other\""}' where name = pg_temp.gp('rep');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.sees(pg_temp.gp('rep')), 0::bigint, 'a file replaced after finish is read by nobody');
select is(pg_temp.f(format('select public.open_incident_photo(%L)', pg_temp.gid('rep'))), '22023 this photo has changed since it was added',
  'and cannot be opened');
select pg_temp.act_as('u_staff_a1');

-- Direct writes are refused.
select is(pg_temp.try(format('insert into public.incident_photos (organization_id, location_id, incident_id, incident_kind, storage_path, uploaded_by_person_id, client_submission_id) values (%L, %L, %L, %L, %L, %L, gen_random_uuid())',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('inc'), 'incident', 'x', pg_temp.id('p_staff_a1'))), '42501', 'no direct insert');
select is(pg_temp.affected(format('update public.incident_photos set status = %L where id = %L', 'ready', pg_temp.gid('png'))), -1::bigint, 'no direct update');
select is(pg_temp.affected(format('delete from public.incident_photos where id = %L', pg_temp.gid('i1'))), -1::bigint, 'no direct delete');

-- ===========================================================================
-- 4. Accident photos: Restricted
-- ===========================================================================
select is(pg_temp.res('a1', 'begin_incident_photo', pg_temp.gid('acc')), 'ok', 'the reporter may add a photo to their accident report');
select is(pg_temp.put('incident-photos', pg_temp.gp('a1')), 'ok', 'and upload it');
select is(pg_temp.f(format('select public.finish_incident_photo(%L)', pg_temp.gid('a1'))), '', 'and finish it');
select is(pg_temp.cnt('incident_photos', format('id = %L', pg_temp.gid('a1'))), 1::bigint, 'the reporter sees that they sent it');
select is(pg_temp.sees(pg_temp.gp('a1')), 0::bigint, 'but never reads the file again');
select is(pg_temp.f(format('select public.open_incident_photo(%L)', pg_temp.gid('a1'))), '42501 not allowed', 'nor opens it');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.cnt('incident_photos', format('id = %L', pg_temp.gid('a1'))), 0::bigint, 'an incidents admin who is not an accidents admin sees no accident photo');
select is(pg_temp.f(format('select public.open_incident_photo(%L)', pg_temp.gid('a1'))), '42501 not allowed', 'nor opens one');
select is(pg_temp.res('x', 'begin_incident_photo', pg_temp.gid('acc')), '42501 not allowed', 'nor adds one to someone else''s accident');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('incident_photos', format('id = %L', pg_temp.gid('a1'))), 0::bigint, 'accidents view: no accident photo');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('incident_photos', format('id = %L', pg_temp.gid('a1'))), 1::bigint, 'an accidents admin sees the accident photo');
select is(pg_temp.sees(pg_temp.gp('a1')), 0::bigint, 'but cannot read the file without an audited open');
select is(pg_temp.audits(pg_temp.gid('acc'), 'incident_photo'), 0::bigint, '(no open yet)');
select is(pg_temp.f(format('select public.open_incident_photo(%L)', pg_temp.gid('a1'))), pg_temp.gp('a1'), 'the accidents admin opens it');
select is(pg_temp.audits(pg_temp.gid('acc'), 'incident_photo'), 1::bigint, 'the open wrote one audit row');
select is(pg_temp.sees(pg_temp.gp('a1')), 1::bigint, 'and the file can be read now');
select is((select count(*) from public.audit_log a where a.row_id = pg_temp.gid('acc')::text and a.action = 'view'
           and a.new_row ->> 'photo_id' = pg_temp.gid('a1')::text and a.new_row - 'photo_id' = '{"kind":"accident","viewed":"incident_photo"}'::jsonb),
  1::bigint, 'the audit row names the report and the photo, nothing else');
select pg_temp.act_as('postgres');
update private.incident_photo_view_grants set expires_at = now() - interval '1 second';
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.sees(pg_temp.gp('a1')), 0::bigint, 'the read pass ends after a minute');
select pg_temp.act_as('u_locadmin_a1');
select is((select count(*) from public.audit_log where table_name = 'incident_photos' and new_row ->> 'incident_id' = pg_temp.gid('acc')::text),
  0::bigint, 'audit rows of accident photos are hidden from a non-accidents admin');
select is((select count(*) from public.audit_log where table_name = 'incident_photos' and new_row ->> 'incident_id' = pg_temp.gid('inc')::text) > 0,
  true, 'audit rows of incident photos are not');

-- ===========================================================================
-- 5. Remove
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.remove_incident_photo(%L)', pg_temp.gid('i1'))), '42501 not allowed', 'the reporter cannot remove a photo');
select is(pg_temp.gone(pg_temp.gp('i1')), 0::bigint, 'nor delete the file');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.gone(pg_temp.gp('i1')), 0::bigint, 'an incidents admin cannot delete a file before removing its photo');
select is(pg_temp.f(format('select public.remove_incident_photo(%L)', pg_temp.gid('i1'))), pg_temp.gp('i1'), 'an incidents admin removes it');
select is(pg_temp.f(format('select public.remove_incident_photo(%L)', pg_temp.gid('i1'))), pg_temp.gp('i1'), 'removing again returns the path');
select is(pg_temp.gone(pg_temp.gp('i1')), 1::bigint, 'and then deletes the file');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('incident_photos', format('id = %L', pg_temp.gid('i1'))), 0::bigint, 'a removed photo is shown to nobody');
select pg_temp.act_as('postgres');
select is((select removed_by_person_id from public.incident_photos where id = pg_temp.gid('i1')), pg_temp.id('p_manager_a1'),
  'the row stays, with who removed it');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f(format('select public.remove_incident_photo(%L)', pg_temp.gid('a1'))), '42501 not allowed', 'accidents view cannot remove an accident photo');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select public.remove_incident_photo(%L)', pg_temp.gid('a1'))), pg_temp.gp('a1'), 'an accidents admin removes an accident photo');
select is(pg_temp.audits(pg_temp.gid('acc'), 'incident_photo'), 2::bigint, 'removing an accident photo is audited like an open');
select is(pg_temp.gone(pg_temp.gp('a1')), 1::bigint, 'and the remover deletes its file');
select pg_temp.act_as('postgres');
update private.incident_photo_view_grants set expires_at = now() - interval '1 second';
insert into storage.objects (bucket_id, name, metadata) values ('incident-photos', pg_temp.gp('a1'), '{"size": 120000, "mimetype": "image/jpeg"}');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.sees(pg_temp.gp('a1')), 0::bigint, 'without a live pass, the remover of an accident photo cannot read its file');

-- ===========================================================================
-- 6. Limits, archived reports, the module switch
-- ===========================================================================
select pg_temp.act_as('postgres');
insert into public.incident_photos (organization_id, location_id, incident_id, incident_kind, storage_path, uploaded_by_person_id, client_submission_id, id)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('inc'), 'incident',
       pg_temp.id('org_a')::text || '/' || pg_temp.gid('inc')::text || '/' || x.id::text || '.jpg', pg_temp.id('p_manager_a1'), gen_random_uuid(), x.id
from (select gen_random_uuid() as id from generate_series(1, 10 - (select count(*)::int from public.incident_photos where incident_id = pg_temp.gid('inc')
        and (status = 'ready' or (status = 'pending' and created_at > now() - interval '15 minutes'))))) x;
select is((select count(*) from public.incident_photos where incident_id = pg_temp.gid('inc')
           and (status = 'ready' or (status = 'pending' and created_at > now() - interval '15 minutes'))), 10::bigint, '(setup) 10 photos on the incident');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.res('x', 'begin_incident_photo', pg_temp.gid('inc')), '22023 this report has 10 photos already', 'at most 10 photos per report');
select is(pg_temp.f(format('select photo_id from public.begin_incident_photo(%L, %L)', pg_temp.gid('inc'), pg_temp.gid('png_csid'))),
  pg_temp.gid('png')::text, 'a replay still answers');
select pg_temp.act_as('postgres');
select (pg_temp.fill('photo_add', 'u_staff_a1')) is not null as setup;
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.res('x', 'begin_incident_photo', pg_temp.gid('acc')), 'PT429 slow down', 'the photo_add write limit');
select pg_temp.act_as('postgres');
delete from private.rate_limit_counters;
update public.incidents set status = 'archived', status_changed_at = now(), status_changed_by_person_id = pg_temp.id('p_orgadmin_a')
where id = pg_temp.gid('acc');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.res('x', 'begin_incident_photo', pg_temp.gid('acc')), '42501 not allowed', 'no photo on an archived report');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'incidents', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.sees(pg_temp.gp('png')), 1::bigint, '(own unfinished upload is readable to its uploader)');
select is(pg_temp.cnt('incident_photos', format('id = %L', pg_temp.gid('png'))), 0::bigint, 'incidents switched off: the uploader sees none of their photos');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.res('x', 'begin_incident_photo', pg_temp.gid('inc')), '42501 not allowed', 'incidents switched off: no photo');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'incidents', true);

-- ===========================================================================
-- 7. PDF export audit (record_incident_export)
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.record_incident_export(%L)', pg_temp.gid('inc'))), '42501 not allowed', 'the reporter cannot export');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f(format('select public.record_incident_export(%L)', pg_temp.gid('inc'))), '', 'an incidents admin exports an incident');
select is(pg_temp.audits(pg_temp.gid('inc'), 'pdf'), 1::bigint, 'one audit row for the export');
select is(pg_temp.f(format('select public.record_incident_export(%L)', pg_temp.gid('acc'))), '42501 not allowed', 'accidents view cannot export an accident');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select public.record_incident_export(%L)', pg_temp.gid('acc'))), '', 'an accidents admin exports an accident');
select is(pg_temp.audits(pg_temp.gid('acc'), 'pdf'), 1::bigint, 'one audit row for that export');

-- ===========================================================================
-- 8. Work order photos
-- ===========================================================================
select pg_temp.act_as('postgres');
insert into public.work_orders (id, organization_id, location_id, source, title, assigned_person_id) values
  (pg_temp.id('wo1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'manual', 'Fix the pool gate', pg_temp.id('p_staff_a1')),
  (pg_temp.id('wo2'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'manual', 'Paint the lobby', null);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.res('w1', 'begin_work_order_photo', pg_temp.id('wo1')), 'ok', 'the owner of a work order adds a photo');
select is(pg_temp.res('x', 'begin_work_order_photo', pg_temp.id('wo2')), '42501 not allowed', 'not to a work order they do not own');
select is(pg_temp.put('incident-photos', pg_temp.gp('w1')), '42501', 'a work order path cannot go in the incident bucket');
select is(pg_temp.put('work-order-photos', pg_temp.gp('w1')), 'ok', 'it uploads to the work order bucket');
select is(pg_temp.f(format('select public.finish_work_order_photo(%L)', pg_temp.id('wo1'))), '42501 not allowed', 'finish takes a photo id');
select is(pg_temp.f(format('select public.finish_work_order_photo(%L)', pg_temp.gid('w1'))), '', 'the owner finishes it');
select is(pg_temp.sees(pg_temp.gp('w1')), 1::bigint, 'the owner reads the file');
select is(pg_temp.f(format('select public.remove_work_order_photo(%L)', pg_temp.gid('w1'))), '42501 not allowed', 'the owner cannot remove it');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.sees(pg_temp.gp('w1')), 0::bigint, 'staff of another location cannot read it');
select is(pg_temp.f(format('select public.open_work_order_photo(%L)', pg_temp.gid('w1'))), '42501 not allowed', 'nor open it');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f(format('select public.open_work_order_photo(%L)', pg_temp.gid('w1'))), pg_temp.gp('w1'), 'a maintenance admin opens it');
select is(pg_temp.res('w2', 'begin_work_order_photo', pg_temp.id('wo2')), 'ok', 'a maintenance admin adds a photo to any work order there');
select is(pg_temp.f(format('select public.remove_work_order_photo(%L)', pg_temp.gid('w1'))), pg_temp.gp('w1'), 'a maintenance admin removes one');
select is(pg_temp.gone(pg_temp.gp('w1')), 1::bigint, 'and deletes its file');
select pg_temp.act_as('postgres');
update public.work_orders set status = 'cancelled', cancelled_at = now() where id = pg_temp.id('wo1');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.res('x', 'begin_work_order_photo', pg_temp.id('wo1')), '42501 not allowed', 'no photo on a cancelled work order');
select is(pg_temp.cnt('work_order_photos', format('id = %L', pg_temp.gid('w1'))), 0::bigint, 'a removed work order photo is shown to nobody');

select * from finish();
rollback;
