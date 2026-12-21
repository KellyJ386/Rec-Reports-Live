-- Billing (20261223000100_billing): settings, customers, rate cards and prices. Who can save settings, customers and
-- rate cards (allow and deny per role, the admin tier at aal2, cross-organization isolation), what each role can read,
-- the field checks (card numbers, prefix, tax, prime time, ties), the price worked out in the database (most specific
-- card, prime time in local time, clock changes, flat amount, no card = a reason), audit redaction, no direct writes,
-- the write limit and the module switch.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(80);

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

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.save_billing_settings(pg_temp.id('org_a'), 'rr', 14, 500, 'HST', 'Pay to A', 'Thanks')$$), '',
  'settings: the organization admin saves them (prefix upper-cased)');
select is(pg_temp.oval($$(select invoice_prefix || ' ' || payment_terms_days || ' ' || tax_rate_bp || ' ' || tax_label
  from public.billing_settings where organization_id = pg_temp.id('org_a'))$$), 'RR 14 500 HST', 'settings: stored as given');
select matches(pg_temp.v($$public.save_billing_settings(pg_temp.id('org_a'), 'R-R', 14, 500)$$), '^ERR 22023 ',
  'settings: a prefix of letters and digits only');
select matches(pg_temp.v($$public.save_billing_settings(pg_temp.id('org_a'), 'RR', 121, 500)$$), '^ERR 22023 ',
  'settings: payment terms at most 120 days');
select matches(pg_temp.v($$public.save_billing_settings(pg_temp.id('org_a'), 'RR', 14, 2501)$$), '^ERR 22023 a tax rate is 0% to 25%$',
  'settings: a tax rate at most 25%');
select matches(pg_temp.v($$public.save_billing_settings(pg_temp.id('org_a'), 'RR', 14, 500, null, 'Card 4111 1111 1111 1111')$$),
  '^ERR 22023 a card or account number', 'settings: no card number in remit-to');
select matches(pg_temp.v($$public.save_billing_settings(pg_temp.id('org_b'), 'RR', 14, 500)$$), '^ERR 42501 ',
  'settings: never for another organization');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select matches(pg_temp.v($$public.save_billing_settings(pg_temp.id('org_a'), 'RR', 14, 500)$$), '^ERR 42501 ',
  'settings: the admin tier needs two-step sign-in');
select pg_temp.act_as('u_locadmin_a1');
select matches(pg_temp.v($$public.save_billing_settings(pg_temp.id('org_a'), 'RR', 14, 500)$$), '^ERR 42501 ',
  'settings: a location admin cannot save the organization''s settings');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v($$public.save_billing_settings(pg_temp.id('org_a'), 'RR', 14, 500)$$), '^ERR 42501 ',
  'settings: billing edit is not enough');
select is(pg_temp.cnt('billing_settings'), 1::bigint, 'settings: billing edit at A1 reads its organization''s');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('billing_settings'), 1::bigint, 'settings: billing view reads them');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('billing_settings'), 0::bigint, 'settings: no billing access reads nothing');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('billing_settings'), 0::bigint, 'settings: another organization reads nothing');
select pg_temp.act_as('anon');
select matches(pg_temp.v($$public.save_billing_settings(pg_temp.id('org_a'), 'RR', 14, 500)$$), '^ERR 42501 ',
  'settings: anon cannot call it');

-- ---------------------------------------------------------------------------
-- Customers
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('c_new', $$public.save_customer(pg_temp.id('org_a'), 'North Stars', 'Nia North', 'NIA@Example.TEST',
  '555-0199', '9 North St', 'Pays by check')$$), '^[0-9a-f-]{36}$', 'customers: billing edit at one location creates one');
select is(pg_temp.oval($$(select email from public.customers where id = pg_temp.gid('c_new'))$$), 'nia@example.test',
  'customers: the email is stored in lower case');
