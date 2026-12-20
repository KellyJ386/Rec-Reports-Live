-- Service-role lockdown (20261221000100): the server key holds no table, column or sequence privilege
-- in public except SELECT and INSERT on accounts (the invite flow), no default privilege hands it new
-- tables or sequences, every function it can run is SECURITY DEFINER (so table grants can never be
-- what makes a worker call work), and worker_seed_login_candidates returns mock people only.
-- Independent of supabase/seed.sql: every row check is filtered to this file's own organizations.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(23);
grant usage on schema extensions to anon, authenticated, service_role;
grant execute on all functions in schema extensions to anon, authenticated, service_role;

create function pg_temp.try(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate;
end $$;
grant execute on function pg_temp.try(text) to public;

-- ---------------------------------------------------------------------------
-- 1. Catalog: privileges
-- ---------------------------------------------------------------------------
select is(
  (select coalesce(string_agg(c.relname || ':' || p.privs, ', ' order by c.relname), '')
   from pg_class c
   cross join lateral (
     select string_agg(x.privilege_type, ',' order by x.privilege_type) as privs
     from aclexplode(c.relacl) x where x.grantee = 'service_role'::regrole
   ) p
   where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm', 'f') and p.privs is not null),
  'accounts:INSERT,SELECT',
  'service_role holds a table privilege on exactly one public table: SELECT and INSERT on accounts');

select is(
  (select count(*) from pg_attribute a join pg_class c on c.oid = a.attrelid
   where c.relnamespace = 'public'::regnamespace and a.attnum > 0 and not a.attisdropped and a.attacl is not null
     and exists (select 1 from aclexplode(a.attacl) x where x.grantee = 'service_role'::regrole)),
  0::bigint, 'service_role holds no column privilege on any public table');

select is(
  (select count(*) from pg_class c
   where c.relnamespace = 'public'::regnamespace and c.relkind = 'S'
     and exists (select 1 from aclexplode(c.relacl) x where x.grantee = 'service_role'::regrole)),
  0::bigint, 'service_role holds no privilege on any public sequence');

select is(
  (select count(*) from pg_default_acl d
   -- the migration role's defaults (the tables are made by postgres; Supabase's own supabase_admin
   -- defaults are not ours to change and apply only to objects supabase_admin creates)
   where d.defaclrole = 'postgres'::regrole
     and (d.defaclnamespace = 'public'::regnamespace or d.defaclnamespace = 0) and d.defaclobjtype in ('r', 'S')
     and exists (select 1 from aclexplode(d.defaclacl) x where x.grantee = 'service_role'::regrole)),
  0::bigint, 'no default privilege of postgres gives service_role a new table or sequence in public');

select is(
  (select coalesce(string_agg(p.oid::regprocedure::text, ', ' order by p.oid::regprocedure::text), '')
   from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.prokind = 'f' and not p.prosecdef
     and has_function_privilege('service_role', p.oid, 'execute')
     and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')),
  '', 'every public function service_role can run is SECURITY DEFINER (table grants never decide a worker call)');

select ok(not has_table_privilege('service_role', 'public.accounts', 'update')
          and not has_table_privilege('service_role', 'public.accounts', 'delete')
          and not has_table_privilege('service_role', 'public.accounts', 'truncate'),
  'accounts: service_role cannot update, delete or truncate');
select ok(has_table_privilege('service_role', 'public.accounts', 'select')
          and has_table_privilege('service_role', 'public.accounts', 'insert'),
  'twin: accounts: service_role can select and insert (the invite flow)');

-- ---------------------------------------------------------------------------
-- 2. The server key, for real: refused on the tables, the accounts link still works
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values
  ('58000000-0000-4000-8000-000000000001', 'svc-lock-1@test.invalid');
insert into public.organizations (id, name, slug) values
  ('58000000-0000-4000-8000-0000000000a1', 'Lockdown Org A', 'lockdown-org-a'),
  ('58000000-0000-4000-8000-0000000000b1', 'Lockdown Org B', 'lockdown-org-b');
insert into public.people (id, organization_id, first_name, last_name, email, archived_at) values
  ('58000000-0000-4000-8000-000000000101', '58000000-0000-4000-8000-0000000000a1', 'Mo', 'Mock',     'mo.mock@example.com', null),
  ('58000000-0000-4000-8000-000000000102', '58000000-0000-4000-8000-0000000000a1', 'Ra', 'Real',     'ra.real@realcity.gov', null),
  ('58000000-0000-4000-8000-000000000103', '58000000-0000-4000-8000-0000000000a1', 'Ar', 'Archived', 'ar.archived@example.com', now()),
  ('58000000-0000-4000-8000-000000000104', '58000000-0000-4000-8000-0000000000a1', 'No', 'Email',    null, null),
  ('58000000-0000-4000-8000-000000000105', '58000000-0000-4000-8000-0000000000b1', 'Bo', 'Mock',     'Bo.Mock@EXAMPLE.COM', null),
  ('58000000-0000-4000-8000-000000000106', '58000000-0000-4000-8000-0000000000b1', 'Lo', 'Lookalike','lo@example.com.evil.test', null);

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(pg_temp.try('select count(*) from public.people'), '42501', 'the server key cannot read people');
select is(pg_temp.try('select count(*) from public.messages'), '42501', 'the server key cannot read messages');
select is(pg_temp.try('select count(*) from public.audit_log'), '42501', 'the server key cannot read audit_log');
select is(pg_temp.try('select count(*) from public.platform_admins'), '42501', 'the server key cannot read platform_admins');
select is(pg_temp.try($q$insert into public.platform_admins (user_id) values ('58000000-0000-4000-8000-000000000001')$q$), '42501',
  'the server key cannot make a platform admin');
select is(pg_temp.try($q$insert into public.organizations (name, slug) values ('Made by key', 'made-by-key')$q$), '42501',
  'the server key cannot make an organization (the SQL Editor does)');
select is(pg_temp.try($q$update public.people set first_name = 'X' where id = '58000000-0000-4000-8000-000000000101'$q$), '42501',
  'the server key cannot change a person');
select is(pg_temp.try($q$insert into public.accounts (organization_id, person_id, user_id) values ('58000000-0000-4000-8000-0000000000a1', '58000000-0000-4000-8000-000000000101', '58000000-0000-4000-8000-000000000001')$q$), 'ok',
  'twin: the server key can still link a login to a person (accounts insert)');
select is((select count(*) from public.accounts where user_id = '58000000-0000-4000-8000-000000000001'), 1::bigint,
  'twin: and read that account back (accounts select)');
select is(pg_temp.try($q$update public.accounts set disabled_at = now() where user_id = '58000000-0000-4000-8000-000000000001'$q$), '42501',
  'the server key cannot disable an account');
select is(pg_temp.try($q$delete from public.accounts where user_id = '58000000-0000-4000-8000-000000000001'$q$), '42501',
  'the server key cannot delete an account');

-- ---------------------------------------------------------------------------
-- 3. worker_seed_login_candidates
-- ---------------------------------------------------------------------------
select results_eq(
  $$select id, organization_id, email from public.worker_seed_login_candidates()
    where organization_id in ('58000000-0000-4000-8000-0000000000a1', '58000000-0000-4000-8000-0000000000b1')$$,
  $$values ('58000000-0000-4000-8000-000000000101'::uuid, '58000000-0000-4000-8000-0000000000a1'::uuid, 'mo.mock@example.com'::text),
           ('58000000-0000-4000-8000-000000000105'::uuid, '58000000-0000-4000-8000-0000000000b1'::uuid, 'Bo.Mock@EXAMPLE.COM'::text)$$,
  'seed candidates: non-archived @example.com people only, by organization then email (no real address, no archived person, no lookalike domain)');
select is((select count(*) from public.worker_seed_login_candidates() where lower(email) not like '%@example.com'), 0::bigint,
  'seed candidates: never an address outside @example.com, in any organization');

reset role;
select ok(not has_function_privilege('authenticated', 'public.worker_seed_login_candidates()', 'execute')
          and not has_function_privilege('anon', 'public.worker_seed_login_candidates()', 'execute'),
  'seed candidates: not callable by authenticated or anon');
select ok(has_function_privilege('service_role', 'public.worker_seed_login_candidates()', 'execute'),
  'twin: callable by service_role');
set local role service_role;
select set_config('request.jwt.claims',
  '{"sub":"58000000-0000-4000-8000-000000000001","role":"service_role","aal":"aal2"}', true);
select is(pg_temp.try('select count(*) from public.worker_seed_login_candidates()'), '42501',
  'seed candidates: a service_role connection carrying a user JWT is refused');
reset role;

select * from finish();
rollback;
