-- Billing (20261223000100_billing): customers on bookings, invoices and payments. Allow and deny per role for every
-- invoice and payment function, cross-organization isolation, the price on a booking (automatic or by hand), drafts
-- built from bookings (the refusal names the booking: not the customer's, cancelled, unpriced with its reason, already
-- on an invoice), submission-id replay, totals and tax worked out in the database, issue (numbers per organization and
-- year, frozen lines), payments (overpayment refused, retry with the same key returns the first, a changed retry is
-- refused), reversals (a reason, the exact negative, once), void (reason, payments reversed first, bookings freed),
-- delete a draft, aging, events with ids and amounts only, and redaction in the audit log.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(143);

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
insert into public.billing_settings (organization_id, invoice_prefix, payment_terms_days, tax_rate_bp)
values (pg_temp.id('org_a'), 'RR', 14, 500);
insert into public.customers (id, organization_id, name, archived_at)
values (pg_temp.id('c_old'), pg_temp.id('org_a'), 'Old Club', now());
-- Bookings (owner rights): i1 lane rental 1.5 h (standard 60.00/h = 90.00); i2 pool game on a Saturday, one hour at
-- 90.00 and one prime hour at 120.00 plus 15.00 = 225.00; i3 pool practice 1 h (60.00); i4 at A2 (no rate card);
-- i5 cancelled; ib1 at B1.
select pg_temp.mkbook('i1', 'loc_a1', 'space_a1_lane', 'rental', '2031-05-06 10:00-04', '2031-05-06 11:30-04');
select pg_temp.mkbook('i2', 'loc_a1', 'space_a1', 'game', '2031-05-10 17:00-04', '2031-05-10 19:00-04');
select pg_temp.mkbook('i3', 'loc_a1', 'space_a1', 'practice', '2031-05-07 10:00-04', '2031-05-07 11:00-04');
select pg_temp.mkbook('i4', 'loc_a2', 'space_a2', 'rental', '2031-05-06 10:00-05', '2031-05-06 11:00-05');
select pg_temp.mkbook('i5', 'loc_a1', 'space_a1', 'practice', '2031-05-08 10:00-04', '2031-05-08 11:00-04');
select pg_temp.mkbook('ib1', 'loc_b1', 'space_b1', 'rental', '2031-05-06 10:00-06', '2031-05-06 11:00-06');

-- ---------------------------------------------------------------------------
-- A customer and a price on a booking
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select row(amount_cents, price_source, rate_card_id = pg_temp.id('rc_std'))::text
  from public.set_booking_customer(pg_temp.id('i1'), pg_temp.id('c_a1')))$$), '(9000,rate_card,t)',
  'booking customer: billing edit attaches a customer and the booking is priced');
select is(pg_temp.v($$(select amount_cents from public.set_booking_customer(pg_temp.id('i2'), pg_temp.id('c_a1')))$$), '22500',
  'booking customer: prime time and the flat amount');
select is(pg_temp.v($$(select amount_cents from public.set_booking_customer(pg_temp.id('i3'), pg_temp.id('c_a1')))$$), '6000',
  'booking customer: a third booking');
select is(pg_temp.v($$(select amount_cents from public.set_booking_customer(pg_temp.id('i5'), pg_temp.id('c_a1')))$$), '6000',
  'booking customer: i5 (cancelled below)');
select matches(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('i1'), pg_temp.id('c_old')))$$),
  '^ERR 22023 unknown customer', 'booking customer: never an archived customer');
select matches(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('i1'), pg_temp.id('c_b')))$$),
  '^ERR 22023 unknown customer', 'booking customer: never another organization''s customer');
select matches(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('i4'), pg_temp.id('c_a1')))$$),
  '^ERR 42501 ', 'booking customer: never at a location without billing edit');
select is(pg_temp.v($$(select row(amount_cents, price_source)::text from public.set_booking_price(pg_temp.id('i3'), 5000))$$),
  '(5000,manual)', 'booking price: set by hand');
select is(pg_temp.v($$(select row(amount_cents, price_source)::text from public.set_booking_price(pg_temp.id('i3'), null))$$),
  '(6000,rate_card)', 'booking price: back to the automatic price');
select matches(pg_temp.v($$(select count(*) from public.set_booking_price(pg_temp.id('i3'), -1))$$), '^ERR 22023 ',
  'booking price: never negative');
