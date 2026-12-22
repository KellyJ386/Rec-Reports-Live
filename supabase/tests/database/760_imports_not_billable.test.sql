-- Lane 10 and billing (20261224000300_imports_not_billable, ADR-0008): an imported booking is billed by the system it came
-- from. private.booking_billable() is false for bookings.source = 'imported', so every billing path that would charge one or
-- put it on an invoice is refused with 22023 DETAIL not_billable ("This booking is billed by another system"): a customer
-- (set_booking_customer), an invoice from bookings, a booking line on a draft (add_invoice_line), and attaching it to a
-- season contract. The imported booking below also carries a charge written with the owner's rights (no API path can
-- make one), so the line and contract paths reach the guard instead of stopping at "no customer". Twins: the same calls
-- on a native booking still work.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(16);

delete from public.schedule_import_runs;
delete from public.schedule_import_kind_rules;
delete from public.schedule_import_place_rules;
delete from private.schedule_import_secrets;
delete from public.schedule_import_sources;

-- Independent of supabase/seed.sql: clear the billing rows a seeded database may hold.
set session_replication_role = replica;
delete from public.payments;
delete from public.invoice_lines;
delete from public.invoices;
delete from public.booking_charges;
delete from public.booking_series_customers;
delete from public.season_contracts;
delete from public.rate_cards;
delete from public.customers;
delete from public.billing_settings;
delete from public.billing_job_runs;
delete from private.invoice_number_counters;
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

-- BEGIN BILLING SETUP: byte-identical in every billing file (580-610). Helpers and rows.
-- v: the value of an expression as text ('' for null / void), or 'ERR <sqlstate> <message>'.
create function pg_temp.v(p_sql text) returns text language plpgsql as $f$
declare r text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.v(text) to public;
-- e: the SQLSTATE an expression fails with, or 'ok'.
create function pg_temp.e(p_sql text) returns text language plpgsql as $f$
begin
  execute 'select (' || p_sql || ')::text';
  return 'ok';
exception when others then return sqlstate;
end $f$;
grant execute on function pg_temp.e(text) to public;
-- x: run a statement (owner or current role); 'ok' or 'ERR <sqlstate> <message>'.
create function pg_temp.x(p_sql text) returns text language plpgsql as $f$
begin
  execute p_sql;
  return 'ok';
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.x(text) to public;
create function pg_temp.reset_limits() returns void language sql as $f$ delete from private.rate_limit_counters $f$;
-- fill: use up a person's write limit for an action in the current window (owner only; the next call is refused).
create function pg_temp.fill(p_action text, p_user text) returns bigint language sql as $f$
  select count(public.consume_rate_limit('write.' || p_action, pg_temp.id(p_user)::text, w.max_hits, w.window_seconds))
  from private.write_limits() w cross join generate_series(1, w.max_hits) where w.action = p_action $f$;
-- ocnt: rows of public.<table> matching a where clause, with the owner's rights.
create function pg_temp.ocnt(p_table text, p_where text default 'true') returns bigint language plpgsql security definer
set search_path = '' as $f$
declare n bigint;
begin
  execute format('select count(*) from public.%I where %s', p_table, p_where) into n;
  return n;
