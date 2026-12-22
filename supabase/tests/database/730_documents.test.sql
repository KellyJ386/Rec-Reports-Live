-- Slice 7c (20261222000300_documents): document categories (seeded), documents and their append-only versions (reserve,
-- upload to the exact path, finish with the file checked for type, size and eTag, read, replace), the storage.objects
-- policies of the private documents bucket, who reads what (audience everyone / admins, old versions and archived
-- documents for documents admins only, organization-wide documents), the module switch, the write limits, and the
-- expiry reminder sweep (steps, once per document, date and step, the hourly cap, recipients from the current state).
-- Needs a storage schema (the Supabase stack, or the stub in scripts/db/local-supabase-shim.sql).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(137);

-- Independent of supabase/seed.sql: clear the rows a seeded database may hold that this file counts.
set session_replication_role = replica;
delete from private.document_expiry_reminders;
delete from public.document_versions;
delete from public.documents;
set session_replication_role = origin;
delete from private.rate_limit_counters;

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
create function pg_temp.cat(p_org text, p_key text) returns uuid language sql stable security definer set search_path = '' as $$
  select c.id from public.document_categories c where c.organization_id = pg_temp.id(p_org) and c.key = p_key $$;
grant execute on function pg_temp.cat(text, text) to public;
create function pg_temp.loc_today(p_loc text) returns date language sql stable security definer set search_path = '' as $$
  select (now() at time zone l.timezone)::date from public.locations l where l.id = pg_temp.id(p_loc) $$;
create function pg_temp.org_today(p_org text) returns date language sql stable security definer set search_path = '' as $$
  select private.organization_today(pg_temp.id(p_org)) $$;
grant execute on function pg_temp.loc_today(text), pg_temp.org_today(text) to public;
-- doc: create a document as the current role; remember it under p_k. 'ok' or the error.
create function pg_temp.doc(p_k text, p_org text, p_loc text, p_cat text, p_title text, p_audience text default 'everyone',
                            p_expires date default null, p_csid uuid default gen_random_uuid()) returns text language plpgsql as $$
declare r uuid;
begin
  r := public.create_document(pg_temp.id(p_org), case when p_loc is null then null else pg_temp.id(p_loc) end,
                              pg_temp.cat(p_org, p_cat), p_title, null, p_audience, p_expires, p_csid);
  insert into ids values (p_k, r) on conflict (k) do update set v = excluded.v;
  insert into ids values (p_k || '_csid', p_csid) on conflict (k) do update set v = excluded.v;
  return 'ok';
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.doc(text, text, text, text, text, text, date, uuid) to public;
-- res: reserve a version as the current role; remember its id and path under p_k. 'ok' or the error.
create function pg_temp.res(p_k text, p_doc uuid, p_mime text default 'application/pdf', p_size int default 120000,
                            p_name text default 'Safety plan.pdf', p_csid uuid default gen_random_uuid()) returns text language plpgsql as $$
declare r record;
begin
  select * into r from public.begin_document_version(p_doc, p_name, p_mime, p_size, p_csid);
  insert into ids values (p_k, r.version_id) on conflict (k) do update set v = excluded.v;
  insert into paths values (p_k, r.storage_path) on conflict (k) do update set p = excluded.p;
  insert into ids values (p_k || '_csid', p_csid) on conflict (k) do update set v = excluded.v;
  return 'ok';
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.res(text, uuid, text, int, text, uuid) to public;
-- put: upload a file as the current role (an INSERT into storage.objects, as the Storage API does).
create function pg_temp.put(p_name text, p_size bigint default 120000, p_mime text default 'application/pdf', p_bucket text default 'documents')
returns text language plpgsql as $$
begin
  insert into storage.objects (bucket_id, name, metadata)
  values (p_bucket, p_name, jsonb_build_object('size', p_size, 'mimetype', p_mime, 'eTag', '"e-' || md5(p_name) || '"'));
  return 'ok';
exception when others then return sqlstate;
end $$;
create function pg_temp.sees(p_name text) returns bigint language sql as $$
  select count(*) from storage.objects o where o.name = p_name $$;
create function pg_temp.gone(p_name text) returns bigint language plpgsql as $$
declare n bigint;
begin
  perform set_config('storage.allow_delete_query', 'true', true);
  delete from storage.objects o where o.name = p_name;
  get diagnostics n = row_count;
  return n;
