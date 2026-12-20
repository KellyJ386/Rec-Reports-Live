-- Billing (20261223000100_billing): the gates. A booking is on at most one live invoice (a partial unique index, so the
-- second of two racing transactions fails even past the function checks); every invoice's totals equal the sum of its
-- lines and payments (a deferred constraint trigger, even for the owner); no API role can write any billing table, so
-- no client can write a money column; issued and void invoices are frozen; invoice numbers per organization and local
-- year from a locked counter; a booking that moves or is cancelled updates its draft line or marks an issued invoice
-- out of sync (a price by hand stays); events carry ids and amounts only; admin_attention's two billing counts (null
-- when billing is off).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(63);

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
select pg_temp.mkbook('k1', 'loc_a1', 'space_a1_lane', 'rental', '2031-05-06 10:00-04', '2031-05-06 11:00-04');
select pg_temp.mkbook('k2', 'loc_a1', 'space_a1_lane', 'rental', '2031-05-07 10:00-04', '2031-05-07 11:00-04');
select pg_temp.mkbook('k3', 'loc_a1', 'space_a1_lane', 'rental', '2031-05-08 10:00-04', '2031-05-08 11:00-04');
select pg_temp.mkbook('k4', 'loc_a1', 'space_a1_lane', 'rental', '2031-05-09 10:00-04', '2031-05-09 11:00-04');
select pg_temp.mkbook('k_unpriced', 'loc_a1', 'space_a1_lane', 'rental', '2031-05-10 10:00-04', '2031-05-10 11:00-04');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select string_agg(amount_cents::text, ',') from (
  select (public.set_booking_customer(x, pg_temp.id('c_a1'))).amount_cents from unnest(array[pg_temp.id('k1'), pg_temp.id('k2'),
  pg_temp.id('k3'), pg_temp.id('k4')]) x) s)$$), '6000,6000,6000,6000', 'setup: four priced bookings');
select is(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('k_unpriced'), pg_temp.id('c_a1')))$$), '1', 'setup: one more');
select is(pg_temp.v($$(select count(*) from public.set_booking_price(pg_temp.id('k_unpriced'), 0))$$), '1', 'setup: priced at 0 by hand');
select pg_temp.act_as('postgres');
-- Unpriced by the owner: no card for it any more (rate card archived) and the price cleared.
update public.booking_charges set amount_cents = null, price_source = null, priced_at = null where booking_id = pg_temp.id('k_unpriced');

-- ---------------------------------------------------------------------------
-- A booking is on at most one live invoice
-- ---------------------------------------------------------------------------
select is((select indexdef from pg_indexes where schemaname = 'public' and indexname = 'invoice_lines_live_booking_key'),
  'CREATE UNIQUE INDEX invoice_lines_live_booking_key ON public.invoice_lines USING btree (booking_id) WHERE (live AND (booking_id IS NOT NULL))',
  'one live invoice: a partial unique index on the live booking lines');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('g1', $$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('k1')], gen_random_uuid())$$), '^[0-9a-f-]{36}$', 'one live invoice: k1 on a draft');
select matches(pg_temp.keep('g2', $$public.create_manual_invoice(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), gen_random_uuid())$$),
  '^[0-9a-f-]{36}$', 'one live invoice: a second draft');
select matches(pg_temp.v($$public.add_invoice_line(pg_temp.gid('g2'), null, null, null, pg_temp.id('k1'))$$),
  '^ERR 22023 Booking k1 on .* is already on an invoice$', 'one live invoice: the function refuses k1 on the second draft');
select pg_temp.act_as('postgres');
-- What the second of two racing transactions meets after the function's own check: the index.
select is(pg_temp.try($$insert into public.invoice_lines (organization_id, location_id, invoice_id, line_type, booking_id, description,
  quantity_milli, unit_cents, amount_cents) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('g2'), 'booking',
  pg_temp.id('k1'), 'k1 again', 1000, 6000, 6000)$$), '23505', 'one live invoice: a second live line is refused by the index (owner''s rights too)');