select pg_temp.act_as('postgres');
update public.bookings set status = 'cancelled', cancelled_at = now() where id = pg_temp.id('i5');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$(select row(amount_cents, price_source)::text from public.set_booking_customer(pg_temp.id('i4'), pg_temp.id('c_a1')))$$),
  '(,)', 'booking customer: a booking no card prices has no price');
select matches(pg_temp.v($$(select count(*) from public.set_booking_price(pg_temp.id('i1'), 100))$$), '^1$',
  'booking price: the organization admin can set one too');
select is(pg_temp.v($$(select amount_cents from public.set_booking_price(pg_temp.id('i1'), null))$$), '9000', 'booking price: and undo it');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('i3'), pg_temp.id('c_a2')))$$), '^ERR 42501 ',
  'booking customer: billing view cannot change it');
select matches(pg_temp.v($$(select count(*) from public.set_booking_price(pg_temp.id('i3'), 1))$$), '^ERR 42501 ',
  'booking price: billing view cannot set one');
select is(pg_temp.cnt('booking_charges'), 4::bigint, 'charges: billing view at A1 reads A1''s charges');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('booking_charges'), 0::bigint, 'charges: no billing access reads none');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('booking_charges'), 0::bigint, 'charges: another organization reads none');
select matches(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('i1'), pg_temp.id('c_b')))$$), '^ERR 42501 ',
  'booking customer: another organization cannot touch the booking');
select is(pg_temp.v($$(select count(*) from public.set_booking_customer(pg_temp.id('ib1'), pg_temp.id('c_b')))$$), '1',
  'booking customer: organization B in its own organization');
select is(pg_temp.v($$(select amount_cents from public.set_booking_price(pg_temp.id('ib1'), 4000))$$), '4000',
  'booking price: organization B prices its booking by hand');

-- ---------------------------------------------------------------------------
-- Drafts from bookings
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('inv1', $$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('i1'), pg_temp.id('i2')], pg_temp.id('csid_inv1'))$$), '^[0-9a-f-]{36}$', 'draft: billing edit makes one from bookings');
select is(pg_temp.v($$(select row(status, number, subtotal_cents, tax_cents, total_cents, amount_paid_cents, balance_cents)::text
  from public.invoices where id = pg_temp.gid('inv1'))$$), '(draft,,31500,1575,33075,0,33075)',
  'draft: totals and tax (5%) are worked out in the database, no number yet');
select is(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('i1'), pg_temp.id('i2')], pg_temp.id('csid_inv1'))$$), pg_temp.gid('inv1')::text,
  'draft: the same submission id returns the first draft');
select is(pg_temp.cnt('invoices'), 1::bigint, 'draft: and writes nothing more');
select matches(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a2'),
  array[pg_temp.id('i3')], pg_temp.id('csid_inv1'))$$), '^ERR 22023 that submission id was already used',
  'draft: the same submission id for another customer is refused');
select matches(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('i3'), pg_temp.id('i1')], gen_random_uuid())$$), '^ERR 22023 Booking i1 on .* is already on an invoice$',
  'draft: a booking on a live invoice is refused, by name');
select matches(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('i5')], gen_random_uuid())$$), '^ERR 22023 Booking i5 on .* is cancelled$', 'draft: a cancelled booking is refused');
select matches(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a2'),
  array[pg_temp.id('i3')], gen_random_uuid())$$), '^ERR 22023 Booking i3 on .* is not booked for this customer$',
  'draft: another customer''s booking is refused');
select matches(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('i4')], gen_random_uuid())$$), '^ERR 22023 unknown booking at this location$',
  'draft: a booking at another location is refused');
select matches(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('i3'), pg_temp.id('i3')], gen_random_uuid())$$), '^ERR 22023 choose 1 to 400 different bookings$',
  'draft: the same booking twice is refused');
select matches(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('i3')], null)$$), '^ERR 22023 ', 'draft: a submission id is required');
select is(pg_temp.cnt('invoices'), 1::bigint, 'draft: a refused draft writes nothing');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a2'), pg_temp.id('c_a1'),
  array[pg_temp.id('i4')], gen_random_uuid())$$), '^ERR 22023 Booking i4 on .* has no price: no rate card matches this booking$',
  'draft: an unpriced booking is refused with the reason');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v($$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('i3')], gen_random_uuid())$$), '^ERR 42501 ', 'draft: billing view cannot make one');
