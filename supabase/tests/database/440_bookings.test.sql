-- Phase 5a bookings (20261211000100_facility_schedule): create_booking, update_booking, cancel_booking, the series RPCs
-- and find_free_spaces, by level and across organizations; retries, fields, opening hours, closures and the override;
-- RLS on bookings, booking_series and booking_space_holds (reads by facility_schedule view, no direct writes); the audit
-- log without contact details.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(117);

-- Independent of supabase/seed.sql: clear the mock Phase 2 business rows a seeded database may hold, so counts below see only this file's rows.
-- Triggers are skipped (replica role) so neither the audit log nor the append-only guards see the cleanup; children go first.
set session_replication_role = replica;
delete from public.booking_coverage_alerts;
delete from public.booking_space_holds;
delete from public.bookings;
delete from public.booking_series;
delete from public.booking_task_templates;
delete from public.coverage_rules;
delete from public.task_events;
delete from public.acknowledgments;
delete from public.notice_audiences;
delete from public.notices;
delete from public.workflow_rules;
delete from public.tasks;
delete from public.task_templates;
delete from public.outbox_event_handlers;
delete from public.outbox_events;
delete from public.notification_deliveries;
delete from public.notifications;
delete from public.message_recipients;
delete from public.messages;
delete from public.shift_claims;
delete from public.shift_swaps;
delete from public.shifts;
delete from public.shift_template_items;
delete from public.shift_templates;
delete from public.schedules;
delete from public.availability;
delete from public.time_off_requests;
delete from public.person_qualifications;
delete from public.position_qualifications;
delete from public.positions;
delete from public.qualifications;
delete from public.checklist_runs;
delete from public.checklist_assignments;
delete from public.form_template_versions;
delete from public.form_templates;
delete from public.location_modules;
delete from public.incident_history;
delete from public.incident_sensitive_details;
delete from public.incident_parties;
delete from public.incidents;
delete from public.daily_log_reads;
delete from public.daily_log_entries;
delete from public.headcounts;
delete from public.headcount_points;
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

-- ---------------------------------------------------------------------------
-- Helpers for this file (the same in 440, 450 and 460)
-- ---------------------------------------------------------------------------
-- v: the value of an expression as text ('' for null / void), or 'ERR <sqlstate> <message>'.
create function pg_temp.v(p_sql text) returns text language plpgsql as $f$
declare r text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.v(text) to public;
create function pg_temp.reset_limits() returns void language sql as $f$ delete from private.rate_limit_counters $f$;
-- t: p_hours after the start of the current hour (fixed for the whole transaction).
create function pg_temp.t(p_hours numeric) returns timestamptz language sql stable
as $f$ select date_trunc('hour', now()) + make_interval(secs => p_hours * 3600) $f$;
grant execute on function pg_temp.t(numeric) to public;
-- lt: a local date and time at A1 (America/New_York).
create function pg_temp.lt(p_date date, p_time time) returns timestamptz language sql stable
as $f$ select (p_date + p_time) at time zone 'America/New_York' $f$;
grant execute on function pg_temp.lt(date, time) to public;
-- today_a1: today's date at A1.
create function pg_temp.today_a1() returns date language sql stable
as $f$ select (now() at time zone 'America/New_York')::date $f$;
grant execute on function pg_temp.today_a1() to public;
-- bkt: the SQL of a create_booking call from p_from to p_to (a fresh submission id each time).
create function pg_temp.bkt(p_space text, p_title text, p_from timestamptz, p_to timestamptz, p_setup integer default 0,
                            p_cleanup integer default 0, p_kind text default 'practice', p_override boolean default false,
                            p_loc text default 'loc_a1')
returns text language sql volatile as $f$
  select format('public.create_booking(%L::uuid, %L::uuid, %L, %L, %L::timestamptz, %L::timestamptz, %L::uuid, %s, %s, null, null, %L::boolean)',
                pg_temp.id(p_loc), pg_temp.id(p_space), p_title, p_kind, p_from, p_to, gen_random_uuid(),
                p_setup, p_cleanup, p_override)
$f$;
grant execute on function pg_temp.bkt(text, text, timestamptz, timestamptz, integer, integer, text, boolean, text) to public;
-- bk: the same, from pg_temp.t(p_from) to pg_temp.t(p_to).
create function pg_temp.bk(p_space text, p_title text, p_from numeric, p_to numeric, p_setup integer default 0,
                           p_cleanup integer default 0, p_kind text default 'practice', p_override boolean default false,
                           p_loc text default 'loc_a1')
returns text language sql volatile as $f$
  select pg_temp.bkt(p_space, p_title, pg_temp.t(p_from), pg_temp.t(p_to), p_setup, p_cleanup, p_kind, p_override, p_loc)