select is(pg_temp.try($$update public.invoice_lines set live = false where booking_id = pg_temp.id('k1')$$), '23514',
  'one live invoice: a draft line cannot stop being live by hand');

-- ---------------------------------------------------------------------------
-- Totals equal the sum of lines and payments
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.add_invoice_line(pg_temp.gid('g1'), 'Pucks', 3000, 1999) is not null$$), 'true', 'totals: a manual line');
select is(pg_temp.v($$(select row(subtotal_cents, tax_cents, total_cents)::text from public.invoices where id = pg_temp.gid('g1'))$$),
  '(11997,1560,13557)', 'totals: 60.00 + 3 x 19.99 = 119.97, 13% tax 15.60 (rounded half away from zero)');
select is(pg_temp.v($$public.issue_invoice(pg_temp.gid('g1')) is not null$$), 'true', 'totals: issued');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('g1'), 5000, pg_temp.today(), 'cash', null, gen_random_uuid())$$),
  '^[0-9a-f-]{36}$', 'totals: a payment');
select pg_temp.act_as('postgres');
select is(pg_temp.totals_off(), 0::bigint, 'totals: every invoice matches its lines and payments');
select is(pg_temp.try($$update public.invoices set balance_cents = balance_cents + 1, amount_paid_cents = amount_paid_cents - 1
  where id = pg_temp.gid('g2'); set constraints public.billing_totals_match immediate$$), '23514',
  'totals: money columns that do not match the payments are refused (owner''s rights, checked at commit)');
select is(pg_temp.try($$update public.invoices set subtotal_cents = subtotal_cents + 100, total_cents = total_cents + 100,
  balance_cents = balance_cents + 100 where id = pg_temp.gid('g2'); set constraints public.billing_totals_match immediate$$), '23514',
  'totals: a subtotal that is not the sum of the lines is refused');
select is(pg_temp.try($$insert into public.invoice_lines (organization_id, location_id, invoice_id, line_type, description,
  quantity_milli, unit_cents, amount_cents) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('g2'), 'manual', 'Sneaky',
  1000, 100, 100); set constraints public.billing_totals_match immediate$$), '23514', 'totals: a line added without the totals is refused');
select is(pg_temp.try($$insert into public.invoice_lines (organization_id, location_id, invoice_id, line_type, description,
  quantity_milli, unit_cents, amount_cents) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('g2'), 'manual', 'Wrong',
  2000, 100, 100)$$), '23514', 'totals: a line amount is always quantity times price');
select is(pg_temp.try($$insert into public.payments (organization_id, location_id, invoice_id, amount_cents, paid_on, method,
  client_payment_key) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('g1'), 100, current_date - 1, 'cash',
  gen_random_uuid()); set constraints public.billing_totals_match immediate$$), '23514', 'totals: a payment written without the totals is refused');
select is(pg_temp.try($$update public.invoices set balance_cents = 1 where id = pg_temp.gid('g1')$$), '23514',
  'totals: the balance is always the total less what was paid');
select is(pg_temp.totals_off(), 0::bigint, 'totals: still every invoice matches');