select matches(pg_temp.v($$public.create_manual_invoice(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), gen_random_uuid())$$), '^ERR 42501 ',
  'manual draft: billing view cannot make one');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.v($$public.create_manual_invoice(pg_temp.id('loc_a1'), pg_temp.id('c_a1'), gen_random_uuid())$$), '^ERR 42501 ',
  'manual draft: never in another organization');
select matches(pg_temp.v($$public.create_manual_invoice(pg_temp.id('loc_b1'), pg_temp.id('c_a1'), gen_random_uuid())$$),
  '^ERR 22023 unknown customer', 'manual draft: never for another organization''s customer');

-- Lines
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('ln_skate', $$public.add_invoice_line(pg_temp.gid('inv1'), 'Skate rental', 1500, 333)$$), '^[0-9a-f-]{36}$',
  'lines: a manual line');
select is(pg_temp.v($$(select row(amount_cents)::text from public.invoice_lines where id = pg_temp.gid('ln_skate'))$$), '(500)',
  'lines: the amount is quantity times price, rounded to the cent (1.5 x 3.33 = 5.00)');
select is(pg_temp.v($$(select row(subtotal_cents, tax_cents, total_cents)::text from public.invoices where id = pg_temp.gid('inv1'))$$),
  '(32000,1600,33600)', 'lines: the totals follow');
select matches(pg_temp.keep('ln_i3', $$public.add_invoice_line(pg_temp.gid('inv1'), null, null, null, pg_temp.id('i3'))$$), '^[0-9a-f-]{36}$',
  'lines: a booking line');
select is(pg_temp.v($$(select total_cents from public.invoices where id = pg_temp.gid('inv1'))$$), '39900', 'lines: the totals follow (+60.00 +3.00 tax)');
select matches(pg_temp.v($$public.update_invoice_line(pg_temp.gid('ln_i3'), 'Changed', 1000, 1)$$), '^ERR 22023 a booking line follows',
  'lines: a booking line cannot be edited');
select is(pg_temp.v($$public.remove_invoice_line(pg_temp.gid('ln_i3'))$$), '', 'lines: a booking line is removed');
select is(pg_temp.v($$(select count(*) from public.uninvoiced_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1')))$$), '1',
  'lines: its booking is free again');
select is(pg_temp.v($$public.update_invoice_line(pg_temp.gid('ln_skate'), 'Skate rental', 2000, 250)$$), '', 'lines: a manual line is edited');
select is(pg_temp.v($$(select row(subtotal_cents, tax_cents, total_cents, balance_cents)::text from public.invoices where id = pg_temp.gid('inv1'))$$),
  '(32000,1600,33600,33600)', 'lines: the totals follow again');
select matches(pg_temp.v($$public.add_invoice_line(pg_temp.gid('inv1'), 'Card 4111 1111 1111 1111', 1000, 100)$$), '^ERR 22023 a card or account number',
  'lines: no card numbers');
select matches(pg_temp.v($$public.add_invoice_line(pg_temp.gid('inv1'), 'Free', 0, 100)$$), '^ERR 22023 ', 'lines: a quantity above 0');
select matches(pg_temp.v($$public.add_invoice_line(pg_temp.gid('inv1'), 'Credit', 1000, -100)$$), '^ERR 22023 ', 'lines: no negative price');
select is(pg_temp.v($$public.update_invoice_notes(pg_temp.gid('inv1'), 'Thanks for skating')$$), '', 'notes: on a draft');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v($$public.add_invoice_line(pg_temp.gid('inv1'), 'Viewer', 1000, 100)$$), '^ERR 42501 ', 'lines: billing view cannot add one');
select matches(pg_temp.v($$public.update_invoice_line(pg_temp.gid('ln_skate'), 'Viewer', 1000, 100)$$), '^ERR 42501 ', 'lines: or change one');
select matches(pg_temp.v($$public.remove_invoice_line(pg_temp.gid('ln_skate'))$$), '^ERR 42501 ', 'lines: or remove one');
select matches(pg_temp.v($$public.update_invoice_notes(pg_temp.gid('inv1'), 'x')$$), '^ERR 42501 ', 'notes: billing view cannot change them');
select matches(pg_temp.v($$public.issue_invoice(pg_temp.gid('inv1'))$$), '^ERR 42501 ', 'issue: billing view cannot issue');
select matches(pg_temp.v($$public.delete_draft_invoice(pg_temp.gid('inv1'))$$), '^ERR 42501 ', 'delete: billing view cannot delete a draft');
select is(pg_temp.cnt('invoices'), 1::bigint, 'invoices: billing view reads them');
select is(pg_temp.cnt('invoice_lines'), 3::bigint, 'invoice lines: billing view reads them');
select is(pg_temp.v($$public.invoice_detail(pg_temp.gid('inv1')) -> 'invoice' ->> 'total_cents'$$), '33600',
  'detail: billing view reads the invoice');
select is(pg_temp.v($$jsonb_array_length(public.invoice_detail(pg_temp.gid('inv1')) -> 'lines')$$), '3', 'detail: with its lines');
select pg_temp.act_as('u_staff_a2');
select matches(pg_temp.v($$public.invoice_detail(pg_temp.gid('inv1'))::text$$), '^ERR 42501 ', 'detail: never without billing view there');
select is(pg_temp.cnt('invoices'), 0::bigint, 'invoices: no billing access reads none');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.v($$public.invoice_detail(pg_temp.gid('inv1'))::text$$), '^ERR 42501 ', 'detail: never for another organization');
select matches(pg_temp.v($$public.add_invoice_line(pg_temp.gid('inv1'), 'B', 1000, 100)$$), '^ERR 42501 ', 'lines: never another organization''s');
select matches(pg_temp.v($$public.issue_invoice(pg_temp.gid('inv1'))$$), '^ERR 42501 ', 'issue: never another organization''s');
select is(pg_temp.cnt('invoices'), 0::bigint, 'invoices: another organization reads none');