exception when insufficient_privilege then return -1;
end $$;
grant execute on function pg_temp.put(text, bigint, text, text), pg_temp.sees(text), pg_temp.gone(text) to public;
create function pg_temp.fill(p_action text, p_user text) returns bigint language sql as $$
  select count(public.consume_rate_limit('write.' || p_action, pg_temp.id(p_user)::text, w.max_hits, w.window_seconds))
  from private.write_limits() w cross join generate_series(1, w.max_hits) where w.action = p_action $$;
create function pg_temp.module(p_loc text, p_module text, p_on boolean) returns void language sql as $$
  insert into public.location_modules (organization_id, location_id, module_key, enabled)
  select l.organization_id, l.id, p_module, p_on from public.locations l where l.id = pg_temp.id(p_loc)
  on conflict (location_id, module_key) do update set enabled = excluded.enabled $$;
-- docs: the fixture documents the current role sees, by name, sorted.
create function pg_temp.docs() returns text language sql as $$
  select coalesce(string_agg(i.k, ',' order by i.k collate "C"), '') from public.documents d join ids i on i.v = d.id $$;
grant execute on function pg_temp.docs() to public;
-- sweep: run the document reminder sweep as the server key; the number of events it emitted (or the error).
create function pg_temp.sweep() returns text language plpgsql as $$
declare r text;
begin
  perform pg_temp.act_as('service_role');
  r := pg_temp.f('select public.emit_document_expiry_reminders(500)');
  perform pg_temp.act_as('postgres');
  return r;
end $$;
create function pg_temp.evs(p_doc text, p_step int default null) returns bigint language sql stable security definer set search_path = '' as $$
  select count(*) from public.outbox_events e where e.type = 'document.expiring' and e.entity_id = pg_temp.gid(p_doc)
    and (p_step is null or (e.payload ->> 'step')::int = p_step) $$;
create function pg_temp.ev_id(p_doc text, p_step int) returns uuid language sql stable security definer set search_path = '' as $$
  select e.id from public.outbox_events e where e.type = 'document.expiring' and e.entity_id = pg_temp.gid(p_doc)
    and (e.payload ->> 'step')::int = p_step order by e.created_at desc limit 1 $$;
grant execute on function pg_temp.evs(text, int), pg_temp.ev_id(text, int) to public;
create function pg_temp.key(p_id uuid) returns text language sql immutable as $$
  select coalesce((select v.k from unnest(array['p_orgadmin_a', 'p_locadmin_a1', 'p_manager_a1', 'p_staff_a1', 'p_staff_a2',
                                                'p_orgadmin_b', 'p_staff_b1']) v (k) where pg_temp.id(v.k) = p_id), p_id::text) $$;
grant execute on function pg_temp.key(uuid) to public;
create function pg_temp.who(p_ev uuid) returns text language plpgsql as $$
declare r text;
begin
  perform pg_temp.act_as('service_role');
  select string_agg(x.t, ',' order by x.t collate "C") into r
  from (select w.reason || ':' || pg_temp.key(w.person_id) as t from public.worker_document_expiry_recipients(p_ev) w) x;
  perform pg_temp.act_as('postgres');
  return coalesce(r, '');
end $$;

-- Who is who (seeded defaults): org admin A documents admin at organization scope; location admin A1 documents admin at A1;
-- manager A1 documents edit; staff A1, staff A2 documents view at their locations.

select ok(to_regclass('storage.objects') is not null, '(setup) a storage schema is present');
select is((select b.public::text || ' ' || coalesce(b.file_size_limit::text, '') || ' ' || cardinality(b.allowed_mime_types)
           from storage.buckets b where b.id = 'documents'), 'false 4194304 11',
  'one private bucket, documents: 4 MB, 11 file types');

-- ===========================================================================
-- 1. Categories
-- ===========================================================================
select is((select string_agg(c.key, ',' order by c.sort_order) from public.document_categories c where c.organization_id = pg_temp.id('org_a')),
  'emergency_action_plan,employee_handbook,staff_manual,policy,safety,sop,permit,inspection_certificate,insurance,warranty,other',
  'every organization has the eleven categories');
insert into public.organizations (id, name, slug) values (pg_temp.id('org_new'), 'New Org', 'test-org-new');
select is((select count(*) from public.document_categories c where c.organization_id = pg_temp.id('org_new')), 11::bigint,
  'a new organization gets them too');