end $f$;
grant execute on function pg_temp.ocnt(text, text) to public;
-- oval: the value of an expression with the owner's rights, as text ('' for null).
create function pg_temp.oval(p_sql text) returns text language plpgsql security definer set search_path = '' as $f$
declare r text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
end $f$;
grant execute on function pg_temp.oval(text) to public;
-- evs: outbox events of a type about an entity (owner's rights).
create function pg_temp.evs(p_type text, p_entity uuid) returns bigint language sql stable security definer set search_path = ''
as $f$ select count(*) from public.outbox_events e where e.type = p_type and e.entity_id = p_entity $f$;
grant execute on function pg_temp.evs(text, uuid) to public;
-- evp: the payload of the latest event of a type about an entity (owner's rights).
create function pg_temp.evp(p_type text, p_entity uuid) returns jsonb language sql stable security definer set search_path = ''
as $f$ select e.payload from public.outbox_events e where e.type = p_type and e.entity_id = p_entity order by e.created_at desc, e.id desc limit 1 $f$;
grant execute on function pg_temp.evp(text, uuid) to public;
-- module: turn a module on or off at a location (owner).
create function pg_temp.module(p_loc text, p_module text, p_on boolean) returns void language sql as $f$
  insert into public.location_modules (organization_id, location_id, module_key, enabled)
  select l.organization_id, l.id, p_module, p_on from public.locations l where l.id = pg_temp.id(p_loc)
  on conflict (location_id, module_key) do update set enabled = excluded.enabled $f$;
create temp table ids (k text primary key, id uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $f$ select id from ids where k = p_k $f$;
grant execute on function pg_temp.gid(text) to public;
-- keep: remember the uuid an expression returns under a name, and return it as text (or the error).
create function pg_temp.keep(p_k text, p_sql text) returns text language plpgsql as $f$
declare r text;
begin
  r := pg_temp.v(p_sql);
  if r ~ '^[0-9a-f-]{36}$' then
    insert into ids values (p_k, r::uuid) on conflict (k) do update set id = excluded.id;
  end if;
  return r;
end $f$;
grant execute on function pg_temp.keep(text, text) to public;
-- mkbook: a confirmed booking id(p_key) at a location (owner rights; created by the organization admin).
create function pg_temp.mkbook(p_key text, p_loc text, p_space text, p_kind text, p_start timestamptz, p_end timestamptz,
                               p_series text default null) returns uuid language sql as $f$
  insert into public.bookings (id, organization_id, location_id, space_id, series_id, title, kind, start_at, end_at,
                               created_by_person_id, client_submission_id)
  select pg_temp.id(p_key), l.organization_id, l.id, pg_temp.id(p_space), case when p_series is not null then pg_temp.id(p_series) end,
         'Booking ' || p_key, p_kind, p_start, p_end,
         case when l.organization_id = pg_temp.id('org_a') then pg_temp.id('p_orgadmin_a') else pg_temp.id('p_orgadmin_b') end,
         case when p_series is null then pg_temp.id(p_key || '_csid') end
  from public.locations l where l.id = pg_temp.id(p_loc)
  returning id $f$;
-- mkseries: a booking series id(p_key) at a location (owner rights), for mkbook(..., p_series).
create function pg_temp.mkseries(p_key text, p_loc text, p_space text) returns uuid language sql as $f$
  insert into public.booking_series (id, organization_id, location_id, space_id, title, kind, days_of_week, start_time,
                                     duration_minutes, starts_on, ends_on, created_by_person_id, client_submission_id)
  select pg_temp.id(p_key), l.organization_id, l.id, pg_temp.id(p_space), 'Series ' || p_key, 'practice', '{1,2,3,4,5,6,7}',
         time '06:00', 60, date '2031-01-01', date '2031-06-30',
         case when l.organization_id = pg_temp.id('org_a') then pg_temp.id('p_orgadmin_a') else pg_temp.id('p_orgadmin_b') end,
         pg_temp.id(p_key || '_csid')
  from public.locations l where l.id = pg_temp.id(p_loc)
  returning id $f$;
-- charge: a booking's charge for a customer (owner rights), priced by hand when p_amount is given.
create function pg_temp.charge(p_booking text, p_customer text, p_amount bigint default null) returns uuid language sql as $f$
  insert into public.booking_charges (organization_id, location_id, booking_id, customer_id, amount_cents, price_source, priced_at)
  select b.organization_id, b.location_id, b.id, pg_temp.id(p_customer), p_amount, case when p_amount is not null then 'manual' end,
         case when p_amount is not null then now() end
  from public.bookings b where b.id = pg_temp.id(p_booking)
  returning id $f$;
-- People: manager A1 has billing edit at A1, staff A1 billing view at A1 (the defaults are none for both).
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), 'billing', 'edit'),
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'billing', 'view');
-- Customers (owner rights): c_a1 and c_a2 in org A, c_b in org B.
insert into public.customers (id, organization_id, name, contact_name, email, phone, billing_address) values
  (pg_temp.id('c_a1'), pg_temp.id('org_a'), 'Riverside Hockey', 'Robin Contact', 'robin@test.invalid', '555-0101', '1 River Rd'),
  (pg_temp.id('c_a2'), pg_temp.id('org_a'), 'Lakeside Swim', null, null, null, null),
  (pg_temp.id('c_b'),  pg_temp.id('org_b'), 'Mountain Club', null, null, null, null);
