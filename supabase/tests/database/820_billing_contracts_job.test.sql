-- Billing (20261223000100_billing): season contracts and the contract-invoice job. Allow and deny per role for every
-- contract function, cross-organization isolation, series and bookings put on a contract (season, customer, a new
-- rate prices them again and the draft line follows), the job (service_role only; nothing before the bill day; one
-- draft per month and contract, so a second run on the same day makes nothing; a deleted draft is not made again; a
-- booking belongs to the month of its local start date, across a month end and a clock change; the contract completes
-- after its season; a location with billing off is not run), generate now (nothing to bill is refused; asked twice,
-- one invoice), cancel (billing admin), and the job runs.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(86);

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

-- Series ser1 on the lane at A1 (owner rights) with bookings: Jan 14; Jan 31 23:30 to Feb 1 00:30 New York (Feb 1 in
-- UTC); Feb 11; Mar 9 01:30 EST to 03:30 EDT (the clocks go forward: one real hour); Apr 8 (after the season).
select pg_temp.mkseries('ser1', 'loc_a1', 'space_a1_lane');
select pg_temp.mkbook('s_jan14', 'loc_a1', 'space_a1_lane', 'practice', '2031-01-14 06:00-05', '2031-01-14 07:00-05', 'ser1');
select pg_temp.mkbook('s_jan31', 'loc_a1', 'space_a1_lane', 'practice', '2031-01-31 23:30-05', '2031-02-01 00:30-05', 'ser1');
select pg_temp.mkbook('s_feb11', 'loc_a1', 'space_a1_lane', 'practice', '2031-02-11 06:00-05', '2031-02-11 07:00-05', 'ser1');
select pg_temp.mkbook('s_mar9', 'loc_a1', 'space_a1_lane', 'practice', '2031-03-09 01:30-05', '2031-03-09 03:30-04', 'ser1');
select pg_temp.mkbook('s_apr8', 'loc_a1', 'space_a1_lane', 'practice', '2031-04-08 06:00-04', '2031-04-08 07:00-04', 'ser1');
select pg_temp.mkbook('one_off', 'loc_a1', 'space_a1', 'practice', '2031-01-20 06:00-05', '2031-01-20 07:00-05');
select pg_temp.mkbook('late', 'loc_a1', 'space_a1', 'practice', '2031-06-20 06:00-04', '2031-06-20 07:00-04');

-- ---------------------------------------------------------------------------
-- Contracts
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('con1', $$public.save_season_contract(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), 'Winter ice',
  date '2031-01-01', date '2031-03-31', 8000, 5)$$), '^[0-9a-f-]{36}$', 'contracts: billing edit saves one (a draft)');
select is(pg_temp.oval($$(select status from public.season_contracts where id = pg_temp.gid('con1'))$$), 'draft', 'contracts: starts as a draft');
select matches(pg_temp.v($$public.save_season_contract(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), 'Bad day', date '2031-01-01',
  date '2031-03-31', 8000, 29)$$), '^ERR 22023 a bill day is 1 to 28$', 'contracts: a bill day 1 to 28');
select matches(pg_temp.v($$public.save_season_contract(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), 'Too long', date '2031-01-01',
  date '2032-01-02', 8000, 5)$$), '^ERR 22023 a season ends on or after', 'contracts: a season of at most 366 days');
select matches(pg_temp.v($$public.save_season_contract(pg_temp.id('loc_a1'), pg_temp.id('c_b'), 'Wrong org', date '2031-01-01',
  date '2031-03-31', 8000, 5)$$), '^ERR 22023 unknown customer', 'contracts: never another organization''s customer');
select matches(pg_temp.v($$public.save_season_contract(pg_temp.id('loc_a2'), pg_temp.id('c_a1'), 'A2', date '2031-01-01',
  date '2031-03-31', 8000, 5)$$), '^ERR 42501 ', 'contracts: never where billing edit is missing');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v($$public.save_season_contract(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), 'Viewer', date '2031-01-01',
  date '2031-03-31', 8000, 5)$$), '^ERR 42501 ', 'contracts: billing view cannot save one');
select matches(pg_temp.v($$public.activate_season_contract(pg_temp.gid('con1'))$$), '^ERR 42501 ', 'contracts: or activate one');
select matches(pg_temp.v($$public.set_series_customer(pg_temp.id('ser1'), pg_temp.id('c_a1'))$$), '^ERR 42501 ',
  'series: billing view cannot attach a customer');
select is(pg_temp.cnt('season_contracts'), 1::bigint, 'contracts: billing view reads them');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('season_contracts'), 0::bigint, 'contracts: another organization reads none');
select matches(pg_temp.v($$public.activate_season_contract(pg_temp.gid('con1'))$$), '^ERR 42501 ', 'contracts: another organization cannot activate one');
select matches(pg_temp.v($$public.set_series_customer(pg_temp.id('ser1'), pg_temp.id('c_b'))$$), '^ERR 42501 ',
  'series: another organization cannot touch the series');
