-- Billing review fixes (20261223000100_billing, fixed in place): one allow and one deny or regression test per finding.
--   M1  the bookings trigger only records which bookings changed; a deferred constraint trigger prices them again and
--       syncs their lines at commit, invoices locked before charges (both sorted), in every billing path
--   M2  a booking line masks long digit runs, so a booking title never breaks an edit, an invoice or the job; the job
--       runs each contract on its own and counts the failures (SQLSTATE only)
--   L1  the contract cursor never passes an empty month or closes the current month early; a catch-up draft takes
--       bookings attached to an invoiced month; the 500-line cap leaves the rest for the next run and says so; a
--       booking is drafted once, so a deleted draft is not made again
--   L2  set_series_customer locks the series' invoices and charges before the "no live line" check
--   L3  create_invoice_from_bookings locks only charges of its organization and location
--   L4  attach_contract_bookings prices at most 1,000 bookings a call and says how many are left
--   L5  make_contract_invoices takes a location; billing_job_locations lists them for the route
--   L6  a billing write without a person in the organization is refused in plain words
--   L7  organization rows need billing on at at least one location of the organization
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(82);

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

create function pg_temp.today() returns date language sql stable as $f$ select (now() at time zone 'America/New_York')::date $f$;
grant execute on function pg_temp.today() to public;
-- totals_ok: invoices (owner's rights) whose money columns do not match their lines and payments.
create function pg_temp.totals_off() returns bigint language sql stable security definer set search_path = '' as $f$
  select count(*) from public.invoices i
  where i.subtotal_cents <> (select coalesce(sum(l.amount_cents), 0) from public.invoice_lines l where l.invoice_id = i.id)
     or i.total_cents <> i.subtotal_cents + i.tax_cents
     or i.amount_paid_cents <> (select coalesce(sum(p.amount_cents), 0) from public.payments p where p.invoice_id = i.id)
     or i.balance_cents <> i.total_cents - i.amount_paid_cents $f$;
grant execute on function pg_temp.totals_off() to public;
insert into public.billing_settings (organization_id, invoice_prefix, payment_terms_days, tax_rate_bp)
values (pg_temp.id('org_a'), 'RR', 30, 1300);

-- ---------------------------------------------------------------------------
-- M1: the row trigger records, the deferred trigger prices and syncs at commit
-- ---------------------------------------------------------------------------
select pg_temp.mkbook('m1a', 'loc_a1', 'space_a1_lane', 'rental', '2031-05-06 10:00-04', '2031-05-06 11:00-04');
select pg_temp.mkbook('m1b', 'loc_a1', 'space_a1_lane', 'rental', '2031-05-07 10:00-04', '2031-05-07 11:00-04');
select pg_temp.mkbook('m1c', 'loc_a1', 'space_a1_lane', 'rental', '2031-05-08 10:00-04', '2031-05-08 11:00-04');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select string_agg(amount_cents::text, ',') from (
  select (public.set_booking_customer(x, pg_temp.id('c_a1'))).amount_cents from unnest(array[pg_temp.id('m1a'), pg_temp.id('m1b')]) x) s)$$),
  '6000,6000', 'M1 setup: two priced bookings (m1c has no customer)');
select matches(pg_temp.keep('inv_m1', $$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('m1a'), pg_temp.id('m1b')], gen_random_uuid())$$), '^[0-9a-f-]{36}$', 'M1 setup: both on one draft');
select pg_temp.act_as('postgres');

select is((select tgconstraint = 0 and (tgtype & 1) = 1 from pg_trigger
           where tgrelid = 'public.bookings'::regclass and tgname = 'bookings_billing'), true,
  'M1: bookings_billing is a plain row trigger');
select is((select tgconstraint <> 0 and tgdeferrable and tginitdeferred and (tgtype & 1) = 1 from pg_trigger
           where tgrelid = 'public.bookings'::regclass and tgname = 'bookings_billing_sync'), true,
  'M1: bookings_billing_sync is a deferrable, initially deferred constraint trigger (it runs at commit)');
select is(pg_get_functiondef('private.tg_bookings_billing()'::regprocedure)
            ~* '(for update|for share|reprice_charge|sync_booking_line|lock_booking_billing|public\.invoices)', false,
  'M1: the row trigger takes no invoice or charge lock: it only records the booking');