$f$;
grant execute on function pg_temp.bk(text, text, numeric, numeric, integer, integer, text, boolean, text) to public;
-- bid: the id of the booking with this title; b: that booking (both with the owner's rights).
create function pg_temp.bid(p_title text) returns uuid language sql stable security definer set search_path = ''
as $f$ select b.id from public.bookings b where b.title = p_title $f$;
grant execute on function pg_temp.bid(text) to public;
create function pg_temp.b(p_title text) returns public.bookings language sql stable security definer set search_path = ''
as $f$ select b from public.bookings b where b.title = p_title $f$;
grant execute on function pg_temp.b(text) to public;
-- ocnt: rows of public.<table> matching a where clause, with the owner's rights.
create function pg_temp.ocnt(p_table text, p_where text default 'true') returns bigint language plpgsql security definer
set search_path = '' as $f$
declare n bigint;
begin
  execute format('select count(*) from public.%I where %s', p_table, p_where) into n;
  return n;
end $f$;
grant execute on function pg_temp.ocnt(text, text) to public;
-- evs: how many outbox events of a type are about a booking.
create function pg_temp.evs(p_type text, p_booking uuid) returns bigint language sql stable security definer set search_path = ''
as $f$ select count(*) from public.outbox_events e where e.type = p_type and e.entity_id = p_booking $f$;
grant execute on function pg_temp.evs(text, uuid) to public;
create temp table ids (k text primary key, id uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $f$ select id from ids where k = p_k $f$;
grant execute on function pg_temp.gid(text) to public;

-- Spaces of this file at A1, without opening hours (always open): Gym, with Court A and Court B under it (ADR-0006).
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('gym'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'Gym'
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'gym';
insert into public.spaces (id, organization_id, location_id, space_kind_id, parent_space_id, name)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, pg_temp.id('gym'), v.nm
from (values ('court_a', 'Court A'), ('court_b', 'Court B')) v (k, nm)
join public.space_kinds k on k.organization_id = pg_temp.id('org_a') and k.key = 'court';

-- bkc: the SQL of a create_booking call with contact details and a given submission id.
create function pg_temp.bkc(p_loc text, p_space text, p_title text, p_from numeric, p_to numeric, p_csid uuid,
                            p_contact_name text default null, p_contact_note text default null)
returns text language sql stable as $f$
  select format('public.create_booking(%L::uuid, %L::uuid, %L, %L, %L::timestamptz, %L::timestamptz, %L::uuid, 0, 0, %L, %L, false)',
                pg_temp.id(p_loc), pg_temp.id(p_space), p_title, 'rental', pg_temp.t(p_from), pg_temp.t(p_to), p_csid,
                p_contact_name, p_contact_note)
$f$;
grant execute on function pg_temp.bkc(text, text, text, numeric, numeric, uuid, text, text) to public;
-- upd: the SQL of an update_booking call (every field).
create function pg_temp.upd(p_title text, p_space text, p_new_title text, p_from numeric, p_to numeric, p_override boolean default false)
returns text language sql stable as $f$
  select format('public.update_booking(%L::uuid, %L::uuid, %L, %L::timestamptz, %L::timestamptz, 0, 0, null, null, %L::boolean)',
                pg_temp.bid(p_title), pg_temp.id(p_space), p_new_title, pg_temp.t(p_from), pg_temp.t(p_to), p_override)
$f$;
grant execute on function pg_temp.upd(text, text, text, numeric, numeric, boolean) to public;
-- free: the names of the free spaces of this file (Gym and its courts) at A1, as the caller.
create function pg_temp.free(p_from numeric, p_to numeric, p_loc text default 'loc_a1') returns text language plpgsql as $f$
declare r text;
begin
  select coalesce(string_agg(f.space_name, ', ' order by f.space_name), '') into r
  from public.find_free_spaces(pg_temp.id(p_loc), pg_temp.t(p_from), pg_temp.t(p_to)) f
  where f.space_name in ('Gym', 'Court A', 'Court B');
  return r;
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.free(numeric, numeric, text) to public;
-- mon: next Monday at A1 (the fixture's pool A1 Main Pool is open on Mondays 06:00 to 22:00, and its lane follows it).
create function pg_temp.mon() returns date language sql stable
as $f$ select date_trunc('week', now() at time zone 'America/New_York')::date + 7 $f$;
grant execute on function pg_temp.mon() to public;

-- ===========================================================================
-- create_booking: who may book
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bk('court_a', 'Mgr practice', 74, 75)), '^[0-9a-f-]{36}$', 'manager A1 (facility_schedule admin) books Court A');
select is(pg_temp.ocnt('bookings', format($$id = %L and status = 'confirmed' and kind = 'practice' and created_by_person_id = %L
                                            and series_id is null and not hours_override and confirmed_event_id is not null$$,
                                          pg_temp.bid('Mgr practice'), pg_temp.id('p_manager_a1'))),
  1::bigint, 'the booking is confirmed, made by the manager, with its confirmation event recorded');
select is(pg_temp.evs('booking.confirmed', pg_temp.bid('Mgr practice')), 1::bigint, 'one booking.confirmed');
select is(pg_temp.ocnt('outbox_events', format($$type = 'booking.confirmed' and entity_id = %L and payload ? 'booking_id' and payload ? 'anchor_at'
                                                and not payload ? 'contact_name' and not payload ? 'title'$$, pg_temp.bid('Mgr practice'))),
  1::bigint, 'its payload has ids and times, never the title or contact');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(pg_temp.bk('court_b', 'Org admin game', 74, 75, p_kind => 'game')), '^[0-9a-f-]{36}$', 'org admin A books Court B at the same time');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.bk('court_a', 'Staff try', 80, 81)), 'ERR 42501 not allowed', 'staff A1 (facility_schedule view) cannot book');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'facility_schedule', 'edit');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(pg_temp.bk('court_a', 'Staff booking', 80, 81)), '^[0-9a-f-]{36}$', 'staff A1 with facility_schedule edit books');