-- Rate cards at A1 (owner rights): any space and kind 60.00/h; the main pool for games 90.00/h with prime time Saturday and
-- Sunday 18:00 to 24:00 at 120.00/h plus 15.00 per booking.
insert into public.rate_cards (id, organization_id, location_id, name, space_id, booking_kind, hourly_cents, prime_days, prime_start,
                               prime_end, prime_hourly_cents, flat_cents) values
  (pg_temp.id('rc_std'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Standard', null, null, 6000, null, null, null, null, 0),
  (pg_temp.id('rc_game'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Pool games', pg_temp.id('space_a1'), 'game', 9000,
   '{6,7}', time '18:00', time '24:00', 12000, 1500);
-- END BILLING SETUP

-- vd: like v, with the DETAIL: 'ERR <sqlstate> <detail>'.
create function pg_temp.vd(p_sql text) returns text language plpgsql as $f$
declare r text; d text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
exception when others then
  get stacked diagnostics d = pg_exception_detail;
  return 'ERR ' || sqlstate || ' ' || coalesce(d, '');
end $f$;
grant execute on function pg_temp.vd(text) to public;

-- An imported space "Rink" at A1 with a calendar feed source, and one imported booking on it (owner rights, the write
-- lock open only for that insert). A native booking nat1 on the lane, and an active contract for c_a1 at A1.
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('imp_rink'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'Rink'
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'pool';
insert into public.schedule_import_sources (id, organization_id, location_id, name, provider, default_space_id, created_by_person_id)
values (pg_temp.id('isrc'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'League feed', 'ical_feed', pg_temp.id('imp_rink'),
        pg_temp.id('p_orgadmin_a'));
select set_config('rec.import_apply', 'on', true);
insert into public.bookings (id, organization_id, location_id, space_id, title, kind, start_at, end_at, source, import_source_id,
                             import_uid, import_occurrence_start)
values (pg_temp.id('imp1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('imp_rink'), 'League game', 'game',
        '2031-02-05 18:00-05', '2031-02-05 19:00-05', 'imported', pg_temp.id('isrc'), 'uid-1', '2031-02-05 18:00-05');
select set_config('rec.import_apply', 'off', true);
select pg_temp.mkbook('nat1', 'loc_a1', 'space_a1_lane', 'rental', '2031-02-06 10:00-05', '2031-02-06 11:00-05');
select pg_temp.mkbook('nat2', 'loc_a1', 'space_a1_lane', 'rental', '2031-02-07 10:00-05', '2031-02-07 11:00-05');
insert into public.billing_settings (organization_id, invoice_prefix, payment_terms_days, tax_rate_bp)
values (pg_temp.id('org_a'), 'RR', 30, 0);
insert into public.season_contracts (id, organization_id, location_id, customer_id, name, starts_on, ends_on, hourly_cents, bill_day,
                                     status, activated_at)
values (pg_temp.id('con'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('c_a1'), 'Winter', date '2031-01-01',
        date '2031-03-31', 8000, 1, 'active', now());

select is(pg_temp.oval($$private.booking_billable(pg_temp.id('imp1'))::text || ' ' || private.booking_billable(pg_temp.id('nat1'))::text$$),
  'false true', 'booking_billable: false for the imported booking, true for a native one');
select is((select p.prosecdef and p.proconfig = array['search_path=""'] and p.provolatile = 's'
             and not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
           from pg_proc p where p.oid = 'private.booking_billable(uuid)'::regprocedure), true,
  'booking_billable keeps billing''s shape: security definer, empty search_path, stable, no API role may call it');

-- set_booking_customer
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.vd($$(select count(*) from public.set_booking_customer(pg_temp.id('imp1'), pg_temp.id('c_a1')))$$),
  'ERR 22023 not_billable', 'set_booking_customer: an imported booking is refused (not_billable)');
select matches(pg_temp.v($$public.set_booking_customer(pg_temp.id('imp1'), pg_temp.id('c_a1'))$$),
  'billed by another system', 'in plain words');
select is(pg_temp.ocnt('booking_charges', format('booking_id = %L', pg_temp.id('imp1'))), 0::bigint, 'and it has no charge');
select is(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('nat1'), pg_temp.id('c_a1')))$$), '1',
  'twin: a native booking takes the customer');
select is(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('nat2'), pg_temp.id('c_a1')))$$), '1',
  'twin: a second native booking too');