select ok((select strpos(d, 'perform private.lock_booking_billing(v_ids)') between 1 and strpos(d, 'reprice_charge(v_ids[k]') - 1
           from (select pg_get_functiondef('private.process_billing_booking_changes()'::regprocedure) d) x),
  'M1: at commit every invoice and charge is locked first, then each booking is priced again');
select ok((select strpos(d, 'from public.invoices i where i.id = any (v_locked) order by i.id for update')
                  between 1 and strpos(d, 'from public.booking_charges c where c.booking_id = any (p_booking_ids) order by c.booking_id for update') - 1
           from (select pg_get_functiondef('private.lock_booking_billing(uuid[])'::regprocedure) d) x),
  'M1: the one lock order: invoices sorted by id, then charges sorted by booking id');
select ok((select strpos(d, 'lock_booking_billing(array[p_booking_id])') between 1
                  and strpos(d, 'booking_charges c where c.booking_id = p_booking_id for update') - 1
           from (select pg_get_functiondef('private.reprice_charge(uuid, boolean)'::regprocedure) d) x)
      and (select strpos(d, 'lock_booking_billing(array[p_booking_id])') between 1 and strpos(d, 'insert into public.booking_charges') - 1
           from (select pg_get_functiondef('private.write_charge(uuid, uuid, uuid, uuid)'::regprocedure) d) x)
      and (select strpos(d, 'lock_booking_billing(array[p_booking_id])') between 1
                  and strpos(d, 'booking_charges c where c.booking_id = p_booking_id for update') - 1
           from (select pg_get_functiondef('public.set_booking_price(uuid, bigint)'::regprocedure) d) x)
      and (select d !~ 'booking_charges c where c.booking_id = p_booking_id for update'
                  and strpos(d, 'for update') between 1 and strpos(d, 'lock_booking_billing') - 1
           from (select pg_get_functiondef('public.set_booking_customer(uuid, uuid)'::regprocedure) d) x),
  'M1: reprice, write_charge, set_booking_price and set_booking_customer (booking row first) lock the invoice before the charge');
select is((select string_agg(p.proname, ',' order by p.proname) from pg_proc p
           where p.oid in ('public.attach_contract_bookings(uuid, uuid[], uuid[])'::regprocedure,
                           'public.set_series_customer(uuid, uuid)'::regprocedure,
                           'public.save_season_contract(uuid, uuid, text, date, date, bigint, integer, uuid)'::regprocedure,
                           'private.sync_booking_line(uuid, boolean)'::regprocedure)
             and pg_get_functiondef(p.oid) ~ 'lock_booking_billing\('),
  'attach_contract_bookings,save_season_contract,set_series_customer,sync_booking_line',
  'M1: the contract, series and sync paths take the same locks first');
update public.bookings set end_at = end_at + interval '30 minutes' where id = pg_temp.id('m1a');
update public.bookings set title = 'Renamed m1b' where id = pg_temp.id('m1b');
update public.bookings set title = 'Renamed m1c' where id = pg_temp.id('m1c');
select is((select string_agg(q.booking_id::text || ' ' || q.reprice, ',' order by q.reprice desc)
           from private.billing_booking_changes q where q.txid = txid_current()),
  pg_temp.id('m1a') || ' true,' || pg_temp.id('m1b') || ' false',
  'M1: the row trigger records the moved booking (price again) and the renamed one (sync); one without a charge records nothing');
select is(pg_temp.oval($$(select string_agg(unit_cents::text, ',' order by sort_order) from public.invoice_lines
  where invoice_id = pg_temp.gid('inv_m1'))$$), '6000,6000', 'M1: nothing is priced or synced before the commit-time pass');
set constraints public.bookings_billing_sync immediate;
set constraints public.bookings_billing_sync deferred;
select is(pg_temp.oval($$(select string_agg(unit_cents || ' ' || split_part(description, ',', 1), ',' order by sort_order)
  from public.invoice_lines where invoice_id = pg_temp.gid('inv_m1'))$$), '9000 Booking m1a,6000 Renamed m1b',
  'M1: at commit the moved booking is priced again and the renamed one synced, on the same draft');
select is(pg_temp.oval($$(select subtotal_cents from public.invoices where id = pg_temp.gid('inv_m1'))$$), '15000',
  'M1: the draft''s totals follow');