-- ---------------------------------------------------------------------------
-- Issued and void invoices are frozen (owner's rights)
-- ---------------------------------------------------------------------------
select is(pg_temp.try($$update public.invoices set notes = 'later' where id = pg_temp.gid('g1')$$), '23514', 'frozen: issued notes');
select is(pg_temp.try($$update public.invoices set due_on = due_on + 1 where id = pg_temp.gid('g1')$$), '23514', 'frozen: issued dates');
select is(pg_temp.try($$update public.invoices set number = 'RR-1999-0001' where id = pg_temp.gid('g1')$$), '23514', 'frozen: the number');
select is(pg_temp.try($$update public.invoices set status = 'draft' where id = pg_temp.gid('g1')$$), '23514', 'frozen: never back to draft');
select is(pg_temp.try($$update public.invoice_lines set description = 'x' where invoice_id = pg_temp.gid('g1')$$), '23514', 'frozen: issued lines');
select is(pg_temp.try($$delete from public.invoice_lines where invoice_id = pg_temp.gid('g1')$$), '23514', 'frozen: issued lines are never deleted');
select is(pg_temp.try($$update public.invoices set organization_id = pg_temp.id('org_b') where id = pg_temp.gid('g1')$$), '23514',
  'frozen: the tenant columns never change');

-- ---------------------------------------------------------------------------
-- No API role writes any billing table (so no client writes a money column)
-- ---------------------------------------------------------------------------
select is((select count(*) from information_schema.role_table_grants g
           where g.table_schema = 'public' and g.grantee in ('anon', 'authenticated', 'service_role', 'public')
             and g.privilege_type <> 'SELECT'
             and g.table_name in ('billing_settings', 'customers', 'rate_cards', 'season_contracts', 'booking_charges',
                                  'booking_series_customers', 'invoices', 'invoice_lines', 'payments', 'billing_job_runs')),
  0::bigint, 'no writes: no API role has insert, update, delete or truncate on a billing table');
select is((select count(*) from information_schema.column_privileges c
           where c.table_schema = 'public' and c.grantee in ('anon', 'authenticated', 'service_role', 'public')
             and c.privilege_type in ('INSERT', 'UPDATE')
             and c.table_name in ('billing_settings', 'customers', 'rate_cards', 'season_contracts', 'booking_charges',
                                  'booking_series_customers', 'invoices', 'invoice_lines', 'payments', 'billing_job_runs')),
  0::bigint, 'no writes: and no column privilege either');
select is((select count(*) from information_schema.role_table_grants g
           where g.table_schema = 'public' and g.grantee in ('anon', 'service_role')
             and g.table_name in ('billing_settings', 'customers', 'rate_cards', 'season_contracts', 'booking_charges',
                                  'booking_series_customers', 'invoices', 'invoice_lines', 'payments', 'billing_job_runs')),
  0::bigint, 'no reads: anon and service_role have no grant on a billing table');
select is((select count(*) from pg_class c where c.relnamespace = 'public'::regnamespace and not c.relrowsecurity
           and c.relname in ('billing_settings', 'customers', 'rate_cards', 'season_contracts', 'booking_charges',
                             'booking_series_customers', 'invoices', 'invoice_lines', 'payments', 'billing_job_runs')),
  0::bigint, 'RLS: on for every billing table');
select is((select count(*) from pg_policy p join pg_class c on c.oid = p.polrelid
           where c.relnamespace = 'public'::regnamespace and p.polcmd <> 'r'
             and c.relname in ('billing_settings', 'customers', 'rate_cards', 'season_contracts', 'booking_charges',
                               'booking_series_customers', 'invoices', 'invoice_lines', 'payments', 'billing_job_runs')),
  0::bigint, 'RLS: tenants get select policies only');
select is((select count(*) from pg_class c where c.relnamespace = 'private'::regnamespace and c.relname = 'invoice_number_counters'
           and (has_table_privilege('authenticated', c.oid, 'select') or has_table_privilege('service_role', c.oid, 'select'))),
  0::bigint, 'numbers: the counter is not readable by an API role');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.affected($$update public.invoices set total_cents = 0, balance_cents = 0$$), -1::bigint,
  'no writes: the organization admin cannot update an invoice''s money');
select is(pg_temp.affected($$update public.invoice_lines set amount_cents = 0$$), -1::bigint, 'no writes: or a line''s');
select is(pg_temp.affected($$update public.booking_charges set amount_cents = 0$$), -1::bigint, 'no writes: or a booking''s price');
select is(pg_temp.try($$insert into public.payments (organization_id, location_id, invoice_id, amount_cents, paid_on, method,
  client_payment_key) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('g1'), 1, current_date, 'cash', gen_random_uuid())$$),
  '42501', 'no writes: or insert a payment');