select is(pg_temp.v(pg_temp.bk('court_b', 'Staff override', 82, 83, p_override => true)),
  'ERR 42501 only a facility schedule admin can book outside opening hours', 'but cannot pass the override (admin only)');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v(pg_temp.bk('court_a', 'A2 staff', 84, 85)), 'ERR 42501 not allowed', 'staff A2 (not at A1) cannot book at A1');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(pg_temp.bk('court_a', 'Org B', 84, 85)), 'ERR 42501 not allowed', 'org admin B cannot book at A1 (other organization)');
select is(pg_temp.v(pg_temp.bk('court_a', 'Org B here', 84, 85, p_loc => 'loc_b1')), 'ERR 22023 unknown space at this location',
  'nor book an org A space through its own location');
select pg_temp.act_as('u_platform');
select is(pg_temp.v(pg_temp.bk('court_a', 'Platform', 84, 85)), 'ERR 42501 not allowed', 'a platform admin (no person here) cannot book');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.v(pg_temp.bk('court_a', 'No account', 84, 85)), 'ERR 42501 not allowed', 'a user without an account cannot book');
select pg_temp.act_as('u_disabled_a');
select is(pg_temp.v(pg_temp.bk('court_a', 'Disabled', 84, 85)), 'ERR 42501 not allowed', 'a disabled account cannot book');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.v(pg_temp.bk('court_a', 'Aal1', 84, 85)), 'ERR 42501 not allowed', 'the org admin without a second factor cannot book');
select pg_temp.act_as('anon');
select is(pg_temp.v(pg_temp.bk('court_a', 'Anon', 84, 85)), 'ERR 42501 permission denied for function create_booking', 'anon cannot call it');
select pg_temp.act_as('service_role');
select is(pg_temp.v(pg_temp.bk('court_a', 'Server', 84, 85)), 'ERR 42501 not signed in', 'the server key without a user is refused');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('bookings', $$title in ('Staff try', 'Staff override', 'A2 staff', 'Org B', 'Org B here', 'Platform', 'No account', 'Disabled', 'Aal1', 'Anon', 'Server')$$),
  0::bigint, 'none of the refused calls wrote a booking');

-- module switch: facility_schedule off at A1
insert into public.location_modules (organization_id, location_id, module_key, enabled) values
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'facility_schedule', false);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(pg_temp.bk('court_a', 'Switched off', 86, 87)), 'ERR 42501 not allowed', 'with facility_schedule off at A1 even the org admin cannot book there');
select is(pg_temp.cnt('bookings', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint, 'nor see its bookings');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1');

-- ===========================================================================
-- Retries (client_submission_id)
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(pg_temp.bkc('loc_a1', 'gym', 'Replay', 90, 91, pg_temp.id('csid_r'))), '^[0-9a-f-]{36}$', 'org admin A books with a submission id');
select is(pg_temp.v(pg_temp.bkc('loc_a1', 'gym', 'Replay', 90, 91, pg_temp.id('csid_r'))), pg_temp.bid('Replay')::text,
  'sending it again returns the first booking''s id');
select is(pg_temp.v(pg_temp.bkc('loc_a1', 'gym', 'Replay changed', 92, 93, pg_temp.id('csid_r'))), pg_temp.bid('Replay')::text,
  'even with other fields (a retry is the first call)');