select matches(pg_temp.v($$public.attach_contract_bookings(pg_temp.gid('con1'), array[pg_temp.id('s_jan14')])$$), '^ERR 42501 ',
  'contracts: another organization cannot attach bookings');

-- Series customer, then the contract
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.set_series_customer(pg_temp.id('ser1'), pg_temp.id('c_a1'))$$), '5', 'series: every confirmed booking gets the customer');
select is(pg_temp.oval($$(select string_agg(amount_cents::text || ' ' || price_source, ',' order by amount_cents) from public.booking_charges
  where booking_id in (pg_temp.id('s_jan14'), pg_temp.id('s_mar9')))$$), '6000 rate_card,6000 rate_card',
  'series: priced by the rate card (the clock-change booking is one real hour)');
select is(pg_temp.cnt('booking_series_customers'), 1::bigint, 'series: the series remembers its customer');
select matches(pg_temp.v($$public.attach_contract_bookings(pg_temp.gid('con1'), array[pg_temp.id('one_off')])$$),
  '^ERR 22023 Booking one_off is not booked for this contract''s customer$', 'contracts: a booking without the customer is refused');
select matches(pg_temp.v($$public.attach_contract_bookings(pg_temp.gid('con1'), array[pg_temp.id('s_apr8')])$$),
  '^ERR 22023 Booking s_apr8 is outside the season$', 'contracts: a booking outside the season is refused');
select matches(pg_temp.v($$public.attach_contract_bookings(pg_temp.gid('con1'), '{}', '{}')$$), '^ERR 22023 choose 1 to 400',
  'contracts: something to attach');
select is(pg_temp.v($$public.attach_contract_bookings(pg_temp.gid('con1'), '{}', array[pg_temp.id('ser1')])$$), '(4,0)',
  'contracts: a series puts its bookings in the season on the contract');
select is(pg_temp.oval($$(select string_agg(amount_cents::text || ' ' || price_source, ',' order by booking_id) from public.booking_charges
  where contract_id = pg_temp.gid('con1'))$$), '8000 contract,8000 contract,8000 contract,8000 contract',
  'contracts: priced at the contract''s rate (one real hour across the clock change)');
select is(pg_temp.oval($$(select amount_cents::text || ' ' || coalesce(contract_id::text, 'none') from public.booking_charges
  where booking_id = pg_temp.id('s_apr8'))$$), '6000 none', 'contracts: the booking after the season keeps the rate card');
select matches(pg_temp.v($$public.archive_customer(pg_temp.id('c_a1'))$$), '^ERR 22023 this customer has a contract',
  'contracts: a customer with a contract cannot be archived');

-- ---------------------------------------------------------------------------
-- The job: who can run it
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v($$public.make_contract_invoices(date '2031-01-05')$$), '^ERR 42501 ', 'job: a signed-in user cannot run it');
select pg_temp.act_as_service('u_staff_a1');
select matches(pg_temp.v($$public.make_contract_invoices(date '2031-01-05')$$), '^ERR 42501 ', 'job: nor a service connection carrying a user');
select pg_temp.act_as('anon');
select matches(pg_temp.v($$public.make_contract_invoices(date '2031-01-05')$$), '^ERR 42501 ', 'job: nor anon');
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-01-05')$$), '0', 'job: a draft contract makes nothing');
select is(pg_temp.ocnt('billing_job_runs', $$location_id = pg_temp.id('loc_a1')$$), 0::bigint,
  'job: no run is recorded for a location without an active contract');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.activate_season_contract(pg_temp.gid('con1'))$$), '', 'contracts: billing edit activates it');
select is(pg_temp.v($$public.activate_season_contract(pg_temp.gid('con1'))$$), '', 'contracts: activating twice is fine');
select matches(pg_temp.v($$public.save_season_contract(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), 'Winter ice', date '2031-01-01',
  date '2031-03-31', 8000, 6, pg_temp.gid('con1'))$$), '^ERR 22023 an active contract keeps its customer, start and bill day$',
  'contracts: an active contract keeps its bill day');

-- ---------------------------------------------------------------------------
-- The job: months, bill days, local dates
-- ---------------------------------------------------------------------------
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-01-04')$$), '0', 'job: nothing before the bill day');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-01-05')$$), '1', 'job: on the bill day, the month''s draft');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-01-05')$$), '0', 'job: run again the same day, nothing new');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('invoices', $$contract_id = pg_temp.gid('con1')$$), 1::bigint, 'job: one invoice for January');
select is(pg_temp.oval($$(select row(status, period_month, subtotal_cents, total_cents, number is null)::text from public.invoices
  where contract_id = pg_temp.gid('con1'))$$), '(draft,2031-01-01,16000,16000,t)', 'job: a January draft of 160.00 (no tax set)');