-- ---------------------------------------------------------------------------
-- Issue: numbers per organization and year, frozen lines
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('inv_empty', $$public.create_manual_invoice(pg_temp.id('loc_a1'), pg_temp.id('c_a2'), gen_random_uuid())$$),
  '^[0-9a-f-]{36}$', 'manual draft: an empty draft');
select matches(pg_temp.v($$public.issue_invoice(pg_temp.gid('inv_empty'))$$), '^ERR 22023 an invoice needs at least one line$',
  'issue: never an empty draft');
select is(pg_temp.v($$public.issue_invoice(pg_temp.gid('inv1'))$$), 'RR-' || extract(year from pg_temp.today()) || '-0001',
  'issue: the first number of the year (the refused issue used none)');
select is(pg_temp.v($$(select row(status, issued_on = pg_temp.today(), due_on = pg_temp.today() + 14, total_cents, balance_cents)::text
  from public.invoices where id = pg_temp.gid('inv1'))$$), '(issued,t,t,33600,33600)',
  'issue: issued today at the location, due after the payment terms');
select matches(pg_temp.v($$public.add_invoice_line(pg_temp.gid('inv1'), 'Late', 1000, 100)$$), '^ERR 22023 only a draft invoice can change',
  'issued: no new lines');
select matches(pg_temp.v($$public.update_invoice_line(pg_temp.gid('ln_skate'), 'Late', 1000, 100)$$), '^ERR 22023 only a draft',
  'issued: no line changes');
select matches(pg_temp.v($$public.remove_invoice_line(pg_temp.gid('ln_skate'))$$), '^ERR 22023 only a draft', 'issued: no line removed');
select matches(pg_temp.v($$public.update_invoice_notes(pg_temp.gid('inv1'), 'Later')$$), '^ERR 22023 only a draft', 'issued: notes frozen');
select matches(pg_temp.v($$public.delete_draft_invoice(pg_temp.gid('inv1'))$$), '^ERR 22023 only a draft', 'issued: never deleted');
select matches(pg_temp.v($$public.issue_invoice(pg_temp.gid('inv1'))$$), '^ERR 22023 only a draft', 'issued: never issued twice');
select is(pg_temp.v($$public.add_invoice_line(pg_temp.gid('inv_empty'), 'Ice time', 1000, 1000) is not null$$), 'true', 'issue: a line on the second draft');
select is(pg_temp.v($$public.issue_invoice(pg_temp.gid('inv_empty'))$$), 'RR-' || extract(year from pg_temp.today()) || '-0002',
  'issue: the next number, no gap');
select is(pg_temp.v($$(select total_cents from public.invoices where id = pg_temp.gid('inv_empty'))$$), '1050', 'issue: 10.00 plus 5% tax');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.keep('inv_b', $$public.create_invoice_from_bookings(pg_temp.id('loc_b1'), pg_temp.id('c_b'),
  array[pg_temp.id('ib1')], gen_random_uuid())$$), '^[0-9a-f-]{36}$', 'organization B: a draft of its own');