select is(pg_temp.ocnt('bookings', $$title like 'Replay%'$$) || '/' || pg_temp.evs('booking.confirmed', pg_temp.bid('Replay')), '1/1',
  'one booking and one booking.confirmed');
select is(pg_temp.v(pg_temp.bkc('loc_a2', 'space_a2', 'Replay A2', 90, 91, pg_temp.id('csid_r'))), 'ERR 22023 that submission id was already used',
  'the same id for another location is refused');
select is(pg_temp.v(format('public.create_booking(%L::uuid, %L::uuid, %L, %L, %L::timestamptz, %L::timestamptz, null)',
                           pg_temp.id('loc_a1'), pg_temp.id('gym'), 'No id', 'rental', pg_temp.t(95), pg_temp.t(96))),
  'ERR 22023 a booking needs a submission id', 'a booking without a submission id is refused');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bkc('loc_a1', 'court_b', 'Other person same id', 97, 98, pg_temp.id('csid_r'))), '^[0-9a-f-]{36}$',
  'twin: another person may use the same id');

-- ===========================================================================
-- Fields
-- ===========================================================================
select is(pg_temp.v(pg_temp.bk('court_a', '', 100, 101)), 'ERR 22023 a title needs 1 to 200 characters', 'an empty title is refused');
select is(pg_temp.v(pg_temp.bk('court_a', repeat('x', 201), 100, 101)), 'ERR 22023 a title needs 1 to 200 characters', 'a 201-character title is refused');
select is(pg_temp.v(pg_temp.bk('court_a', 'Party', 100, 101, p_kind => 'party')), 'ERR 22023 choose a kind of booking', 'an unknown kind is refused');
select is(pg_temp.v(pg_temp.bk('court_a', 'Backwards', 101, 100)), 'ERR 22023 a booking ends after it starts', 'an end before the start is refused');
select is(pg_temp.v(pg_temp.bk('court_a', 'Too long', 100, 125)), 'ERR 22023 a booking lasts at most 24 hours', 'a booking over 24 hours is refused');
select matches(pg_temp.v(pg_temp.bk('court_a', 'Exactly a day', 100, 124)), '^[0-9a-f-]{36}$', 'twin: exactly 24 hours is fine');
select is(pg_temp.v(pg_temp.bk('court_a', 'Past', -3, -2)), 'ERR 22023 a booking must end in the future', 'a booking that has ended is refused');
select is(pg_temp.v(pg_temp.bk('court_a', 'Far', 24 * 740, 24 * 740 + 1)), 'ERR 22023 a booking starts at most 2 years ahead', 'more than 2 years ahead is refused');
select is(pg_temp.v(pg_temp.bk('court_a', 'Long setup', 130, 131, p_setup => 241)), 'ERR 22023 setup and cleanup are 0 to 240 minutes', 'setup over 240 minutes is refused');
select is(pg_temp.v(pg_temp.bk('court_a', 'Negative cleanup', 130, 131, p_cleanup => -1)), 'ERR 22023 setup and cleanup are 0 to 240 minutes', 'negative cleanup is refused');
select is(pg_temp.v(pg_temp.bkc('loc_a1', 'court_a', 'Card', 130, 131, gen_random_uuid(), 'Coach', 'paid with 4111 1111 1111 1111')),
  'ERR 22023 do not enter card or account numbers', 'a card number in the contact note is refused');
select is(pg_temp.v(pg_temp.bkc('loc_a1', 'court_a', 'Card name', 130, 131, gen_random_uuid(), '4111111111111111', null)),
  'ERR 22023 do not enter card or account numbers', 'and in the contact name');
select matches(pg_temp.v(pg_temp.bkc('loc_a1', 'court_a', 'Phone', 130, 131, gen_random_uuid(), 'Coach Kim', 'call 555-123-4567')), '^[0-9a-f-]{36}$',
  'twin: a phone number is fine');
select is(pg_temp.v(pg_temp.bkc('loc_a1', 'court_a', 'Long note', 132, 133, gen_random_uuid(), 'Coach', repeat('n', 501))),
  'ERR 22023 a contact note has at most 500 characters', 'a contact note over 500 characters is refused');
select pg_temp.act_as('postgres');
insert into public.spaces (id, organization_id, location_id, space_kind_id, name, archived_at)
select pg_temp.id('old_room'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'Old room', now()
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'room';
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.bk('old_room', 'Archived', 134, 135)), 'ERR 22023 unknown space at this location', 'an archived space cannot be booked');
select is(pg_temp.v(pg_temp.bk('space_a2', 'Other location', 134, 135)), 'ERR 22023 unknown space at this location', 'nor a space of another location');