select is((select count(*) from private.billing_booking_changes), 0::bigint, 'M1: the pass leaves nothing recorded');
savepoint m1_sp;
update public.bookings set title = 'Rolled back' where id = pg_temp.id('m1a');
rollback to savepoint m1_sp;
select is((select count(*) from private.billing_booking_changes), 0::bigint, 'M1: a rolled-back change leaves nothing recorded');
-- Two bookings of one draft cancelled in one statement (cancel_booking_series shape): one pass, both leave the draft.
update public.bookings set status = 'cancelled', cancelled_at = now() where id in (pg_temp.id('m1a'), pg_temp.id('m1b'));
set constraints public.bookings_billing_sync immediate;
set constraints public.bookings_billing_sync deferred;
select is(pg_temp.oval($$(select count(*) || ' ' || (select subtotal_cents from public.invoices where id = pg_temp.gid('inv_m1'))
  from public.invoice_lines where invoice_id = pg_temp.gid('inv_m1'))$$), '0 0', 'M1: cancelled bookings leave the draft at commit');
select is(pg_temp.totals_off(), 0::bigint, 'M1: every invoice still matches its lines');

-- ---------------------------------------------------------------------------
-- M2: long digit runs in a booking line are masked; the job runs each contract on its own
-- ---------------------------------------------------------------------------
select is(private.mask_long_numbers('PO 1234567890123'), 'PO #0123', 'M2: a 13-digit run shows as # and its last 4 digits');
select is(private.mask_long_numbers('4111 1111 1111 1111 and 4111-1111-1111-1112 end'), '#1111 and #1112 end',
  'M2: every run, with spaces or dashes');
select is(private.mask_long_numbers('Call 555-0101, PO 123456789012'), 'Call 555-0101, PO 123456789012',
  'M2: a phone number or a 12-digit run is left as it is');
select pg_temp.mkbook('m2a', 'loc_a1', 'space_a1_lane', 'rental', '2031-06-02 10:00-04', '2031-06-02 11:00-04');
update public.bookings set title = 'PO 1234567890123' where id = pg_temp.id('m2a');
select is(private.no_card_number(private.booking_line_text(pg_temp.id('m2a'))), true, 'M2: the line text always passes no_card_number');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('m2a'), pg_temp.id('c_a1')))$$), '1',
  'M2: a customer on a booking titled with a long number');
select matches(pg_temp.keep('inv_m2', $$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('m2a')], gen_random_uuid())$$), '^[0-9a-f-]{36}$', 'M2: it goes on an invoice');
select pg_temp.act_as('postgres');
select matches(pg_temp.oval($$(select description from public.invoice_lines where booking_id = pg_temp.id('m2a') and live)$$),
  '^PO #0123, A1 Lane 1, ', 'M2: its line shows the number masked');
update public.bookings set title = 'Smith, PO 9876543210987' where id = pg_temp.id('m2a');
select is(pg_temp.x('set constraints public.bookings_billing_sync immediate'), 'ok',
  'M2: a scheduler rename to a long number on a draft commits (the line follows, masked)');
set constraints public.bookings_billing_sync deferred;
select matches(pg_temp.oval($$(select description from public.invoice_lines where booking_id = pg_temp.id('m2a') and live)$$),
  '^Smith, PO #0987, ', 'M2: the draft line was rewritten');

-- ---------------------------------------------------------------------------
-- L1: the cursor, catch-up drafts, early months, a booking drafted once (contract at A1, owner rights)
-- ---------------------------------------------------------------------------
insert into public.season_contracts (id, organization_id, location_id, customer_id, name, starts_on, ends_on, hourly_cents,
                                     bill_day, status, activated_at)