select is(pg_temp.oval($$(select string_agg(b.title, ',' order by l.sort_order) from public.invoice_lines l join public.invoices i on i.id = l.invoice_id
  join public.bookings b on b.id = l.booking_id where i.contract_id = pg_temp.gid('con1') and i.period_month = '2031-01-01')$$),
  'Booking s_jan14,Booking s_jan31', 'job: the booking that starts at 23:30 on Jan 31 in New York (Feb 1 in UTC) is January''s');
select is(pg_temp.oval($$(select last_invoiced_month from public.season_contracts where id = pg_temp.gid('con1'))$$), '2031-01-01',
  'job: the contract''s cursor moved to January');
select is(pg_temp.oval($$(select string_agg(run_on || ' ' || status || ' ' || drafted_count || ' ' || contracts_seen, ',' order by run_on, drafted_count desc)
  from public.billing_job_runs where location_id = pg_temp.id('loc_a1'))$$), '2031-01-04 succeeded 0 1,2031-01-05 succeeded 1 1,2031-01-05 succeeded 0 1',
  'job: each run is recorded with what it did');
select is((select count(*) from public.outbox_events where type = 'contract.invoice_drafted' and location_id = pg_temp.id('loc_a1')),
  1::bigint, 'job: one contract.invoice_drafted event');
select is((select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k
           where e.type = 'contract.invoice_drafted' and e.location_id = pg_temp.id('loc_a1')),
  'anchor_at,contract_id,invoice_id,location_id,period_month,total_cents', 'job: the event carries ids, the month and the total only');
-- A new rate prices the contract's bookings again; the January draft follows.
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.save_season_contract(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), 'Winter ice', date '2031-01-01',
  date '2031-03-31', 9000, 5, pg_temp.gid('con1'))$$), pg_temp.gid('con1')::text, 'contracts: a new rate on an active contract');
select is(pg_temp.oval($$(select total_cents from public.invoices where contract_id = pg_temp.gid('con1'))$$), '18000',
  'contracts: the January draft follows the new rate');
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-03-05')$$), '2', 'job: February and March on March''s bill day');
select pg_temp.act_as('postgres');
select is(pg_temp.oval($$(select string_agg(period_month || ' ' || total_cents, ',' order by period_month) from public.invoices
  where contract_id = pg_temp.gid('con1'))$$), '2031-01-01 18000,2031-02-01 9000,2031-03-01 9000',
  'job: one draft per month; March''s clock-change booking is one hour');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.delete_draft_invoice((select id from public.invoices where contract_id = pg_temp.gid('con1')
  and period_month = '2031-02-01'))$$), '', 'job: February''s draft deleted');
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-03-06')$$), '0', 'job: a deleted draft is not made again');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-04-05')$$), '0', 'job: after the season, nothing more');
select pg_temp.act_as('postgres');
select is(pg_temp.oval($$(select status from public.season_contracts where id = pg_temp.gid('con1'))$$), 'completed',
  'job: the contract is completed after its season');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v($$public.save_season_contract(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), 'Winter ice', date '2031-01-01',
  date '2031-03-31', 9000, 5, pg_temp.gid('con1'))$$), '^ERR 22023 this contract is completed$', 'contracts: a completed contract never changes');
select is(pg_temp.cnt('billing_job_runs'), 6::bigint, 'job runs: billing edit at A1 reads A1''s runs');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('billing_job_runs'), 0::bigint, 'job runs: no billing access reads none');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('billing_job_runs'), 0::bigint, 'job runs: another organization reads none');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('billing_job_runs'), -1::bigint, 'job runs: service_role has no direct read');

-- ---------------------------------------------------------------------------
-- Generate now; cancel
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('con2', $$public.save_season_contract(pg_temp.id('loc_a1'), pg_temp.id('c_a2'), 'This month',
  date_trunc('month', (now() at time zone 'America/New_York'))::date, date_trunc('month', (now() at time zone 'America/New_York'))::date + 60,
  5000, 28)$$), '^[0-9a-f-]{36}$', 'generate now: a contract for this month');
select matches(pg_temp.v($$public.generate_contract_invoice_now(pg_temp.gid('con2'))$$), '^ERR 22023 activate the contract first$',
  'generate now: an active contract only');
select is(pg_temp.v($$public.activate_season_contract(pg_temp.gid('con2'))$$), '', 'generate now: activated');
select matches(pg_temp.v($$public.generate_contract_invoice_now(pg_temp.gid('con2'))$$),
  '^ERR 22023 there is nothing to bill on this contract yet$', 'generate now: nothing to bill is refused');