select is(pg_temp.v($$public.issue_invoice(pg_temp.gid('inv_b'))$$), 'INV-' || extract(year from (now() at time zone 'America/Denver')) || '-0001',
  'organization B: its own numbers (default prefix), from 0001');
select is(pg_temp.cnt('invoices'), 1::bigint, 'organization B: reads only its own invoice');
select pg_temp.act_as('postgres');
select is(pg_temp.evs('invoice.issued', pg_temp.gid('inv1')), 1::bigint, 'issue: one invoice.issued event');
select is((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.evp('invoice.issued', pg_temp.gid('inv1'))) k),
  'anchor_at,contract_id,customer_id,due_on,invoice_id,issued_on,location_id,number,total_cents',
  'issue: the event carries ids, dates, the number and the total only');

-- ---------------------------------------------------------------------------
-- Payments
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 100, pg_temp.today(), 'cash', null, gen_random_uuid())$$),
  '^ERR 42501 ', 'payments: billing view cannot record one');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 100, pg_temp.today(), 'cash', null, gen_random_uuid())$$),
  '^ERR 42501 ', 'payments: never on another organization''s invoice');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('inv_draft', $$public.create_manual_invoice(pg_temp.id('loc_a1'), pg_temp.id('c_a2'), gen_random_uuid())$$),
  '^[0-9a-f-]{36}$', 'payments: a draft to try');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv_draft'), 100, pg_temp.today(), 'cash', null, gen_random_uuid())$$),
  '^ERR 22023 issue the invoice before', 'payments: never on a draft');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 33601, pg_temp.today(), 'cash', null, gen_random_uuid())$$),
  '^ERR 22023 that is more than the balance of \$336\.00$', 'payments: overpayment is refused');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 0, pg_temp.today(), 'cash', null, gen_random_uuid())$$),
  '^ERR 22023 ', 'payments: more than 0');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 100, pg_temp.today(), 'bitcoin', null, gen_random_uuid())$$),
  '^ERR 22023 choose check', 'payments: a known method');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 100, pg_temp.today() + 1, 'cash', null, gen_random_uuid())$$),
  '^ERR 22023 a payment date is today or earlier', 'payments: never in the future');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 100, pg_temp.today(), 'card_outside', '4111 1111 1111 1111', gen_random_uuid())$$),
  '^ERR 22023 a card or account number', 'payments: no card number in the reference');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 100, pg_temp.today(), 'cash', null, null)$$),
  '^ERR 22023 a payment needs a payment key', 'payments: a payment key is required');
select matches(pg_temp.keep('p1', $$public.record_payment(pg_temp.gid('inv1'), 10000, pg_temp.today() - 1, 'check', 'Cheque 1042', pg_temp.id('key1'))$$),
  '^[0-9a-f-]{36}$', 'payments: billing edit records one');
select is(pg_temp.v($$(select row(status, amount_paid_cents, balance_cents)::text from public.invoices where id = pg_temp.gid('inv1'))$$),
  '(partially_paid,10000,23600)', 'payments: partly paid, the balance worked out in the database');
select is(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 10000, pg_temp.today() - 1, 'check', 'Cheque 1042', pg_temp.id('key1'))$$),
  pg_temp.gid('p1')::text, 'payments: a retry with the same key and values returns the first');
select is(pg_temp.cnt('payments', $$invoice_id = pg_temp.gid('inv1')$$), 1::bigint, 'payments: and writes nothing');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 9000, pg_temp.today() - 1, 'check', 'Cheque 1042', pg_temp.id('key1'))$$),
  '^ERR 22023 that payment key was already used for a different payment$', 'payments: the same key with another amount is refused');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv_empty'), 1050, pg_temp.today(), 'check', 'Cheque 1042', pg_temp.id('key1'))$$),
  '^ERR 22023 that payment key was already used', 'payments: the same key on another invoice is refused');
select pg_temp.act_as('postgres');
select is(pg_temp.evs('payment.recorded', pg_temp.gid('p1')), 1::bigint, 'payments: one payment.recorded event');
select is((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.evp('payment.recorded', pg_temp.gid('p1'))) k),
  'amount_cents,anchor_at,balance_cents,invoice_id,location_id,method,payment_id,reverses_payment_id',
  'payments: the event carries ids, the method and amounts only');