values (pg_temp.id('conl'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('c_a2'), 'Winter L1', '2031-01-01',
        '2031-03-31', 5000, 5, 'active', now());
create function pg_temp.lbook(p_key text, p_start timestamptz) returns bigint language sql as $f$
  select pg_temp.mkbook(p_key, 'loc_a1', 'space_a1', 'practice', p_start, p_start + interval '1 hour');
  select (private.write_charge(pg_temp.id(p_key), pg_temp.id('c_a2'), pg_temp.id('conl'), null)).amount_cents $f$;
create function pg_temp.ldraft(p_today date, p_force boolean default false) returns text language sql as $f$
  select row(d.drafted, d.more)::text from private.draft_contract_invoices(pg_temp.id('conl'), p_today, p_force, 24) d $f$;
create function pg_temp.lcursor() returns text language sql as $f$
  select coalesce(last_invoiced_month::text, 'none') from public.season_contracts where id = pg_temp.id('conl') $f$;
select is(pg_temp.lbook('lf1', '2031-02-10 10:00-05'), 5000::bigint, 'L1 setup: a February booking on the contract');
select is(pg_temp.ldraft('2031-02-06'), '(1,f)', 'L1: February is drafted while January is empty');
select is(pg_temp.lcursor(), 'none', 'L1: the cursor never moves past the empty January');
select is(pg_temp.lbook('lj1', '2031-01-20 10:00-05'), 5000::bigint, 'L1 setup: a January booking attached later');
select is(pg_temp.ldraft('2031-02-07'), '(1,f)', 'L1: it is drafted in January''s own invoice');
select is((select string_agg(coalesce(period_month::text, 'catch-up'), ',' order by period_month)
           from public.invoices where contract_id = pg_temp.id('conl')), '2031-01-01,2031-02-01', 'L1: one draft per month so far');
select is(pg_temp.lcursor(), '2031-02-01', 'L1: then the cursor moves over January and February');
select is(pg_temp.lbook('lf2', '2031-02-12 10:00-05'), 5000::bigint, 'L1 setup: a February booking attached after its draft');
select is(pg_temp.ldraft('2031-02-08'), '(1,f)', 'L1: a catch-up draft takes it');
select is((select i.period_month is null from public.invoice_lines l join public.invoices i on i.id = l.invoice_id
           where l.booking_id = pg_temp.id('lf2') and l.live), true, 'L1: the catch-up draft has no month (February keeps its one)');
select is(pg_temp.lbook('lm1', '2031-03-03 10:00-05'), 5000::bigint, 'L1 setup: a March booking');
select is(pg_temp.ldraft('2031-03-02', true), '(1,f)', 'L1: generate now drafts March before its bill day');
select is(pg_temp.lcursor(), '2031-02-01', 'L1: an early draft never closes the current month');
select is(pg_temp.lbook('lm2', '2031-03-20 10:00-05'), 5000::bigint, 'L1 setup: a March booking attached after the early draft');
select is(pg_temp.ldraft('2031-03-05'), '(1,f)', 'L1: on March''s bill day it is drafted (catch-up)');
select is(pg_temp.lcursor(), '2031-03-01', 'L1: and March closes');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.delete_draft_invoice((select l.invoice_id from public.invoice_lines l where l.booking_id = pg_temp.id('lm2') and l.live))$$),
  '', 'L1: the catch-up draft deleted');
select pg_temp.act_as('postgres');
select is(pg_temp.ldraft('2031-03-06'), '(0,f)', 'L1: a deleted draft is not made again (each booking is drafted once)');
select is(pg_temp.ldraft('2031-04-06'), '(0,f)', 'L1: after the season, nothing more');
select is((select status from public.season_contracts where id = pg_temp.id('conl')), 'completed',
  'L1: nothing left to draft: the contract is completed');

-- ---------------------------------------------------------------------------
-- L2: set_series_customer locks before it checks
-- ---------------------------------------------------------------------------
select pg_temp.mkseries('ser_l2', 'loc_a1', 'space_a1_lane');
select pg_temp.mkbook('l2a', 'loc_a1', 'space_a1_lane', 'practice', '2031-06-10 06:00-04', '2031-06-10 07:00-04', 'ser_l2');
select pg_temp.mkbook('l2b', 'loc_a1', 'space_a1_lane', 'practice', '2031-06-11 06:00-04', '2031-06-11 07:00-04', 'ser_l2');
select pg_temp.mkbook('l2c', 'loc_a1', 'space_a1_lane', 'practice', '2031-06-12 06:00-04', '2031-06-12 07:00-04', 'ser_l2');
select ok((select strpos(d, 'perform private.lock_booking_billing(v_ids)') between 1
                  and strpos(d, 'delete from public.booking_series_customers') - 1
           from (select pg_get_functiondef('public.set_series_customer(uuid, uuid)'::regprocedure) d) x),
  'L2: the series'' invoices and charges are locked before the "no live line" check and the delete');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.set_series_customer(pg_temp.id('ser_l2'), pg_temp.id('c_a1'))$$), '3', 'L2: the series gets a customer');