select pg_temp.act_as('u_staff_a1');
select is((select count(*) from public.document_categories c where c.organization_id = pg_temp.id('org_a')), 11::bigint, 'staff read their organization''s categories');
select is((select count(*) from public.document_categories c where c.organization_id <> pg_temp.id('org_a')), 0::bigint, 'and no other organization''s');
select pg_temp.act_as('anon');
select is(left(pg_temp.f('select count(*) from public.document_categories'), 5), '42501', 'anon reads no categories');

-- ===========================================================================
-- 2. Adding a document
-- ===========================================================================
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.doc('d1', 'org_a', 'loc_a1', 'safety', 'Pool safety plan', 'everyone', pg_temp.loc_today('loc_a1') + 7), 'ok',
  'a documents admin at A1 adds a document there');
select is(pg_temp.f(format('select public.create_document(%L, %L, %L, %L, null, %L, null, %L)', pg_temp.id('org_a'), pg_temp.id('loc_a1'),
  pg_temp.cat('org_a', 'safety'), 'Again', 'everyone', pg_temp.gid('d1_csid'))), pg_temp.gid('d1')::text, 'the same submission id returns the same document');
select is(pg_temp.f(format('select public.create_document(%L, %L, %L, %L, null, %L, null, %L)', pg_temp.id('org_a'), pg_temp.id('loc_a2'),
  pg_temp.cat('org_a', 'safety'), 'Again', 'everyone', pg_temp.gid('d1_csid'))), '42501 not allowed', 'not at a location where they are not an admin');
select is(pg_temp.doc('x', 'org_a', null, 'policy', 'Org policy'), '42501 not allowed', 'a location admin cannot add an organization-wide document');
select is(pg_temp.doc('x', 'org_a', 'loc_a1', 'policy', '  '), '22023 enter a title (1 to 200 characters)', 'a title is required');
select is(pg_temp.doc('x', 'org_a', 'loc_a1', 'policy', 'T', 'staff'), '22023 choose who can see it', 'the audience is everyone or admins');
select is(pg_temp.f(format('select public.create_document(%L, %L, %L, %L, null, %L, null, gen_random_uuid())', pg_temp.id('org_a'), pg_temp.id('loc_a1'),
  pg_temp.cat('org_b', 'policy'), 'T', 'everyone')), '22023 choose a category', 'not with another organization''s category');
select is(pg_temp.f(format('select public.create_document(%L, %L, %L, %L, null, %L, null, null)', pg_temp.id('org_a'), pg_temp.id('loc_a1'),
  pg_temp.cat('org_a', 'policy'), 'T', 'everyone')), '22023 a submission id is required', 'a submission id is required');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.doc('x', 'org_a', 'loc_a1', 'policy', 'Manager doc'), '42501 not allowed', 'documents edit cannot add a document');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.doc('x', 'org_a', 'loc_a1', 'policy', 'Staff doc'), '42501 not allowed', 'staff cannot add a document');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.doc('x', 'org_a', 'loc_a1', 'policy', 'B doc'), '42501 not allowed', 'another organization cannot add one');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.doc('x', 'org_a', null, 'policy', 'Aal1 doc'), '42501 not allowed', 'the org admin without the second sign-in step: refused');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.doc('d_org', 'org_a', null, 'policy', 'Organization policy', 'everyone', pg_temp.org_today('org_a') + 30), 'ok',
  'an organization-scope documents admin adds an organization-wide document');
select is(pg_temp.doc('d_adm', 'org_a', 'loc_a1', 'insurance', 'Insurance certificate', 'admins', pg_temp.loc_today('loc_a1') + 1), 'ok',
  'and a document for admins at A1');
select is(pg_temp.doc('d_a2', 'org_a', 'loc_a2', 'permit', 'Pool permit A2', 'everyone', pg_temp.loc_today('loc_a2') + 7), 'ok',
  'and one at A2');
select is(pg_temp.doc('d_arch', 'org_a', 'loc_a1', 'permit', 'Old permit', 'everyone', pg_temp.loc_today('loc_a1') + 7), 'ok',
  'and one to archive');

-- A document with no file yet is for its admins only.
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.docs(), '', 'staff see no document before it has a file');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.docs(), 'd1,d_adm,d_arch,d_org', 'the A1 documents admin sees those of A1 and the organization-wide one');