select is(pg_temp.affected($$delete from public.invoices$$), -1::bigint, 'no writes: or delete an invoice');
select pg_temp.act_as('service_role');
select is(pg_temp.affected($$update public.invoices set total_cents = 0$$), -1::bigint, 'no writes: service_role cannot either');

-- ---------------------------------------------------------------------------
-- Numbers per organization and local year (a locked counter)
-- ---------------------------------------------------------------------------
select pg_temp.act_as('postgres');
insert into private.invoice_number_counters (organization_id, year, last_number) values
  (pg_temp.id('org_a'), extract(year from pg_temp.today())::integer, 41),
  (pg_temp.id('org_a'), extract(year from pg_temp.today())::integer - 1, 7)
on conflict (organization_id, year) do update set last_number = excluded.last_number;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.add_invoice_line(pg_temp.gid('g2'), 'Ice time', 1000, 1000) is not null$$), 'true', 'numbers: a line on g2');
select is(pg_temp.v($$public.issue_invoice(pg_temp.gid('g2'))$$), 'RR-' || extract(year from pg_temp.today()) || '-0042',
  'numbers: the next of this year''s counter');
select pg_temp.act_as('postgres');
select is((select last_number from private.invoice_number_counters where organization_id = pg_temp.id('org_a')
           and year = extract(year from pg_temp.today())::integer - 1), 7, 'numbers: last year''s counter is left alone');
select is((select count(*) from private.invoice_number_counters where organization_id = pg_temp.id('org_b')), 0::bigint,
  'numbers: another organization''s counter is its own');
insert into public.invoices (id, organization_id, location_id, customer_id) values (pg_temp.id('g_dup'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('c_a1'));
select is(pg_temp.try($$update public.invoices set status = 'paid', number = 'RR-' || extract(year from pg_temp.today()) || '-0042',
  issued_on = current_date, due_on = current_date where id = pg_temp.id('g_dup')$$), '23505', 'numbers: a number is used once per organization');

-- ---------------------------------------------------------------------------
-- Bookings that move or are cancelled
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('g3', $$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('k2'), pg_temp.id('k3')], gen_random_uuid())$$), '^[0-9a-f-]{36}$', 'moves: k2 and k3 on a draft');
select is(pg_temp.v($$(select count(*) from public.set_booking_price(pg_temp.id('k4'), 2500))$$), '1', 'moves: k4 priced by hand');
select pg_temp.act_as('postgres');
-- The billing sync runs at commit (bookings_billing_sync, deferred); a test never commits, so run it at the end of
-- each statement here.
set constraints public.bookings_billing_sync immediate;
update public.bookings set end_at = end_at + interval '30 minutes' where id = pg_temp.id('k2');
select is(pg_temp.oval($$(select amount_cents from public.booking_charges where booking_id = pg_temp.id('k2'))$$), '9000',
  'moves: a longer booking is priced again (1.5 hours)');
select is(pg_temp.oval($$(select unit_cents || ' ' || amount_cents from public.invoice_lines where booking_id = pg_temp.id('k2') and live)$$),
  '9000 9000', 'moves: its draft line follows');
select is(pg_temp.oval($$(select subtotal_cents from public.invoices where id = pg_temp.gid('g3'))$$), '15000', 'moves: and the draft''s totals');
update public.bookings set end_at = end_at + interval '1 hour' where id = pg_temp.id('k4');
select is(pg_temp.oval($$(select amount_cents || ' ' || price_source from public.booking_charges where booking_id = pg_temp.id('k4'))$$),
  '2500 manual', 'moves: a price by hand stays');