select matches(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), array[pg_temp.id('l2a')],
  gen_random_uuid())$$), '^[0-9a-f-]{36}$', 'L2: one of its bookings on a draft');
select is(pg_temp.v($$public.set_series_customer(pg_temp.id('ser_l2'), null)$$), '2', 'L2: taking it off removes the other two');
select is(pg_temp.oval($$(select count(*) from public.booking_charges where booking_id = pg_temp.id('l2a'))$$), '1',
  'L2: the booking on a live invoice keeps its customer');
select pg_temp.act_as('postgres');

-- ---------------------------------------------------------------------------
-- L3: create_invoice_from_bookings locks only its location's charges
-- ---------------------------------------------------------------------------
select matches(pg_get_functiondef('public.create_invoice_from_bookings(uuid, uuid, uuid[], uuid)'::regprocedure),
  'where c\.booking_id = any \(p_booking_ids\) and c\.organization_id = v_l\.organization_id and c\.location_id = v_l\.id\s+order by c\.booking_id for update',
  'L3: the charge lock is filtered to the organization and location');
select pg_temp.mkbook('l3a2', 'loc_a2', 'space_a2', 'practice', '2031-06-10 06:00-05', '2031-06-10 07:00-05');
select pg_temp.charge('l3a2', 'c_a1', 1000);
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), array[pg_temp.id('l3a2')],
  gen_random_uuid())$$), '^ERR 22023 unknown booking at this location', 'L3: another location''s booking is refused');
select pg_temp.act_as('postgres');