-- ===========================================================================
-- 3. Reserve a version (begin_document_version)
-- ===========================================================================
select is(pg_temp.res('v1', pg_temp.gid('d1')), 'ok', 'the A1 documents admin reserves the first file of a document');
select is(pg_temp.gp('v1'), pg_temp.id('org_a')::text || '/' || pg_temp.gid('d1')::text || '/' || pg_temp.gid('v1')::text || '.pdf',
  'the path is <organization>/<document>/<version>.<ext>');
select is(pg_temp.f(format('select version_id from public.begin_document_version(%L, %L, %L, 1, %L)', pg_temp.gid('d1'), 'x.pdf', 'application/pdf',
  pg_temp.gid('v1_csid'))), pg_temp.gid('v1')::text, 'the same submission id again returns the same reservation');
select is(pg_temp.res('x', pg_temp.gid('d1'), 'application/zip'), '22023 that file type is not allowed', 'only the allowed file types');
select is(pg_temp.res('x', pg_temp.gid('d1'), 'application/pdf', 4194305), '22023 a file is at most 4 MB', 'at most 4 MB');
select is(pg_temp.res('x', pg_temp.gid('d1'), 'application/pdf', 1000, '../etc/passwd'), '22023 enter a file name (1 to 200 characters)',
  'a file name has no slash');
select is(pg_temp.res('x', pg_temp.gid('d_org')), '42501 not allowed', 'a location admin cannot add a file to an organization-wide document');
select is(pg_temp.res('x', pg_temp.gid('d_a2')), '42501 not allowed', 'nor to a document of another location');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.res('x', pg_temp.gid('d1')), '42501 not allowed', 'documents edit cannot add a file');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.res('x', pg_temp.gid('d1')), '42501 not allowed', 'another organization cannot add a file');
select pg_temp.act_as('anon');
select is(pg_temp.res('x', pg_temp.gid('d1')), '42501 permission denied for function begin_document_version', 'anon cannot call it');

-- ===========================================================================
-- 4. Upload (storage.objects INSERT policy) and finish
-- ===========================================================================
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('v1'))), '22023 the file did not arrive',
  'finishing before the file is uploaded: refused');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.put(pg_temp.gp('v1')), '42501', 'nobody else may upload to a reserved path (not even an org admin)');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.put(pg_temp.id('org_a')::text || '/' || pg_temp.gid('d1')::text || '/' || gen_random_uuid()::text || '.pdf'), '42501',
  'the uploader may not upload to a path they did not reserve');
select is(pg_temp.put(pg_temp.gp('v1'), 120000, 'application/pdf', 'incident-photos'), '42501', 'nor to the reserved path in another bucket');
select is(pg_temp.put(pg_temp.gp('v1')), 'ok', 'the uploader uploads to the reserved path');
select is(pg_temp.put(pg_temp.gp('v1')), '23505', 'a second upload to the same path fails (no overwrite)');
select is(pg_temp.affected(format('update storage.objects set metadata = %L where name = %L', '{"size":1}', pg_temp.gp('v1'))), 0::bigint,
  'nobody may change an uploaded file (no UPDATE policy)');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('v1'))), '42501 not allowed', 'only the uploader finishes it');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('v1'))), '1', 'the uploader finishes it: version 1');
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('v1'))), '1', 'finishing again changes nothing');
select pg_temp.act_as('postgres');
select is((select d.current_version_no || ' ' || v.status || ' ' || v.byte_size || ' ' || v.object_etag
           from public.documents d join public.document_versions v on v.document_id = d.id where v.id = pg_temp.gid('v1')),
  '1 ready 120000 "e-' || md5(pg_temp.gp('v1')) || '"', 'the version is ready with its size and eTag, and is the current one');

-- A file that is not what was declared is refused at finish.
select pg_temp.act_as('u_locadmin_a1');
select (pg_temp.res('bad_size', pg_temp.gid('d_adm'), 'application/pdf', 5000)) is not null as setup;
select (pg_temp.put(pg_temp.gp('bad_size'), 4000)) is not null as setup;
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('bad_size'))), '22023 the file is not what was sent; add it again',
  'a file of another size than declared is refused');