select is(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), 'North Stars HC', 'Nia North', null, null, null, null,
  pg_temp.gid('c_new'))$$), pg_temp.gid('c_new')::text, 'customers: edit keeps the id');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), 'riverside hockey')$$), '^ERR 22023 a customer with that name',
  'customers: one active customer per name (case ignored)');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), 'Somebody', null, 'not-an-email')$$), '^ERR 22023 ',
  'customers: an email must look like one');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), 'Somebody', null, null, null, null, 'card 4111111111111111')$$),
  '^ERR 22023 a card or account number', 'customers: no card number in notes');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), '')$$), '^ERR 22023 ', 'customers: a name is required');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_b'), 'Elsewhere')$$), '^ERR 42501 ',
  'customers: never in another organization');
select is(pg_temp.cnt('customers', $$organization_id = pg_temp.id('org_a')$$), 3::bigint,
  'customers: billing edit reads its organization''s customers');
select is(pg_temp.cnt('customers', $$organization_id = pg_temp.id('org_b')$$), 0::bigint,
  'customers: never another organization''s');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), 'Viewer Made')$$), '^ERR 42501 ',
  'customers: billing view cannot create one');
select is(pg_temp.cnt('customers'), 3::bigint, 'customers: billing view reads them');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('customers'), 0::bigint, 'customers: no billing access reads none');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), 'Staff Made')$$), '^ERR 42501 ',
  'customers: no billing access cannot create one');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('customers'), 1::bigint, 'customers: organization B reads only its own');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_b'), 'Renamed', null, null, null, null, null, pg_temp.id('c_a1'))$$),
  '^ERR 42501 ', 'customers: another organization''s customer cannot be edited by id');
select matches(pg_temp.v($$public.archive_customer(pg_temp.id('c_a1'))$$), '^ERR 42501 ',
  'customers: or archived');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.archive_customer(pg_temp.gid('c_new'))$$), '', 'customers: billing edit archives one');
select is(pg_temp.cnt('customers', $$id = pg_temp.gid('c_new') and archived_at is not null$$), 1::bigint,
  'customers: archived (the row stays)');
select is(pg_temp.v($$public.archive_customer(pg_temp.gid('c_new'), false)$$), '', 'customers: and restores it');
-- Audit: contact fields are redacted.
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log where table_name = 'customers' and row_id = pg_temp.gid('c_new')::text
           and (coalesce(new_row::text, '') ~* 'nia north|9 north st|555-0199|pays by check|nia@' or coalesce(old_row::text, '') ~* 'nia north|9 north st|555-0199|pays by check|nia@')),
  0::bigint, 'customers: contact name, email, phone, address and notes never reach the audit log');
select is((select new_row ->> 'email' from public.audit_log where table_name = 'customers' and row_id = pg_temp.gid('c_new')::text
           and action = 'insert'), '[redacted]', 'customers: the email shows as redacted');
select is((select count(*) from public.audit_log where table_name = 'billing_settings'
           and (coalesce(new_row::text, '') like '%Pay to A%' or coalesce(new_row::text, '') like '%Thanks%')),
  0::bigint, 'settings: remit-to and the footer never reach the audit log');

-- ---------------------------------------------------------------------------
-- Rate cards
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_locadmin_a1');
select matches(pg_temp.keep('rc_lane', $$public.save_rate_card(pg_temp.id('loc_a1'), 'Lane rental', 7000, pg_temp.id('space_a1_lane'),
  'rental')$$), '^[0-9a-f-]{36}$', 'rate cards: a location admin saves one');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a1'), 'Lane rental twin', 7500, pg_temp.id('space_a1_lane'), 'rental')$$),
  '^ERR 22023 another active rate card', 'rate cards: no two active cards for the same space, kind and dates');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a1'), 'Lane next year', 7500, pg_temp.id('space_a1_lane'), 'rental',
  0, null, null, null, null, date '2040-01-01')$$), '^ERR 22023 another active rate card',
  'rate cards: a card with no end date overlaps every later date');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a1'), 'Lane event 2040', 7500, pg_temp.id('space_a1_lane'), 'event',
  0, null, null, null, null, date '2040-01-01', date '2040-12-31')$$), '^[0-9a-f-]{36}$', 'rate cards: another kind is fine');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a1'), 'Lane event 2041', 7600, pg_temp.id('space_a1_lane'), 'event',
  0, null, null, null, null, date '2041-01-01')$$), '^[0-9a-f-]{36}$', 'rate cards: the same space and kind on later dates is fine');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a1'), 'Half prime', 7000, null, 'event', 0, '{6}', time '18:00')$$),
  '^ERR 22023 prime time needs', 'rate cards: prime time needs every part');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a1'), 'Backwards prime', 7000, null, 'event', 0, '{6}', time '20:00',
  time '18:00', 9000)$$), '^ERR 22023 ', 'rate cards: prime time ends after it starts');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a1'), 'Gym', 7000, pg_temp.id('space_a2'))$$),
  '^ERR 22023 unknown space', 'rate cards: the space must be at the location');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a1'), 'Too much', 10000001)$$), '^ERR 22023 ',
  'rate cards: at most $100,000.00 an hour');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a1'), 'Negative', -1)$$), '^ERR 22023 ',
  'rate cards: never negative');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a2'), 'Not mine', 5000)$$), '^ERR 42501 ',
  'rate cards: an A1 admin cannot save one at A2');