-- ===========================================================================
-- Opening hours and closures
-- ===========================================================================
select matches(pg_temp.v(pg_temp.bkt('space_a1', 'Monday swim', pg_temp.lt(pg_temp.mon() + 7, '10:00'), pg_temp.lt(pg_temp.mon() + 7, '11:00'))),
  '^[0-9a-f-]{36}$', 'the pool is booked inside its Monday hours');
select is(pg_temp.v(pg_temp.bkt('space_a1', 'Tuesday swim', pg_temp.lt(pg_temp.mon() + 8, '10:00'), pg_temp.lt(pg_temp.mon() + 8, '11:00'))),
  'ERR 23514 that time is outside the opening hours of A1 Main Pool', 'a Tuesday (no hours) is outside the opening hours (23514)');
select is(pg_temp.v(pg_temp.bkt('space_a1', 'Late swim', pg_temp.lt(pg_temp.mon() + 7, '21:30'), pg_temp.lt(pg_temp.mon() + 7, '22:30'))),
  'ERR 23514 that time is outside the opening hours of A1 Main Pool', 'a booking that runs past closing is refused');
select is(pg_temp.v(pg_temp.bkt('space_a1_lane', 'Lane Tuesday', pg_temp.lt(pg_temp.mon() + 8, '10:00'), pg_temp.lt(pg_temp.mon() + 8, '11:00'))),
  'ERR 23514 that time is outside the opening hours of A1 Lane 1', 'a lane without its own hours follows the pool''s hours');
select matches(pg_temp.v(pg_temp.bkt('space_a1_lane', 'Lane Tuesday', pg_temp.lt(pg_temp.mon() + 8, '10:00'), pg_temp.lt(pg_temp.mon() + 8, '11:00'),
                                     p_override => true)),
  '^[0-9a-f-]{36}$', 'the manager (facility_schedule admin) overrides');
select is((pg_temp.b('Lane Tuesday')).hours_override, true, 'and the booking records the override');
select matches(pg_temp.v(pg_temp.bkt('gym', 'Gym at 3 AM', pg_temp.lt(pg_temp.mon() + 8, '03:00'), pg_temp.lt(pg_temp.mon() + 8, '04:00'))),
  '^[0-9a-f-]{36}$', 'a space without hours (and whose parent has none) is always open');
select is((pg_temp.b('Gym at 3 AM')).hours_override, false, 'with no override recorded');
select pg_temp.act_as('postgres');
insert into public.space_closures (organization_id, location_id, space_id, starts_at, ends_at) values
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_b'), pg_temp.lt(pg_temp.mon() + 9, '00:00'), pg_temp.lt(pg_temp.mon() + 10, '00:00'));
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.bkt('court_b', 'Closed court', pg_temp.lt(pg_temp.mon() + 9, '10:00'), pg_temp.lt(pg_temp.mon() + 9, '11:00'))),
  'ERR 23514 Court B is closed at that time', 'a closed court cannot be booked');
select is(pg_temp.v(pg_temp.bkt('gym', 'Gym with closed court', pg_temp.lt(pg_temp.mon() + 9, '10:00'), pg_temp.lt(pg_temp.mon() + 9, '11:00'))),
  'ERR 23514 Gym is closed at that time', 'nor the whole Gym while one of its courts is closed');
select matches(pg_temp.v(pg_temp.bkt('court_a', 'Open court', pg_temp.lt(pg_temp.mon() + 9, '10:00'), pg_temp.lt(pg_temp.mon() + 9, '11:00'))),
  '^[0-9a-f-]{36}$', 'twin: the other court is open');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.bkt('court_b', 'Closed by staff', pg_temp.lt(pg_temp.mon() + 9, '12:00'), pg_temp.lt(pg_temp.mon() + 9, '13:00'), p_override => true)),
  'ERR 42501 only a facility schedule admin can book outside opening hours', 'staff with edit cannot override a closure');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(pg_temp.bkt('court_b', 'Closed but needed', pg_temp.lt(pg_temp.mon() + 9, '12:00'), pg_temp.lt(pg_temp.mon() + 9, '13:00'), p_override => true)),
  '^[0-9a-f-]{36}$', 'the org admin overrides the closure');

-- ===========================================================================
-- update_booking
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.upd('Mgr practice', 'court_a', 'Mgr practice', 76, 77)), '', 'the manager moves the practice two hours later');
select is(pg_temp.evs('booking.rescheduled', pg_temp.bid('Mgr practice')), 1::bigint, 'one booking.rescheduled');
select is(pg_temp.ocnt('outbox_events', format($$type = 'booking.rescheduled' and entity_id = %L and (payload->>'previous_start_at')::timestamptz = %L
                                                and (payload->>'start_at')::timestamptz = %L$$,
                                              pg_temp.bid('Mgr practice'), pg_temp.t(74), pg_temp.t(76))),
  1::bigint, 'it carries the previous and the new start');