select (pg_temp.res('bad_type', pg_temp.gid('d_adm'), 'application/pdf', 5000)) is not null as setup;
select (pg_temp.put(pg_temp.gp('bad_type'), 5000, 'text/plain')) is not null as setup;
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('bad_type'))), '22023 the file is not what was sent; add it again',
  'a file of another type than declared is refused');
-- A reservation lasts 30 minutes.
select (pg_temp.res('old', pg_temp.gid('d_adm'))) is not null as setup;
select pg_temp.act_as('postgres');
set session_replication_role = replica;
update public.document_versions set created_at = now() - interval '31 minutes' where id = pg_temp.gid('old');
set session_replication_role = origin;
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.put(pg_temp.gp('old')), '42501', 'an expired reservation cannot be uploaded to');
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('old'))), '22023 this upload took too long; add the file again',
  'nor finished');
select is(pg_temp.f(format('select version_id from public.begin_document_version(%L, %L, %L, 1, %L)', pg_temp.gid('d_adm'), 'x.pdf', 'application/pdf',
  pg_temp.gid('old_csid'))), '22023 this upload took too long; add the file again', 'nor handed out again by a replay');
-- The other documents get a file (PNG, Word and CSV are allowed types too).
select (pg_temp.res('v_adm', pg_temp.gid('d_adm'), 'image/png', 2000, 'certificate.png')) is not null as setup;
select (pg_temp.put(pg_temp.gp('v_adm'), 2000, 'image/png')) is not null as setup;
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('v_adm'))), '1', 'a PNG is finished');
select (pg_temp.res('v_arch', pg_temp.gid('d_arch'), 'text/csv', 300, 'permits.csv')) is not null as setup;
select (pg_temp.put(pg_temp.gp('v_arch'), 300, 'text/csv')) is not null as setup;
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('v_arch'))), '1', 'a CSV is finished');
select pg_temp.act_as('u_orgadmin_a');
select (pg_temp.res('v_org', pg_temp.gid('d_org'), 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', 9000, 'policy.docx'))
  is not null as setup;
select is(pg_temp.gp('v_org') like '%.docx', true, 'a Word file is stored as .docx');
select (pg_temp.put(pg_temp.gp('v_org'), 9000, 'application/vnd.openxmlformats-officedocument.wordprocessingml.document')) is not null as setup;
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('v_org'))), '1', 'the organization-wide document gets its file');
select (pg_temp.res('v_a2', pg_temp.gid('d_a2'))) is not null as setup;
select (pg_temp.put(pg_temp.gp('v_a2'))) is not null as setup;
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('v_a2'))), '1', 'the A2 document gets its file');

-- ===========================================================================
-- 5. Who reads what
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.docs(), 'd1,d_arch,d_org', 'staff A1: the documents for everyone of A1 and the organization-wide one');
select is(pg_temp.sees(pg_temp.gp('v1')), 1::bigint, 'staff A1 reads the file of the current version');
select is(pg_temp.f(format('select storage_path from public.open_document_version(%L)', pg_temp.gid('v1'))), pg_temp.gp('v1'), 'and opens it');
select is(pg_temp.f(format('select file_name || %L || mime_type || %L || byte_size from public.open_document_version(%L)', ' ', ' ', pg_temp.gid('v1'))),
  'Safety plan.pdf application/pdf 120000', 'opening gives the file name, type and size');
select is(pg_temp.sees(pg_temp.gp('v_adm')), 0::bigint, 'staff cannot read the file of a document for admins');
select is(pg_temp.f(format('select storage_path from public.open_document_version(%L)', pg_temp.gid('v_adm'))), '42501 not allowed', 'nor open it');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.docs(), 'd1,d_arch,d_org', 'documents edit at A1: the same as view (no document for admins)');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.docs(), 'd1,d_adm,d_arch,d_org', 'the A1 documents admin: every A1 document and the organization-wide one');
select is(pg_temp.sees(pg_temp.gp('v_adm')), 1::bigint, 'and reads the file of a document for admins');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.docs(), 'd_a2,d_org', 'staff A2: the A2 document and the organization-wide one, nothing of A1');
select is(pg_temp.sees(pg_temp.gp('v1')), 0::bigint, 'staff A2 cannot read an A1 file');
select is(pg_temp.f(format('select storage_path from public.open_document_version(%L)', pg_temp.gid('v1'))), '42501 not allowed', 'nor open it');
select is(pg_temp.sees(pg_temp.gp('v_org')), 1::bigint, 'staff A2 reads the organization-wide file');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.docs(), '', 'another organization sees none');
select is(pg_temp.sees(pg_temp.gp('v1')), 0::bigint, 'and reads no file');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.docs(), '', 'signed in with no account: none');
select pg_temp.act_as('anon');
select is(left(pg_temp.f('select count(*) from public.documents'), 5), '42501', 'anon reads no document');
select is(pg_temp.sees(pg_temp.gp('v1')), 0::bigint, 'anon reads no file');