select pg_temp.act_as('postgres');

-- A charge on the imported booking written by the owner (no API path can), so the line and contract paths reach the guard.
insert into public.booking_charges (organization_id, location_id, booking_id, customer_id, amount_cents, price_source, priced_at)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('imp1'), pg_temp.id('c_a1'), 5000, 'manual', now());

select pg_temp.act_as('u_manager_a1');
-- create_invoice_from_bookings
select is(pg_temp.vd($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), array[pg_temp.id('imp1')], gen_random_uuid())$$),
  'ERR 22023 not_billable', 'create_invoice_from_bookings: an imported booking is refused (not_billable)');
select is(pg_temp.vd($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), array[pg_temp.id('nat1'), pg_temp.id('imp1')], gen_random_uuid())$$),
  'ERR 22023 not_billable', 'and with a native booking beside it the whole call is refused');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('invoices'), 0::bigint, 'no invoice was left behind');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('inv_nat', $$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), array[pg_temp.id('nat1')], gen_random_uuid())$$),
  '^[0-9a-f-]{36}$', 'twin: an invoice from a native booking is made');
-- add_invoice_line with a booking
select is(pg_temp.vd($$public.add_invoice_line(pg_temp.gid('inv_nat'), null, null, null, pg_temp.id('imp1'))$$),
  'ERR 22023 not_billable', 'add_invoice_line: an imported booking line is refused (not_billable)');
select matches(pg_temp.v($$public.add_invoice_line(pg_temp.gid('inv_nat'), null, null, null, pg_temp.id('nat2'))$$),
  '^[0-9a-f-]{36}$', 'twin: a native booking line is added');
-- attach to a season contract
select is(pg_temp.vd($$(select attached from public.attach_contract_bookings(pg_temp.id('con'), array[pg_temp.id('imp1')]))$$),
  'ERR 22023 not_billable', 'attach_contract_bookings: an imported booking is refused (not_billable)');
select pg_temp.act_as('postgres');
select is(pg_temp.oval($$(select coalesce(contract_id::text, 'none') from public.booking_charges where booking_id = pg_temp.id('imp1'))$$),
  'none', 'and its charge did not take the contract');
-- the twin: a fresh native booking of c_a1, on no invoice, attaches
select pg_temp.mkbook('nat3', 'loc_a1', 'space_a1_lane', 'rental', '2031-02-08 10:00-05', '2031-02-08 11:00-05');
select pg_temp.charge('nat3', 'c_a1');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select attached from public.attach_contract_bookings(pg_temp.id('con'), array[pg_temp.id('nat3')]))$$), '1',
  'twin: a native booking attaches to the contract');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