select is(pg_temp.ocnt('booking_space_holds', format('booking_id = %L and held_range = tstzrange(%L::timestamptz, %L::timestamptz)',
                                                    pg_temp.bid('Mgr practice'), pg_temp.t(76), pg_temp.t(77))), 1::bigint, 'its hold moved too');
select is(pg_temp.v(pg_temp.upd('Mgr practice', 'court_a', 'Mgr practice renamed', 76, 77)), '', 'a new title only');
select is(pg_temp.evs('booking.rescheduled', pg_temp.bid('Mgr practice renamed')), 1::bigint, 'is not a reschedule (no new event)');
select matches(pg_temp.v(pg_temp.upd('Mgr practice renamed', 'court_b', 'Mgr practice renamed', 74, 75)),
  '^ERR 23P01 Court B is already booked ' || to_char(pg_temp.t(74) at time zone 'America/New_York', 'Dy Mon FMDD, FMHH12:MI AM') || ' to ',
  'a move onto another booking clashes');
select is((pg_temp.b('Mgr practice renamed')).start_at, pg_temp.t(76), 'and the booking stays where it was');
select is(pg_temp.ocnt('booking_space_holds', format('booking_id = %L', pg_temp.bid('Mgr practice renamed'))), 1::bigint, 'with its hold');
select is(pg_temp.v(pg_temp.upd('Mgr practice renamed', 'space_a2', 'Mgr practice renamed', 76, 77)), 'ERR 22023 unknown space at this location',
  'a move to a space of another location is refused');
select is(pg_temp.v(format('public.update_booking(%L::uuid, %L::uuid, %L, %L::timestamptz, %L::timestamptz, 0, 0, null, null)',
                           pg_temp.bid('Mgr practice renamed'), pg_temp.id('court_a'), 'Mgr practice renamed', pg_temp.t(76), pg_temp.t(77))),
  '', 'sending the same fields again changes nothing');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v(pg_temp.upd('Mgr practice renamed', 'court_a', 'Hijack', 76, 77)), 'ERR 42501 not allowed', 'staff A2 cannot change an A1 booking');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(pg_temp.upd('Mgr practice renamed', 'court_a', 'Hijack', 76, 77)), 'ERR 42501 not allowed', 'org admin B cannot either');
select pg_temp.act_as('postgres');
select is((pg_temp.b('Mgr practice renamed')).title, 'Mgr practice renamed', 'the title is unchanged');

-- ===========================================================================
-- cancel_booking
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(format('public.cancel_booking(%L)', pg_temp.bid('Org admin game'))), 'ERR 42501 not allowed', 'org admin B cannot cancel an A1 booking');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.cancel_booking(%L)', pg_temp.bid('Org admin game'))), '', 'the manager cancels the game');
select is(pg_temp.ocnt('bookings', format($$id = %L and status = 'cancelled' and cancelled_at is not null and cancelled_by_person_id = %L$$,
                                          pg_temp.bid('Org admin game'), pg_temp.id('p_manager_a1'))), 1::bigint, 'it is cancelled, by the manager');
select is(pg_temp.ocnt('booking_space_holds', format('booking_id = %L and active', pg_temp.bid('Org admin game'))), 0::bigint, 'its holds stop counting');
select is(pg_temp.evs('booking.cancelled', pg_temp.bid('Org admin game')), 1::bigint, 'one booking.cancelled');
select is(pg_temp.v(format('public.cancel_booking(%L)', pg_temp.bid('Org admin game'))), 'ERR 22023 this booking is already cancelled', 'cancelling again is refused');
select is(pg_temp.v(pg_temp.upd('Org admin game', 'court_b', 'Revived', 74, 75)), 'ERR 22023 this booking is cancelled', 'a cancelled booking cannot change');
select matches(pg_temp.v(pg_temp.bk('court_b', 'Rebooked', 74, 75)), '^[0-9a-f-]{36}$', 'the time is free again');
select pg_temp.act_as('postgres');
insert into public.bookings (id, organization_id, location_id, space_id, title, kind, start_at, end_at, created_by_person_id, client_submission_id)
values (pg_temp.id('bk_past'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_a'), 'Yesterday', 'rental', pg_temp.t(-26), pg_temp.t(-25),
        pg_temp.id('p_manager_a1'), gen_random_uuid());
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.cancel_booking(%L)', pg_temp.id('bk_past'))), 'ERR 22023 a booking that has ended cannot be cancelled', 'a booking that has ended cannot be cancelled');
select is(pg_temp.v(pg_temp.upd('Yesterday', 'court_a', 'Yesterday', 100, 101)), 'ERR 22023 a booking that has ended cannot change', 'nor changed');

-- ===========================================================================
-- find_free_spaces
-- ===========================================================================
select is(pg_temp.free(80, 81), 'Court B', 'at hours 80-81 (staff A1 has Court A) only Court B is free of the Gym''s spaces');
select is(pg_temp.free(480, 481), 'Court A, Court B, Gym', 'at a free time all three are');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.free(80, 81), 'Court B', 'staff (facility_schedule view) may look');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.free(80, 81), 'ERR 42501 not allowed', 'staff A2 may not look at A1');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.free(80, 81), 'ERR 42501 not allowed', 'nor org admin B');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.free(80, 105), 'ERR 22023 a booking lasts at most 24 hours', 'a window over 24 hours is refused');