-- Archived: for its admins only.
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f(format('select public.archive_document(%L)', pg_temp.gid('d_arch'))), '', 'the A1 documents admin archives a document');
select is(pg_temp.f(format('select public.archive_document(%L)', pg_temp.gid('d_arch'))), '', 'archiving again does nothing');
select is(pg_temp.f(format('select public.update_document(%L, %L, %L, null, %L, null)', pg_temp.gid('d_arch'), pg_temp.cat('org_a', 'permit'), 'Old permit', 'everyone')),
  '22023 this document is archived', 'an archived document cannot be changed');
select is(pg_temp.res('x', pg_temp.gid('d_arch')), '22023 this document is archived', 'nor get a new file');
select is(position('d_arch' in pg_temp.docs()) > 0, true, 'its admin still sees it');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.docs(), 'd1,d_org', 'staff no longer see it');
select is(pg_temp.sees(pg_temp.gp('v_arch')), 0::bigint, 'nor read its file');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f(format('select public.archive_document(%L, false)', pg_temp.gid('d_arch'))), '42501 not allowed', 'documents edit cannot restore it');

-- Direct writes are refused.
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.try(format('insert into public.documents (organization_id, location_id, category_id, title, created_by_person_id, client_submission_id) values (%L, %L, %L, %L, %L, gen_random_uuid())',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.cat('org_a', 'policy'), 'x', pg_temp.id('p_locadmin_a1'))), '42501', 'no direct insert of a document');
select is(pg_temp.affected(format('update public.documents set title = %L where id = %L', 'x', pg_temp.gid('d1'))), -1::bigint, 'no direct update');
select is(pg_temp.affected(format('delete from public.documents where id = %L', pg_temp.gid('d1'))), -1::bigint, 'no direct delete');
select is(pg_temp.affected(format('update public.document_versions set file_name = %L where id = %L', 'x', pg_temp.gid('v1'))), -1::bigint,
  'no direct update of a version');
select is(pg_temp.affected(format('delete from public.document_categories where organization_id = %L', pg_temp.id('org_a'))), -1::bigint,
  'no direct delete of a category');

-- ===========================================================================
-- 6. Replacing the file: a new version; old versions for documents admins only
-- ===========================================================================
select is(pg_temp.res('v2', pg_temp.gid('d1'), 'application/pdf', 130000, 'Safety plan 2027.pdf'), 'ok', 'the A1 admin reserves a replacement');
select is(pg_temp.put(pg_temp.gp('v2'), 130000), 'ok', 'uploads it');
select is(pg_temp.f(format('select public.finish_document_version(%L)', pg_temp.gid('v2'))), '2', 'and finishes it: version 2');
select pg_temp.act_as('postgres');
select is((select current_version_no from public.documents where id = pg_temp.gid('d1')), 2, 'it is the current version now');
select pg_temp.act_as('u_staff_a1');
select is((select string_agg(v.version_no::text, ',') from public.document_versions v where v.document_id = pg_temp.gid('d1')), '2',
  'staff see the current version only');
select is(pg_temp.sees(pg_temp.gp('v1')), 0::bigint, 'and can no longer read the old file');
select is(pg_temp.f(format('select storage_path from public.open_document_version(%L)', pg_temp.gid('v1'))), '42501 not allowed', 'nor open it');
select is(pg_temp.f(format('select storage_path from public.open_document_version(%L)', pg_temp.gid('v2'))), pg_temp.gp('v2'), 'they open the new one');
select pg_temp.act_as('u_locadmin_a1');
select is((select string_agg(v.version_no::text, ',' order by v.version_no) from public.document_versions v
           where v.document_id = pg_temp.gid('d1') and v.status = 'ready'), '1,2', 'the documents admin sees every version');