-- Reversals
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v($$public.reverse_payment(pg_temp.gid('p1'), 'Bounced')$$), '^ERR 42501 ', 'reversal: billing view cannot reverse');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v($$public.reverse_payment(pg_temp.gid('p1'), '  ')$$), '^ERR 22023 a reversal needs a reason', 'reversal: needs a reason');
select matches(pg_temp.keep('r1', $$public.reverse_payment(pg_temp.gid('p1'), 'Cheque bounced')$$), '^[0-9a-f-]{36}$', 'reversal: with a reason');
select is(pg_temp.v($$(select row(amount_cents, reverses_payment_id = pg_temp.gid('p1'), method)::text from public.payments where id = pg_temp.gid('r1'))$$),
  '(-10000,t,check)', 'reversal: the exact negative of the payment');
select is(pg_temp.v($$(select row(status, amount_paid_cents, balance_cents)::text from public.invoices where id = pg_temp.gid('inv1'))$$),
  '(issued,0,33600)', 'reversal: the balance is back');
select is(pg_temp.v($$public.reverse_payment(pg_temp.gid('p1'), 'Again')$$), pg_temp.gid('r1')::text, 'reversal: asking again returns the reversal');
select matches(pg_temp.v($$public.reverse_payment(pg_temp.gid('r1'), 'Undo')$$), '^ERR 22023 a reversal cannot be reversed$',
  'reversal: a reversal is never reversed');
select pg_temp.act_as('postgres');
select is(pg_temp.try($$insert into public.payments (organization_id, location_id, invoice_id, amount_cents, paid_on, method,
  reverses_payment_id, reversal_reason) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('inv1'), -5000, current_date,
  'check', pg_temp.gid('p1'), 'part')$$), '23514', 'reversal: anything but the exact negative is refused (even with the owner''s rights)');
select is(pg_temp.try($$update public.payments set amount_cents = 1 where id = pg_temp.gid('p1')$$), '42501',
  'payments: a payment never changes (append-only, even with the owner''s rights)');
select is(pg_temp.try($$delete from public.payments where id = pg_temp.gid('p1')$$), '42501', 'payments: a payment is never deleted');

-- Paid in full, then void
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('p2', $$public.record_payment(pg_temp.gid('inv1'), 33600, pg_temp.today(), 'bank_transfer', null, pg_temp.id('key2'))$$),
  '^[0-9a-f-]{36}$', 'payments: the whole balance');
select is(pg_temp.v($$(select row(status, balance_cents)::text from public.invoices where id = pg_temp.gid('inv1'))$$), '(paid,0)', 'payments: paid');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 1, pg_temp.today(), 'cash', null, gen_random_uuid())$$),
  '^ERR 22023 that is more than the balance', 'payments: nothing more on a paid invoice');
select matches(pg_temp.v($$public.void_invoice(pg_temp.gid('inv1'), 'Wrong customer')$$), '^ERR 42501 ', 'void: billing edit cannot void');
select pg_temp.act_as('u_locadmin_a1');
select matches(pg_temp.v($$public.void_invoice(pg_temp.gid('inv1'), 'Wrong customer')$$), '^ERR 22023 this invoice has payments of \$336\.00: reverse them first$',
  'void: payments are reversed first');
select matches(pg_temp.v($$public.reverse_payment(pg_temp.gid('p2'), 'Refunded')$$), '^[0-9a-f-]{36}$', 'void: the payment reversed');
select matches(pg_temp.v($$public.void_invoice(pg_temp.gid('inv1'), '')$$), '^ERR 22023 voiding needs a reason', 'void: needs a reason');
select matches(pg_temp.v($$public.void_invoice(pg_temp.gid('inv_draft'), 'Draft')$$), '^ERR 22023 a draft is deleted, not voided$', 'void: never a draft');
select is(pg_temp.v($$public.void_invoice(pg_temp.gid('inv1'), 'Wrong customer')$$), '', 'void: a billing admin voids it with a reason');
select is(pg_temp.v($$(select row(status, number, void_reason)::text from public.invoices where id = pg_temp.gid('inv1'))$$),
  '(void,RR-' || extract(year from pg_temp.today()) || '-0001,"Wrong customer")', 'void: void, keeps its number');
