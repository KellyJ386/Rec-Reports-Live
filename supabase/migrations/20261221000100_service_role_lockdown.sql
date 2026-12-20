-- Service-role lockdown (security lane, before real data).
--
-- The service-role key bypasses RLS. Until now it still had table privileges
-- on the Phase 1 to 3 tables (select/insert/update/delete on Phase 1 tables,
-- select on Phase 2 and 3 tables), so anyone holding that key could read
-- every person, message, notification, shift and audit row through /rest.
-- Nothing in src/ reads those tables as service_role: the worker and the
-- cron routes call only SECURITY DEFINER worker functions. The one direct
-- use is the invite flow (src/domains/identity/provisioning.ts), which reads
-- and inserts `accounts`.
--
--   1. Revoke every table, column and sequence privilege in schema public
--      from service_role, then grant back SELECT, INSERT on public.accounts.
--   2. Remove the default privileges that gave service_role every new table
--      and sequence in public (functions keep their default; each migration
--      already revokes and grants functions explicitly).
--   3. public.worker_seed_login_candidates() for scripts/seed-users.mjs, which
--      used to read `people`: mock (@example.com) people only.
--
-- Not touched: audit_log triggers and columns, storage.*, auth.*, function
-- grants. New organizations and platform admins are made in the SQL Editor
-- (postgres), as they already were on the hosted project.

-- ---------------------------------------------------------------------------
-- 1. Table, column and sequence privileges
-- ---------------------------------------------------------------------------
do $$
declare
  r record;
begin
  for r in
    select c.oid::regclass as rel, c.relkind
    from pg_catalog.pg_class c
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'f')
  loop
    execute format('revoke all on table %s from service_role', r.rel);
  end loop;

  -- Column-level grants are separate from table-level ones.
  for r in
    select c.oid::regclass as rel, a.attname
    from pg_catalog.pg_attribute a
    join pg_catalog.pg_class c on c.oid = a.attrelid
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and a.attnum > 0 and not a.attisdropped
      and a.attacl is not null
      and exists (
        select 1 from pg_catalog.aclexplode(a.attacl) x
        where x.grantee = 'service_role'::regrole
      )
  loop
    execute format('revoke all (%I) on table %s from service_role', r.attname, r.rel);
  end loop;

  for r in
    select c.oid::regclass as rel
    from pg_catalog.pg_class c
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind = 'S'
  loop
    execute format('revoke all on sequence %s from service_role', r.rel);
  end loop;
end;
$$;

-- The invite flow: find a person's account, link a new login. No update, no delete.
grant select, insert on table public.accounts to service_role;

-- ---------------------------------------------------------------------------
-- 2. Default privileges
-- ---------------------------------------------------------------------------
alter default privileges for role postgres in schema public revoke all on tables from service_role;
alter default privileges for role postgres in schema public revoke all on sequences from service_role;

-- ---------------------------------------------------------------------------
-- 3. Mock logins for scripts/seed-users.mjs
-- ---------------------------------------------------------------------------
-- Returns non-archived people with an @example.com email (the mock seed's
-- domain), so a real person's email never comes back through it.
create function public.worker_seed_login_candidates()
returns table (id uuid, organization_id uuid, email text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select p.id, p.organization_id, p.email::text
  from public.people p
  where p.archived_at is null
    and p.email is not null
    and lower(p.email::text) like '%@example.com'
  order by p.organization_id, p.email;
end;
$$;
revoke all on function public.worker_seed_login_candidates() from public, anon, authenticated;
grant execute on function public.worker_seed_login_candidates() to service_role;