select is(pg_temp.f(format('select storage_path from public.open_document_version(%L)', pg_temp.gid('v1'))), pg_temp.gp('v1'), 'and opens the old one');
select is((select count(*) from public.document_versions v where v.document_id = pg_temp.gid('d_org')), 1::bigint,
  'a documents admin at a location reads the versions of an organization-wide document');
select pg_temp.act_as('postgres');
select throws_ok(format('update public.document_versions set file_name = %L where id = %L', 'renamed.pdf', pg_temp.gid('v1')), '42501',
  'document versions are append-only (UPDATE of a finished version blocked)', 'a finished version never changes, not even for the owner');
select throws_ok(format('delete from public.document_versions where id = %L', pg_temp.gid('v1')), '42501', null,
  'a version is never deleted on its own, not even by the owner');
select is(pg_temp.try('truncate public.document_versions cascade'), '42501', 'nor truncated');
-- A file replaced after it was finished is read by nobody.
update storage.objects set metadata = metadata || '{"eTag": "\"other\""}' where name = pg_temp.gp('v2');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.sees(pg_temp.gp('v2')), 0::bigint, 'a file replaced after finish is read by nobody');
select is(pg_temp.f(format('select storage_path from public.open_document_version(%L)', pg_temp.gid('v2'))), '22023 this file has changed since it was added',
  'and cannot be opened');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.gone(pg_temp.gp('v1')), 0::bigint, 'no file is ever deleted through the API (no DELETE policy)');

-- ===========================================================================
-- 7. Changing a document
-- ===========================================================================
select is(pg_temp.f(format('select public.update_document(%L, %L, %L, %L, %L, %L)', pg_temp.gid('d1'), pg_temp.cat('org_a', 'safety'), 'Pool safety plan',
  'Read before every shift.', 'everyone', pg_temp.loc_today('loc_a1') + 7)), '', 'the A1 admin changes the description');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.update_document(%L, %L, %L, null, %L, null)', pg_temp.gid('d1'), pg_temp.cat('org_a', 'safety'), 'Mine', 'everyone')),
  '42501 not allowed', 'staff cannot change a document');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f(format('select public.update_document(%L, %L, %L, null, %L, null)', pg_temp.gid('d_org'), pg_temp.cat('org_a', 'policy'), 'Mine', 'everyone')),
  '42501 not allowed', 'a location admin cannot change an organization-wide document');

-- ===========================================================================
-- 8. Expiry reminders
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a2', 'documents', false);
select is(pg_temp.sweep(), '3', 'the first run: three reminders (7 days at A1, 1 day for admins at A1, 30 days organization-wide)');
select is(pg_temp.evs('d1', 7) || '/' || pg_temp.evs('d_adm', 1) || '/' || pg_temp.evs('d_org', 30), '1/1/1', 'one per document, each its step');
select is(pg_temp.evs('d_arch') + pg_temp.evs('d_a2'), 0::bigint, 'none for an archived document or where documents is off');
select is(pg_temp.sweep(), '0', 'GATE: a second run emits nothing');
select is((select count(*) from private.document_expiry_reminders r where r.document_id = pg_temp.gid('d1')), 1::bigint, 'one ledger row');
select is((select e.payload || jsonb_build_object('loc', e.location_id) from public.outbox_events e where e.id = pg_temp.ev_id('d1', 7)),
  jsonb_build_object('document_id', pg_temp.gid('d1'), 'location_id', pg_temp.id('loc_a1'), 'expires_on', pg_temp.loc_today('loc_a1') + 7, 'step', 7,
                     'loc', pg_temp.id('loc_a1')), 'the payload is the document, location, expiry date and step only');
select is((select e.location_id is null from public.outbox_events e where e.id = pg_temp.ev_id('d_org', 30)), true,
  'an organization-wide document''s event has no location');
select pg_temp.act_as('service_role');
select is((select w.title || ' | ' || w.category_label || ' | ' || coalesce(w.location_name, '-') || ' | ' || w.days_left || ' | ' || w.step || ' | ' || w.timezone
           from public.worker_document_for_event(pg_temp.ev_id('d1', 7)) w), 'Pool safety plan | Safety | A1 Arena | 7 | 7 | America/New_York',
  'the place of an event: title, category, location, days left, step and zone');
select is((select coalesce(w.location_name, '-') || ' ' || w.days_left from public.worker_document_for_event(pg_temp.ev_id('d_org', 30)) w), '- 30',
  'an organization-wide one has no location name');