select is(pg_temp.cnt('invoice_lines', $$invoice_id = pg_temp.gid('inv1') and live$$), 0::bigint, 'void: its lines are no longer live');
select matches(pg_temp.v($$public.void_invoice(pg_temp.gid('inv1'), 'Again')$$), '^ERR 22023 this invoice is already void$', 'void: once');
select matches(pg_temp.v($$public.record_payment(pg_temp.gid('inv1'), 1, pg_temp.today(), 'cash', null, gen_random_uuid())$$),
  '^ERR 22023 ', 'void: no payment on a void invoice');
select is(pg_temp.v($$(select string_agg(title, ',' order by title) from public.uninvoiced_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1')))$$),
  'Booking i1,Booking i2,Booking i3', 'void: its bookings are free again');
select matches(pg_temp.keep('inv4', $$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1'),
  array[pg_temp.id('i1'), pg_temp.id('i2'), pg_temp.id('i3')], gen_random_uuid())$$), '^[0-9a-f-]{36}$', 'void: they go on a new invoice');
select pg_temp.act_as('postgres');
select is(pg_temp.evs('invoice.voided', pg_temp.gid('inv1')), 1::bigint, 'void: one invoice.voided event');
select is((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.evp('invoice.voided', pg_temp.gid('inv1'))) k),
  'anchor_at,customer_id,invoice_id,location_id,number,total_cents', 'void: the event carries ids, the number and the total only');

-- Delete a draft
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.delete_draft_invoice(pg_temp.gid('inv4'))$$), '', 'delete: billing edit deletes a draft');
select is(pg_temp.cnt('invoices', $$id = pg_temp.gid('inv4')$$), 0::bigint, 'delete: gone');
select is(pg_temp.v($$(select count(*) from public.uninvoiced_bookings(pg_temp.id('loc_a1'), pg_temp.id('c_a1')))$$), '3',
  'delete: its bookings are free again');

-- ---------------------------------------------------------------------------
-- Aging
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select row(customer_name, current_cents, days_31_60_cents, total_cents, invoice_count)::text
  from public.billing_aging(pg_temp.id('loc_a1'), pg_temp.today()))$$), '("Lakeside Swim",1050,0,1050,1)',
  'aging: not yet due is current (a void invoice is left out)');
select is(pg_temp.v($$(select row(current_cents, days_1_30_cents, days_31_60_cents)::text
  from public.billing_aging(pg_temp.id('loc_a1'), pg_temp.today() + 14 + 45))$$), '(0,0,1050)', 'aging: 45 days past due is 31-60');
select is(pg_temp.v($$(select over_90_cents from public.billing_aging(null, pg_temp.today() + 200))$$), '1050',
  'aging: every location with billing view (null), over 90');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.v($$(select count(*) from public.billing_aging(pg_temp.id('loc_a1')))$$), '^ERR 42501 ', 'aging: never another organization''s location');
select is(pg_temp.v($$(select string_agg(customer_name, ',') from public.billing_aging(null, pg_temp.today() + 200))$$), 'Mountain Club',
  'aging: with null, only its own organization');
select matches(pg_temp.v($$(select count(*) from public.uninvoiced_bookings(pg_temp.id('loc_a1')))$$), '^ERR 42501 ',
  'uninvoiced: never another organization''s location');
select pg_temp.act_as('u_staff_a2');
select matches(pg_temp.v($$(select count(*) from public.billing_aging(pg_temp.id('loc_a1')))$$), '^ERR 42501 ', 'aging: never without billing view');

-- ---------------------------------------------------------------------------
-- Redaction and events
-- ---------------------------------------------------------------------------
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log where table_name in ('payments', 'invoices', 'invoice_lines')
           and (coalesce(new_row::text, '') ~ 'Cheque 1042|Cheque bounced|Thanks for skating|Wrong customer|Skate rental'
                or coalesce(old_row::text, '') ~ 'Cheque 1042|Cheque bounced|Thanks for skating|Wrong customer|Skate rental')),
  0::bigint, 'audit: references, reasons, notes and line text never reach the audit log');
select is((select count(*) from public.outbox_events e where e.type in ('invoice.issued', 'invoice.voided', 'payment.recorded')
           and e.payload::text ~ 'Riverside|Lakeside|Cheque|Thanks|Wrong|Skate|Booking i'), 0::bigint,
  'events: never a customer name, a reference, a reason, a note or a line');

select * from finish();
rollback;