select is(pg_temp.v($$public.archive_rate_card(pg_temp.gid('rc_lane'))$$), '', 'rate cards: archived by the location admin');
select is(pg_temp.v($$public.archive_rate_card(pg_temp.gid('rc_lane'), false)$$), '', 'rate cards: and restored');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a1'), 'Manager card', 5000, null, 'program')$$), '^ERR 42501 ',
  'rate cards: billing edit cannot save one');
select matches(pg_temp.v($$public.archive_rate_card(pg_temp.gid('rc_lane'))$$), '^ERR 42501 ', 'rate cards: or archive one');
select is(pg_temp.cnt('rate_cards'), 5::bigint, 'rate cards: billing edit at A1 reads A1''s cards');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('rate_cards'), 5::bigint, 'rate cards: billing view reads them');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('rate_cards'), 0::bigint, 'rate cards: no billing access reads none');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('rate_cards'), 0::bigint, 'rate cards: another organization reads none');
select matches(pg_temp.v($$public.archive_rate_card(pg_temp.id('rc_std'))$$), '^ERR 42501 ',
  'rate cards: another organization cannot archive one');

-- ---------------------------------------------------------------------------
-- Prices (quote_booking): worked out in the database, in the location's local time
-- ---------------------------------------------------------------------------
select pg_temp.act_as('postgres');
-- Lane, rental, Tuesday 2031-05-06 10:00 to 11:30 New York: the lane card (70.00/h) beats the standard card.
select pg_temp.mkbook('q_lane', 'loc_a1', 'space_a1_lane', 'rental', '2031-05-06 10:00-04', '2031-05-06 11:30-04');
-- Pool, practice: no pool card for practices, so the standard card (60.00/h).
select pg_temp.mkbook('q_std', 'loc_a1', 'space_a1', 'practice', '2031-05-06 10:00-04', '2031-05-06 12:00-04');
-- Pool game on Saturday 2031-05-10 17:00 to 19:00: one hour at 90.00, one hour of prime time at 120.00, plus 15.00.
select pg_temp.mkbook('q_prime', 'loc_a1', 'space_a1', 'game', '2031-05-10 17:00-04', '2031-05-10 19:00-04');
-- Pool game Saturday 2031-03-08 23:00 EST to Sunday 04:00 EDT (the clocks go forward at 02:00): 4 real hours, of which
-- Saturday 23:00 to 24:00 is prime.
select pg_temp.mkbook('q_dst', 'loc_a1', 'space_a1', 'game', '2031-03-08 23:00-05', '2031-03-09 04:00-04');
-- Lane rental Sunday 2031-11-02 00:30 EDT to 02:30 EST (the clocks go back at 02:00): 3 real hours.
select pg_temp.mkbook('q_back', 'loc_a1', 'space_a1_lane', 'rental', '2031-11-02 00:30-04', '2031-11-02 02:30-05');
-- At A2: no rate card.
select pg_temp.mkbook('q_none', 'loc_a2', 'space_a2', 'rental', '2031-05-06 10:00-05', '2031-05-06 11:00-05');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level)
values (pg_temp.id('org_a'), pg_temp.id('p_staff_a2'), pg_temp.id('loc_a2'), 'billing', 'view');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select row(amount_cents, rate_card_name, price_source, minutes, prime_minutes)::text
  from public.quote_booking(pg_temp.id('q_lane')))$$), '(10500,"Lane rental",rate_card,90,0)',
  'prices: the most specific card (space and kind), for the booked minutes');