update public.bookings set status = 'cancelled', cancelled_at = now() where id = pg_temp.id('k3');
select is(pg_temp.ocnt('invoice_lines', $$booking_id = pg_temp.id('k3')$$), 0::bigint, 'cancel: a cancelled booking leaves the draft');
select is(pg_temp.oval($$(select subtotal_cents from public.invoices where id = pg_temp.gid('g3'))$$), '9000', 'cancel: the totals follow');
select is(pg_temp.oval($$(select out_of_sync from public.invoices where id = pg_temp.gid('g1'))$$), 'false', 'issued: in sync before');
update public.bookings set title = 'Renamed rental' where id = pg_temp.id('k1');
select is(pg_temp.oval($$(select out_of_sync from public.invoices where id = pg_temp.gid('g1'))$$), 'true',
  'issued: a change to a booking on an issued invoice marks it out of sync');
select is(pg_temp.oval($$(select description from public.invoice_lines where booking_id = pg_temp.id('k1'))$$) ~ '^Booking k1, ', true,
  'issued: and its line stays as issued');
select is(pg_temp.totals_off(), 0::bigint, 'moves: every invoice still matches');
set constraints public.bookings_billing_sync deferred;

-- ---------------------------------------------------------------------------
-- Events carry ids and amounts only
-- ---------------------------------------------------------------------------
select is((select count(*) from public.outbox_events e, jsonb_object_keys(e.payload) k
           where e.type in ('invoice.issued', 'invoice.voided', 'payment.recorded', 'contract.invoice_drafted')
             and e.organization_id = pg_temp.id('org_a')
             and k not in ('invoice_id', 'location_id', 'customer_id', 'contract_id', 'number', 'issued_on', 'due_on', 'total_cents',
                           'anchor_at', 'payment_id', 'amount_cents', 'method', 'reverses_payment_id', 'balance_cents', 'period_month')),
  0::bigint, 'events: no key beyond ids, dates, the number, the method and amounts');
select cmp_ok((select count(*) from public.outbox_events e where e.type in ('invoice.issued', 'payment.recorded')
               and e.organization_id = pg_temp.id('org_a')), '>=', 3::bigint, 'events: issued and payment events were written');

-- ---------------------------------------------------------------------------
-- admin_attention: overdue invoices and unpriced bookings
-- ---------------------------------------------------------------------------
-- An invoice issued long ago and past due (owner rights).
insert into public.invoices (id, organization_id, location_id, customer_id, subtotal_cents, total_cents, balance_cents)
values (pg_temp.id('g_old'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('c_a2'), 1000, 1000, 1000);
insert into public.invoice_lines (organization_id, location_id, invoice_id, line_type, description, quantity_milli, unit_cents, amount_cents)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('g_old'), 'manual', 'Old ice', 1000, 1000, 1000);
update public.invoices set status = 'issued', number = 'RR-2020-0001', issued_on = date '2020-01-01', due_on = date '2020-01-31'
where id = pg_temp.id('g_old');
set constraints public.billing_totals_match immediate;
set constraints public.billing_totals_match deferred;
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$(select overdue_invoices || ' ' || unpriced_bookings from public.admin_attention(pg_temp.id('loc_a1')))$$), '1 1',
  'attention: one overdue invoice and one unpriced booking at A1');
select is(pg_temp.v($$(select coalesce(overdue_invoices::text, 'null') || ' ' || coalesce(unpriced_bookings::text, 'null')
  from public.admin_attention(pg_temp.id('loc_a2')))$$), '0 0', 'attention: none at A2');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.v($$(select count(*) from public.admin_attention(pg_temp.id('loc_a1')))$$), '^ERR 42501 ',
  'attention: never another organization''s location');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'billing', false);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$(select coalesce(overdue_invoices::text, 'null') || ' ' || coalesce(unpriced_bookings::text, 'null')
  from public.admin_attention(pg_temp.id('loc_a1')))$$), 'null null', 'attention: null when billing is off at the location');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'billing', true);

select * from finish();
rollback;