-- ===========================================================================
-- Series: who may, fields, cancel
-- ===========================================================================
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v(format($$(select row(s.*)::text from public.create_booking_series(%L::uuid, %L::uuid, 'S', 'program', array[1], '09:00', 60, %L::date, %L::date, %L::uuid) s)$$,
                           pg_temp.id('loc_a1'), pg_temp.id('gym'), pg_temp.today_a1() + 30, pg_temp.today_a1() + 40, gen_random_uuid())),
  'ERR 42501 not allowed', 'staff A2 cannot make a series at A1');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format($$(select row(s.*)::text from public.create_booking_series(%L::uuid, %L::uuid, 'S', 'program', array[8], '09:00', 60, %L::date, %L::date, %L::uuid) s)$$,
                           pg_temp.id('loc_a1'), pg_temp.id('gym'), pg_temp.today_a1() + 30, pg_temp.today_a1() + 40, gen_random_uuid())),
  'ERR 22023 choose days of the week', 'day 8 is refused');
select is(pg_temp.v(format($$(select row(s.*)::text from public.create_booking_series(%L::uuid, %L::uuid, 'S', 'program', array[1], '09:00', 60, %L::date, %L::date, %L::uuid) s)$$,
                           pg_temp.id('loc_a1'), pg_temp.id('gym'), pg_temp.today_a1() - 1, pg_temp.today_a1() + 40, gen_random_uuid())),
  'ERR 22023 a series starts today or later', 'a series that starts yesterday is refused');
select is(pg_temp.v(format($$(select row(s.*)::text from public.create_booking_series(%L::uuid, %L::uuid, 'S', 'program', array[1], '09:00', 60, %L::date, %L::date, %L::uuid) s)$$,
                           pg_temp.id('loc_a1'), pg_temp.id('gym'), pg_temp.today_a1() + 1, pg_temp.today_a1() + 365, gen_random_uuid())),
  'ERR 22023 a series spans at most 52 weeks', 'a series over 52 weeks is refused');
select is(pg_temp.v(format($$(select row(s.*)::text from public.create_booking_series(%L::uuid, %L::uuid, 'S', 'program', array[%s], '09:00', 60, %L::date, %L::date, %L::uuid) s)$$,
                           pg_temp.id('loc_a1'), pg_temp.id('gym'), extract(isodow from pg_temp.today_a1() + 31)::int % 7 + 1,
                           pg_temp.today_a1() + 31, pg_temp.today_a1() + 31, gen_random_uuid())),
  'ERR 22023 no dates match those days', 'a one-day series on another weekday has no dates');
-- the pool on Mondays and Tuesdays: Tuesdays are outside its hours
select is(pg_temp.v(format($$(select row(s.series_id is null, s.booking_count, cardinality(s.clash_dates), cardinality(s.closed_dates))::text
                              from public.create_booking_series(%L::uuid, %L::uuid, 'Pool club', 'program', array[1, 2], '09:00', 60, %L::date, %L::date, %L::uuid) s)$$,
                           pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.mon() + 14, pg_temp.mon() + 22, pg_temp.id('ser_pool'))),
  '(t,0,0,2)', 'a series on Mondays and Tuesdays at the pool: the two Tuesdays are closed dates, so nothing is written');
select matches(pg_temp.v(format($$(select row(s.*)::text from public.create_booking_series(%L::uuid, %L::uuid, 'Pool club', 'program', array[1, 2], '09:00', 60,
                                    %L::date, %L::date, %L::uuid, p_skip_conflicts => true) s)$$,
                           pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.mon() + 14, pg_temp.mon() + 22, pg_temp.id('ser_pool2'))),
  format('^\([0-9a-f-]{36},2,\{\},"\{%s,%s\}",\{\}\)$', pg_temp.mon() + 15, pg_temp.mon() + 22), 'with skip: the two Mondays are booked, the Tuesdays reported');