-- ---------------------------------------------------------------------------
-- M2 (job) and L5: a failing contract is rolled back alone; one location per call
-- ---------------------------------------------------------------------------
insert into public.season_contracts (id, organization_id, location_id, customer_id, name, starts_on, ends_on, hourly_cents,
                                     bill_day, status, activated_at) values
  (pg_temp.id('j1'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('c_a2'), 'J one', '2031-01-01', '2031-01-31', 6000, 1, 'active', now()),
  (pg_temp.id('j2'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('c_a2'), 'J two', '2031-01-01', '2031-01-31', 6000, 1, 'active', now()),
  (pg_temp.id('l5a'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('c_a1'), 'L5 A1', '2031-01-01', '2031-01-31', 6000, 1, 'active', now());
select pg_temp.mkbook('jb1', 'loc_a2', 'space_a2', 'practice', '2031-01-14 06:00-06', '2031-01-14 07:00-06');
select pg_temp.mkbook('jb2', 'loc_a2', 'space_a2', 'practice', '2031-01-15 06:00-06', '2031-01-15 07:00-06');
select is((select string_agg((private.write_charge(pg_temp.id(k), pg_temp.id('c_a2'), pg_temp.id(c), null)).amount_cents::text, ',')
           from (values ('jb1', 'j1'), ('jb2', 'j2')) v (k, c)), '6000,6000', 'M2 setup: one booking on each contract at A2');
-- jb2 cannot be billed (as an imported booking): its contract fails in the job.
create or replace function private.booking_billable(p_booking_id uuid) returns boolean language sql stable security definer
set search_path = '' as $f$ select p_booking_id is distinct from md5('rec-reports-test-fixture:jb2')::uuid $f$;
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v($$(select count(*) from public.billing_job_locations(10))$$), '^ERR 42501 ',
  'L5: a signed-in user cannot list the job''s locations');
select pg_temp.act_as('service_role');
select is((select string_agg(x::text, ',' order by x) from public.billing_job_locations(10) x),
  least(pg_temp.id('loc_a1'), pg_temp.id('loc_a2')) || ',' || greatest(pg_temp.id('loc_a1'), pg_temp.id('loc_a2')),
  'L5: the job''s locations: billing on and an active contract (B1 has none yet)');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-02-02', pg_temp.id('loc_a2'))$$), '1',
  'M2: the job drafts the good contract at A2');
select pg_temp.act_as('postgres');
select is((select string_agg(status || ' ' || contracts_seen || ' ' || drafted_count || ' ' || failed_count || ' ' || coalesce(note, '-'), ';')
           from public.billing_job_runs where location_id = pg_temp.id('loc_a2')),
  'succeeded 2 1 1 1 contract failed (SQLSTATE 22023)', 'M2: one failed contract is counted, by SQLSTATE only, and the run goes on');
select is((select count(*) from public.invoices where contract_id = pg_temp.id('j1'))
          || ' ' || (select count(*) from public.invoices where contract_id = pg_temp.id('j2')), '1 0',
  'M2: the good contract''s draft is kept, the failed one''s rolled back');
select is((select count(*) from public.billing_job_runs where location_id = pg_temp.id('loc_a1')), 0::bigint,
  'L5: with a location, only that location runs');
create or replace function private.booking_billable(p_booking_id uuid) returns boolean language sql stable security definer
set search_path = '' as $f$ select true $f$;
select pg_temp.act_as('service_role');
select is((select string_agg(x::text, ',' order by n) from public.billing_job_locations(10) with ordinality t (x, n)),
  pg_temp.id('loc_a1') || ',' || pg_temp.id('loc_a2'), 'L5: the location that never ran comes first');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-01-02', pg_temp.id('loc_a1'))$$), '0', 'L5: A1 on its own');
select is((select string_agg(x::text, ',' order by n) from public.billing_job_locations(10) with ordinality t (x, n)),
  pg_temp.id('loc_a2') || ',' || pg_temp.id('loc_a1'), 'L5: then the oldest finished run comes first');
select pg_temp.act_as('postgres');
select is(private.max_job_locations_per_call(), 50, 'L5: without a location, at most 50 locations a call');
select matches(pg_get_functiondef('public.make_contract_invoices(date, uuid)'::regprocedure),
  'limit private\.max_job_locations_per_call\(\)', 'L5: and the loop is bounded by it');

-- ---------------------------------------------------------------------------
-- L1 (cap): at most 500 lines; the rest wait for the next run, and the note says so (organization B)
-- ---------------------------------------------------------------------------
insert into public.season_contracts (id, organization_id, location_id, customer_id, name, starts_on, ends_on, hourly_cents,
                                     bill_day, status, activated_at)
values (pg_temp.id('cap'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('c_b'), 'Cap', '2031-04-01', '2031-04-30', 1000, 1,
        'active', now());
insert into public.bookings (id, organization_id, location_id, space_id, title, kind, start_at, end_at, created_by_person_id,
                             client_submission_id)
select md5('rec-reports-test-fixture:cap' || n)::uuid, pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('space_b1'), 'Cap ' || n,
       'practice', timestamptz '2031-04-01 00:00-06' + n * interval '1 hour', timestamptz '2031-04-01 00:30-06' + n * interval '1 hour',
       pg_temp.id('p_orgadmin_b'), md5('rec-reports-test-fixture:cap_csid' || n)::uuid
from generate_series(0, 500) n;
insert into public.booking_charges (organization_id, location_id, booking_id, customer_id, contract_id, amount_cents, price_source,
                                    priced_at)
select pg_temp.id('org_b'), pg_temp.id('loc_b1'), md5('rec-reports-test-fixture:cap' || n)::uuid, pg_temp.id('c_b'), pg_temp.id('cap'),
       500, 'contract', now()
from generate_series(0, 500) n;
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-05-02', pg_temp.id('loc_b1'))$$), '1', 'L1 cap: one April draft');
select pg_temp.act_as('postgres');
select is((select count(*) || ' ' || max(r.note) from public.invoice_lines l join public.invoices i on i.id = l.invoice_id
           cross join (select note from public.billing_job_runs where location_id = pg_temp.id('loc_b1')) r
           where i.contract_id = pg_temp.id('cap')),
  '500 some bookings or contracts were left for the next run', 'L1 cap: 500 lines, and the run says the rest wait');
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.make_contract_invoices(date '2031-05-03', pg_temp.id('loc_b1'))$$), '1', 'L1 cap: the next run drafts the rest');
select pg_temp.act_as('postgres');
select is((select string_agg(coalesce(i.period_month::text, 'catch-up') || ' ' || (select count(*) from public.invoice_lines l where l.invoice_id = i.id),
                             ',' order by i.period_month nulls last)
           from public.invoices i where i.contract_id = pg_temp.id('cap'))
          || ' ' || (select status from public.season_contracts where id = pg_temp.id('cap')),
  '2031-04-01 500,catch-up 1 completed', 'L1 cap: every booking drafted once, then the contract completes');