select is(pg_temp.v($$(select row(amount_cents, rate_card_name, minutes)::text from public.quote_booking(pg_temp.id('q_std')))$$),
  '(12000,Standard,120)', 'prices: no card for the space and kind, so the card for every space and kind');
select is(pg_temp.v($$(select row(amount_cents, minutes, prime_minutes)::text from public.quote_booking(pg_temp.id('q_prime')))$$),
  '(22500,120,60)', 'prices: prime minutes at the prime rate, plus the flat amount');
select is(pg_temp.v($$(select row(amount_cents, minutes, prime_minutes)::text from public.quote_booking(pg_temp.id('q_dst')))$$),
  '(40500,240,60)', 'prices: across the spring clock change, the real 4 hours; prime time in local time');
select is(pg_temp.v($$(select row(amount_cents, minutes)::text from public.quote_booking(pg_temp.id('q_back')))$$),
  '(21000,180)', 'prices: across the fall clock change, the real 3 hours');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v($$(select row(amount_cents, rate_card_id, reason)::text from public.quote_booking(pg_temp.id('q_none')))$$),
  '(,,"no rate card matches this booking")', 'prices: no card gives no price and a reason');
select matches(pg_temp.v($$(select count(*) from public.quote_booking(pg_temp.id('q_lane')))$$), '^ERR 42501 ',
  'prices: never for a location without billing access');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.v($$(select count(*) from public.quote_booking(pg_temp.id('q_lane')))$$), '^ERR 42501 ',
  'prices: never for another organization');
-- A card that starts later does not price an earlier booking; an archived card prices nothing.
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v($$public.archive_rate_card(pg_temp.gid('rc_lane'))$$), '', 'prices: the lane card archived');
select is(pg_temp.v($$(select rate_card_name from public.quote_booking(pg_temp.id('q_lane')))$$), 'Standard',
  'prices: an archived card no longer prices bookings');

-- ---------------------------------------------------------------------------
-- No direct writes; service_role reads nothing directly
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try($$insert into public.customers (organization_id, name) values (pg_temp.id('org_a'), 'Direct')$$), '42501',
  'direct writes: no insert on customers');
select is(pg_temp.affected($$update public.rate_cards set hourly_cents = 1$$), -1::bigint, 'direct writes: no update on rate cards');
select is(pg_temp.affected($$delete from public.billing_settings$$), -1::bigint, 'direct writes: no delete on settings');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('customers'), -1::bigint, 'service_role: no direct read of customers');
select is(pg_temp.cnt('rate_cards'), -1::bigint, 'service_role: no direct read of rate cards');
select pg_temp.act_as('anon');
select is(pg_temp.cnt('billing_settings'), -1::bigint, 'anon: no read of settings');

-- ---------------------------------------------------------------------------
-- Write limit and the module switch
-- ---------------------------------------------------------------------------
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select cmp_ok(pg_temp.fill('billing_config', 'u_manager_a1'), '>', 0::bigint, 'limit: billing_config filled for the manager');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v($$public.save_customer(pg_temp.id('org_a'), 'One too many')$$), '^ERR PT429 ',
  'limit: the next customer save is refused with PT429');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.module('loc_a1', 'billing', false);
select pg_temp.act_as('u_locadmin_a1');
select matches(pg_temp.v($$public.save_rate_card(pg_temp.id('loc_a1'), 'Off card', 5000, null, 'program')$$), '^ERR 42501 ',
  'module off: no rate card is saved at that location');
select is(pg_temp.cnt('rate_cards'), 0::bigint, 'module off: its rate cards are hidden');
select matches(pg_temp.v($$(select count(*) from public.quote_booking(pg_temp.id('q_std')))$$), '^ERR 42501 ',
  'module off: no quote');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'billing', true);
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.cnt('rate_cards'), 5::bigint, 'module back on: the cards show again');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