select is(pg_temp.ocnt('bookings', $$title = 'Pool club' and series_id is not null and client_submission_id is null$$), 2::bigint,
  'series bookings carry the series, not a submission id');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(format('public.cancel_booking_series(%L, %L::date)', (pg_temp.b('Pool club')).series_id, pg_temp.today_a1())),
  'ERR 42501 not allowed', 'org admin B cannot cancel an A1 series');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.cancel_booking_series(%L, %L::date)', (select series_id from public.bookings where title = 'Pool club' limit 1), pg_temp.mon() + 21)),
  '1', 'cancelling from the second Monday on cancels one booking');
select is(pg_temp.ocnt('bookings', $$title = 'Pool club' and status = 'confirmed'$$), 1::bigint, 'the first stays');
select is(pg_temp.ocnt('booking_series', format($$title = 'Pool club' and cancelled_from = %L$$, pg_temp.mon() + 21)), 1::bigint, 'the series records the date');
select is(pg_temp.v(format('public.cancel_booking_series(%L, %L::date)', (select series_id from public.bookings where title = 'Pool club' limit 1), pg_temp.mon() + 21)),
  '0', 'again: nothing more to cancel');

-- ===========================================================================
-- Reads (RLS): bookings, series and holds by facility_schedule view at the location
-- ===========================================================================
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_staff_a1') and module_key = 'facility_schedule';
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('bookings'), pg_temp.ocnt('bookings', format('location_id = %L', pg_temp.id('loc_a1'))), 'staff A1 (view) sees every A1 booking');
select is(pg_temp.cnt('booking_series'), pg_temp.ocnt('booking_series', format('location_id = %L', pg_temp.id('loc_a1'))), 'and every A1 series');
select is(pg_temp.cnt('booking_space_holds'), pg_temp.ocnt('booking_space_holds', format('location_id = %L', pg_temp.id('loc_a1'))), 'and every A1 hold');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('bookings', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint, 'staff A2 sees no A1 booking');
select is(pg_temp.cnt('booking_space_holds', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint, 'nor its holds');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('bookings') + pg_temp.cnt('booking_series') + pg_temp.cnt('booking_space_holds'), 0::bigint,
  'org admin B sees no booking, series or hold of org A');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.cnt('bookings'), 0::bigint, 'a user without an account sees none');
select pg_temp.act_as('anon');
select is(pg_temp.cnt('bookings') + pg_temp.cnt('booking_series') + pg_temp.cnt('booking_space_holds'), -3::bigint, 'anon has no privilege on the three tables');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('bookings') + pg_temp.cnt('booking_series') + pg_temp.cnt('booking_space_holds'), -3::bigint,
  'nor the server key (the worker reads through worker_booking_for_event)');

-- Writes: only through the functions
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try(format($$insert into public.bookings (organization_id, location_id, space_id, title, kind, start_at, end_at, created_by_person_id, client_submission_id)
                               values (%L, %L, %L, 'Direct', 'rental', %L, %L, %L, gen_random_uuid())$$,
                             pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_a'), pg_temp.t(200), pg_temp.t(201), pg_temp.id('p_orgadmin_a'))),
  '42501', 'the org admin cannot insert a booking directly');
select is(pg_temp.affected($$update public.bookings set title = 'Direct'$$), -1::bigint, 'nor update one');
select is(pg_temp.affected('delete from public.bookings'), -1::bigint, 'nor delete one');
select is(pg_temp.affected('update public.booking_space_holds set active = false'), -1::bigint, 'nor switch off a hold');
select is(pg_temp.affected('delete from public.booking_space_holds'), -1::bigint, 'nor delete one');
select is(pg_temp.affected($$update public.booking_series set title = 'Direct'$$), -1::bigint, 'nor change a series');
select is(pg_temp.affected('delete from public.booking_series'), -1::bigint, 'nor delete one');

-- Audit: contact details are redacted. Match the whole phone number: a bare '555' also matched the random
-- ids and the microseconds of the row's timestamps, so this failed now and then.
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log a where a.table_name = 'bookings' and a.row_id = pg_temp.bid('Phone')::text
           and (coalesce(a.new_row::text, '') || coalesce(a.old_row::text, '')) ~ '(Coach Kim|555-123-4567)'),
  0::bigint, 'the audit log keeps no contact name or note');
select is((select count(*) from public.audit_log a where a.table_name = 'bookings' and a.row_id = pg_temp.bid('Phone')::text), 2::bigint,
  'but records the booking (insert, then its confirmation event id)');

select * from finish();
rollback;