-- ---------------------------------------------------------------------------
-- L4: at most 1,000 bookings priced per attach call (three weekly bookings of 400 at A2)
-- ---------------------------------------------------------------------------
select pg_temp.mkseries('s4' || x, 'loc_a2', 'space_a2') from unnest(array['a', 'b', 'c']) x;
insert into public.bookings (id, organization_id, location_id, space_id, series_id, title, kind, start_at, end_at, created_by_person_id)
select md5('rec-reports-test-fixture:l4b' || n)::uuid, pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('space_a2'),
       pg_temp.id('s4' || (array['a', 'b', 'c'])[n / 400 + 1]), 'L4 ' || n, 'practice',
       timestamptz '2031-07-01 00:00-05' + n * interval '1 hour', timestamptz '2031-07-01 00:30-05' + n * interval '1 hour',
       pg_temp.id('p_orgadmin_a')
from generate_series(0, 1199) n;
insert into public.booking_series_customers (organization_id, location_id, series_id, customer_id)
select pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('s4' || x), pg_temp.id('c_a2') from unnest(array['a', 'b', 'c']) x;
insert into public.booking_charges (organization_id, location_id, booking_id, customer_id, amount_cents, price_source, priced_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a2'), md5('rec-reports-test-fixture:l4b' || n)::uuid, pg_temp.id('c_a2'), null, null, null
from generate_series(0, 1199) n;
insert into public.season_contracts (id, organization_id, location_id, customer_id, name, starts_on, ends_on, hourly_cents, bill_day)
values (pg_temp.id('con4'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('c_a2'), 'Summer L4', '2031-07-01', '2031-09-30', 2000, 1);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.attach_contract_bookings(pg_temp.id('con4'), '{}', array[pg_temp.id('s4a'), pg_temp.id('s4b'), pg_temp.id('s4c')])$$),
  '(1000,200)', 'L4: 1,000 bookings priced, 200 left');
select is(pg_temp.v($$public.attach_contract_bookings(pg_temp.id('con4'), '{}', array[pg_temp.id('s4a'), pg_temp.id('s4b'), pg_temp.id('s4c')])$$),
  '(200,0)', 'L4: the next call carries on');
select is(pg_temp.v($$public.attach_contract_bookings(pg_temp.id('con4'), '{}', array[pg_temp.id('s4a'), pg_temp.id('s4b'), pg_temp.id('s4c')])$$),
  '(0,0)', 'L4: then nothing is left');
select pg_temp.act_as('postgres');
select is((select count(*) || ' ' || min(amount_cents) || ' ' || max(amount_cents) from public.booking_charges
           where contract_id = pg_temp.id('con4')), '1200 1000 1000', 'L4: every booking ends up on the contract, at its rate');

-- ---------------------------------------------------------------------------
-- L6: a billing write needs a person in the organization
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_platform');
select is(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), 'Platform Co')$$),
  'ERR 42501 Billing changes need a staff profile in this organization', 'L6: a platform admin without a person cannot add a customer');
select is(pg_temp.v($$public.create_manual_invoice(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), gen_random_uuid())$$),
  'ERR 42501 Billing changes need a staff profile in this organization', 'L6: or make an invoice');
select is(pg_temp.v($$public.update_invoice_notes(pg_temp.gid('inv_m1'), 'Hello')$$),
  'ERR 42501 Billing changes need a staff profile in this organization', 'L6: or change one');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), 'Staff Co')$$), '^[0-9a-f-]{36}$',
  'L6: the organization admin (a person) can');

-- ---------------------------------------------------------------------------
-- L7: organization rows need billing on at one of the organization's locations
-- ---------------------------------------------------------------------------
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'billing', false);
select pg_temp.module('loc_a2', 'billing', false);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('customers') || ' ' || pg_temp.cnt('billing_settings'), '0 0',
  'L7: billing off everywhere: an organization-scope grant reads no customers and no settings');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), 'Off Co')$$), '^ERR 42501 not allowed',
  'L7: and saves no customer');
select matches(pg_temp.v($$public.save_billing_settings(pg_temp.id('org_a'), 'RR', 30, 0)$$), '^ERR 42501 not allowed',
  'L7: nor the settings');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a2', 'billing', true);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('customers') > 0 and pg_temp.cnt('billing_settings') > 0, true, 'L7: billing on at A2: they read again');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), 'On Co')$$), '^[0-9a-f-]{36}$', 'L7: and save again');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'billing', true);

select * from finish();
rollback;