select pg_temp.act_as('postgres');
select pg_temp.mkbook('g1', 'loc_a1', 'space_a1_lane', 'program',
  (date_trunc('month', (now() at time zone 'America/New_York'))::date + time '12:00') at time zone 'America/New_York',
  (date_trunc('month', (now() at time zone 'America/New_York'))::date + time '13:00') at time zone 'America/New_York');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('g1'), pg_temp.id('c_a2')))$$), '1', 'generate now: a booking for the customer');
select is(pg_temp.v($$public.attach_contract_bookings(pg_temp.gid('con2'), array[pg_temp.id('g1')])$$), '(1,0)', 'generate now: on the contract');
select is(pg_temp.v($$public.attach_contract_bookings(pg_temp.gid('con2'), array[pg_temp.id('g1')])$$), '(0,0)', 'contracts: attaching again changes nothing');
select matches(pg_temp.keep('gen1', $$public.generate_contract_invoice_now(pg_temp.gid('con2'))$$), '^[0-9a-f-]{36}$',
  'generate now: this month''s draft before the bill day');
select is(pg_temp.v($$public.generate_contract_invoice_now(pg_temp.gid('con2'))$$), pg_temp.gid('gen1')::text,
  'generate now: asked again, the same invoice');
select is(pg_temp.cnt('invoices', $$contract_id = pg_temp.gid('con2')$$), 1::bigint, 'generate now: one invoice');
select is(pg_temp.v($$(select total_cents from public.invoices where id = pg_temp.gid('gen1'))$$), '5000', 'generate now: at the contract rate');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v($$public.generate_contract_invoice_now(pg_temp.gid('con2'))$$), '^ERR 42501 ', 'generate now: billing view cannot');
select matches(pg_temp.v($$public.cancel_season_contract(pg_temp.gid('con2'))$$), '^ERR 42501 ', 'cancel: billing view cannot');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v($$public.cancel_season_contract(pg_temp.gid('con2'))$$), '^ERR 42501 ', 'cancel: billing edit cannot');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v($$public.cancel_season_contract(pg_temp.gid('con2'))$$), '', 'cancel: a billing admin cancels it');
select is(pg_temp.v($$(select status from public.season_contracts where id = pg_temp.gid('con2'))$$), 'cancelled', 'cancel: cancelled');
select is(pg_temp.cnt('invoices', $$contract_id = pg_temp.gid('con2')$$), 1::bigint, 'cancel: its invoice stays');
select matches(pg_temp.v($$public.generate_contract_invoice_now(pg_temp.gid('con2'))$$), '^ERR 22023 activate the contract first$',
  'cancel: nothing more is drafted');
select matches(pg_temp.v($$public.activate_season_contract(pg_temp.gid('con2'))$$), '^ERR 22023 this contract is cancelled$',
  'cancel: never active again');

-- ---------------------------------------------------------------------------
-- The job and the module switch (organization B)
-- ---------------------------------------------------------------------------
select pg_temp.act_as('postgres');
select pg_temp.mkbook('b_jan', 'loc_b1', 'space_b1', 'practice', '2031-01-14 06:00-07', '2031-01-14 07:00-07');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('b_jan'), pg_temp.id('c_b')))$$), '1', 'org B: a booking for its customer');
select matches(pg_temp.keep('con_b', $$public.save_season_contract(pg_temp.id('loc_b1'), pg_temp.id('c_b'), 'B winter', date '2031-01-01',
  date '2031-01-31', 6000, 1)$$), '^[0-9a-f-]{36}$', 'org B: a contract');
select is(pg_temp.v($$public.attach_contract_bookings(pg_temp.gid('con_b'), array[pg_temp.id('b_jan')])$$), '(1,0)', 'org B: the booking on it');
select is(pg_temp.v($$public.activate_season_contract(pg_temp.gid('con_b'))$$), '', 'org B: active');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_b1', 'billing', false);
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-01-02')$$), '0', 'module off: the job leaves the location alone');
select is(pg_temp.ocnt('billing_job_runs', $$location_id = pg_temp.id('loc_b1')$$), 0::bigint, 'module off: no run recorded');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.v($$public.generate_contract_invoice_now(pg_temp.gid('con_b'))$$), '^ERR 42501 ', 'module off: generate now is refused');
select matches(pg_temp.v($$public.save_season_contract(pg_temp.id('loc_b1'), pg_temp.id('c_b'), 'B spring', date '2031-04-01',
  date '2031-04-30', 6000, 1)$$), '^ERR 42501 ', 'module off: no contract is saved');
select is(pg_temp.cnt('season_contracts'), 0::bigint, 'module off: contracts are hidden');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_b1', 'billing', true);
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-01-02')$$), '1', 'module on: the job drafts the month');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('invoices'), 1::bigint, 'org B: reads its contract invoice');
select is(pg_temp.cnt('invoices', $$contract_id = pg_temp.gid('con1')$$), 0::bigint, 'org B: never organization A''s');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