select pg_temp.act_as('postgres');
select is(pg_temp.who(pg_temp.ev_id('d1', 7)), 'documents_admin:p_locadmin_a1,documents_admin:p_orgadmin_a',
  'recipients: the documents admins at the location (documents edit is not told)');
select is(pg_temp.who(pg_temp.ev_id('d_org', 30)), 'documents_admin:p_orgadmin_a', 'an organization-wide document: the organization-scope admins');
-- A new date starts fresh; the old event tells nobody.
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f(format('select public.update_document(%L, %L, %L, null, %L, %L)', pg_temp.gid('d1'), pg_temp.cat('org_a', 'safety'), 'Pool safety plan',
  'everyone', pg_temp.loc_today('loc_a1') + 6)), '', '(setup) the expiry moves a day earlier');
select pg_temp.act_as('postgres');
select is(pg_temp.who(pg_temp.ev_id('d1', 7)), '', 'the event for the old date tells nobody');
select is(pg_temp.sweep(), '1', 'the new date gets its own reminder');
select is(pg_temp.evs('d1', 7), 2::bigint, 'two 7-day events, one per date');
update public.documents set archived_at = now(), archived_by_person_id = pg_temp.id('p_locadmin_a1') where id = pg_temp.gid('d_adm');
select is(pg_temp.who(pg_temp.ev_id('d_adm', 1)), '', 'an archived document: nobody');
update public.documents set archived_at = null, archived_by_person_id = null where id = pg_temp.gid('d_adm');
-- The hourly cap per location: a held-back reminder leaves no ledger row and is sent later.
select pg_temp.module('loc_a2', 'documents', true);
select pg_temp.act_as('service_role');
select count(public.consume_rate_limit('document.expiring', pg_temp.id('org_a')::text || ':' || pg_temp.id('loc_a2')::text, 100, 3600)) >= 0 as setup
from generate_series(1, 100);
select pg_temp.act_as('postgres');
select is(pg_temp.sweep(), '0', 'documents back on at A2, but its hourly cap is used up: nothing is sent');
select is((select count(*) from private.document_expiry_reminders r where r.document_id = pg_temp.gid('d_a2')), 0::bigint, 'and nothing is recorded');
delete from private.rate_limit_counters;
select is(pg_temp.sweep(), '1', 'the next run sends it');
select is(pg_temp.evs('d_a2', 7), 1::bigint, 'the A2 document''s 7-day reminder');
select is(pg_temp.f('select public.emit_document_expiry_reminders(0)'), '22023 invalid limit', 'the limit is 1 to 5000');
select pg_temp.act_as('u_orgadmin_a');
select is(left(pg_temp.f('select count(*) from private.document_expiry_reminders'), 5), '42501', 'no signed-in user reads the ledger');
select pg_temp.act_as('service_role');
select is(left(pg_temp.f('select count(*) from private.document_expiry_reminders'), 5), '42501', 'nor the server key');

-- ===========================================================================
-- 9. Limits and the module switch
-- ===========================================================================
select pg_temp.act_as('postgres');
select (pg_temp.fill('document_upload', 'u_locadmin_a1')) is not null as setup;
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.res('x', pg_temp.gid('d1')), 'PT429 slow down', 'the document_upload write limit');
select is(pg_temp.f(format('select version_id from public.begin_document_version(%L, %L, %L, 1, %L)', pg_temp.gid('d1'), 'x.pdf', 'application/pdf',
  pg_temp.gid('v2_csid'))), pg_temp.gid('v2')::text, 'a replay still answers');
select pg_temp.act_as('postgres');
select (pg_temp.fill('document_edit', 'u_locadmin_a1')) is not null as setup;
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.doc('x', 'org_a', 'loc_a1', 'policy', 'One too many'), 'PT429 slow down', 'the document_edit write limit');
select pg_temp.act_as('postgres');
delete from private.rate_limit_counters;
select pg_temp.module('loc_a1', 'documents', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.docs(), '', 'documents off at A1: staff who work only at A1 see no document (the organization-wide one included)');
select is(pg_temp.sees(pg_temp.gp('v2')) + pg_temp.sees(pg_temp.gp('v_arch')), 0::bigint, 'nor read A1 files');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.res('x', pg_temp.gid('d1')), '42501 not allowed', 'documents off at A1: its admin cannot add a file there');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'documents', true);

select * from finish();
rollback;
