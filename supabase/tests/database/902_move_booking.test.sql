-- Phase 8 (20261225000100): move_booking, the day view's drag. It keeps the title, kind, setup, cleanup, contact and public
-- name from the locked row and runs update_booking, so every booking rule applies: the clash (23P01, holds of divided
-- spaces, ADR-0006), an active space of the same location, opening hours and closures with no override (even for an admin),
-- a confirmed booking that has not ended, the permission (facility_schedule edit, the same 42501 for unknown and foreign),
-- the booking_edit write limit, and booking.rescheduled exactly once. Every deny has an allowed twin.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(49);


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
delete from public.facility_public_links;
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
-- Helpers for this file (the same in 440, 450, 460 and 470)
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
-- ---------------------------------------------------------------------------
-- Helpers for the Phase 8 public schedule files (the same in 900, 901 and 902)
-- ---------------------------------------------------------------------------
-- Spaces of these files at A1, without opening hours (always open): Gym, with Court A and Court B under it (ADR-0006);
-- A2 Hall at A2 and B Hall at B1, also always open.
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('gym'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'Gym'
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'gym';
insert into public.spaces (id, organization_id, location_id, space_kind_id, parent_space_id, name)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, pg_temp.id('gym'), v.nm
from (values ('court_a', 'Court A'), ('court_b', 'Court B')) v (k, nm)
join public.space_kinds k on k.organization_id = pg_temp.id('org_a') and k.key = 'court';
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id(v.k), pg_temp.id(v.org), pg_temp.id(v.loc), k.id, v.nm
from (values ('hall_a2', 'org_a', 'loc_a2', 'A2 Hall'), ('hall_b1', 'org_b', 'loc_b1', 'B Hall')) v (k, org, loc, nm)
join public.space_kinds k on k.organization_id = pg_temp.id(v.org) and k.key = 'gym';
-- bkc: the SQL of a create_booking call with contact details (a fresh submission id each time).
create function pg_temp.bkc(p_loc text, p_space text, p_title text, p_from numeric, p_to numeric,
                            p_contact_name text default null, p_contact_note text default null,
                            p_setup integer default 0, p_cleanup integer default 0)
returns text language sql volatile as $f$
  select format('public.create_booking(%L::uuid, %L::uuid, %L, %L, %L::timestamptz, %L::timestamptz, %L::uuid, %s, %s, %L, %L, false)',
                pg_temp.id(p_loc), pg_temp.id(p_space), p_title, 'rental', pg_temp.t(p_from), pg_temp.t(p_to), gen_random_uuid(),
                p_setup, p_cleanup, p_contact_name, p_contact_note)
$f$;
grant execute on function pg_temp.bkc(text, text, text, numeric, numeric, text, text, integer, integer) to public;
-- evs: how many outbox events of a type are about a booking.
create function pg_temp.evs(p_type text, p_booking uuid) returns bigint language sql stable security definer set search_path = ''
as $f$ select count(*) from public.outbox_events e where e.type = p_type and e.entity_id = p_booking $f$;
grant execute on function pg_temp.evs(text, uuid) to public;
-- toks: tokens handed out in this file, by name. tok: one of them.
create temp table toks (k text primary key, t text);
grant all on toks to public;
create function pg_temp.tok(p_k text) returns text language sql stable as $f$ select t from toks where k = p_k $f$;
grant execute on function pg_temp.tok(text) to public;
-- issue: issue_public_link as the current role; keeps the token under p_k and returns it (or the error).
create function pg_temp.issue(p_k text, p_loc text, p_kind text) returns text language plpgsql as $f$
declare r text;
begin
  r := public.issue_public_link(pg_temp.id(p_loc), p_kind);
  insert into toks values (p_k, r) on conflict (k) do update set t = excluded.t;
  return r;
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.issue(text, text, text) to public;
-- pub: public_facility_schedule as the current role, as text ('' for null), or the error.
create function pg_temp.pub(p_token text, p_kind text, p_space uuid default null) returns text language plpgsql as $f$
begin
  return coalesce(public.public_facility_schedule(p_token, p_kind, p_space)::text, '');
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.pub(text, text, uuid) to public;
-- pubj: the same as jsonb (null when refused or null).
create function pg_temp.pubj(p_token text, p_kind text, p_space uuid default null) returns jsonb language plpgsql as $f$
begin
  return public.public_facility_schedule(p_token, p_kind, p_space);
exception when others then return null;
end $f$;
grant execute on function pg_temp.pubj(text, text, uuid) to public;
-- link: the facility_public_links row of a location and kind, with the owner's rights.
create function pg_temp.link(p_loc text, p_kind text) returns public.facility_public_links language sql stable security definer
set search_path = '' as $f$ select l from public.facility_public_links l where l.location_id = pg_temp.id(p_loc) and l.kind = p_kind $f$;
grant execute on function pg_temp.link(text, text) to public;
-- upd: the SQL of an update_booking call (every field, no contact).
create function pg_temp.upd(p_title text, p_space text, p_new_title text, p_from numeric, p_to numeric, p_override boolean default false)
returns text language sql stable as $f$
  select format('public.update_booking(%L::uuid, %L::uuid, %L, %L::timestamptz, %L::timestamptz, 0, 0, null, null, %L::boolean)',
                pg_temp.bid(p_title), pg_temp.id(p_space), p_new_title, pg_temp.t(p_from), pg_temp.t(p_to), p_override)
$f$;
grant execute on function pg_temp.upd(text, text, text, numeric, numeric, boolean) to public;

-- mv: the SQL of a move_booking call for the booking with this title.
create function pg_temp.mv(p_title text, p_space text, p_from numeric, p_to numeric) returns text language sql stable as $f$
  select format('public.move_booking(%L::uuid, %L::uuid, %L::timestamptz, %L::timestamptz)',
                pg_temp.bid(p_title), pg_temp.id(p_space), pg_temp.t(p_from), pg_temp.t(p_to))
$f$;
grant execute on function pg_temp.mv(text, text, numeric, numeric) to public;
-- mvt: the same with local times at A1.
create function pg_temp.mvt(p_title text, p_space text, p_from timestamptz, p_to timestamptz) returns text language sql stable as $f$
  select format('public.move_booking(%L::uuid, %L::uuid, %L::timestamptz, %L::timestamptz)',
                pg_temp.bid(p_title), pg_temp.id(p_space), p_from, p_to)
$f$;
grant execute on function pg_temp.mvt(text, text, timestamptz, timestamptz) to public;
-- next_monday: the next Monday at A1 (A1 Main Pool is open on Mondays 06:00 to 22:00 only).
create function pg_temp.next_monday() returns date language sql stable
as $f$ select pg_temp.today_a1() + (8 - extract(isodow from pg_temp.today_a1())::int) $f$;
grant execute on function pg_temp.next_monday() to public;

-- ===========================================================================
-- Setup
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bkc('loc_a1', 'gym', 'Move me', 26, 27, 'Pat Secret', 'Call Quiz Wolf', 15, 10)), '^[0-9a-f-]{36}$',
  '(setup) a gym booking with a contact, setup and cleanup');
select is(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Move me'), 'Open gym')), '', '(setup) its public name');
select matches(pg_temp.v(pg_temp.bkc('loc_a1', 'court_a', 'Court blocker', 40, 41)), '^[0-9a-f-]{36}$', '(setup) a Court A booking');
select pg_temp.act_as('postgres');
create temp table before_move as select * from public.bookings where title = 'Move me';
grant select on before_move to public;

-- ===========================================================================
-- A move keeps everything but the space and the time
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.mv('Move me', 'court_b', 28, 29.5)), '', 'an editor moves and resizes the booking');
select pg_temp.act_as('postgres');
select is(((pg_temp.b('Move me')).space_id, (pg_temp.b('Move me')).start_at, (pg_temp.b('Move me')).end_at),
          (pg_temp.id('court_b'), pg_temp.t(28), pg_temp.t(29.5)), 'the new space, start and end are stored');
select is(((pg_temp.b('Move me')).contact_name, (pg_temp.b('Move me')).contact_note), ('Pat Secret'::text, 'Call Quiz Wolf'::text),
  'the contact name and note are kept');
select is(((pg_temp.b('Move me')).title, (pg_temp.b('Move me')).kind, (pg_temp.b('Move me')).setup_minutes,
           (pg_temp.b('Move me')).cleanup_minutes, (pg_temp.b('Move me')).public_title, (pg_temp.b('Move me')).status),
          (select (b.title, b.kind, b.setup_minutes, b.cleanup_minutes, b.public_title, b.status) from before_move b),
  'the title, kind, setup, cleanup, public name and status are kept');
select is((pg_temp.b('Move me')).hours_override, false, 'never an override');
select is(pg_temp.evs('booking.rescheduled', pg_temp.bid('Move me')), 1::bigint, 'exactly one booking.rescheduled');
select is((select string_agg(s.name, ', ' order by s.name) from public.booking_space_holds h join public.spaces s on s.id = h.space_id
           where h.booking_id = pg_temp.bid('Move me') and h.active),
  (select string_agg(s.name, ', ' order by s.name) from public.spaces s
   where s.id in (select x from unnest(private.booking_hold_spaces(pg_temp.id('court_b'))) x)),
  'the holds follow the new space');
select is((select count(*) from public.booking_space_holds h where h.booking_id = pg_temp.bid('Move me')
           and h.held_range <> tstzrange(pg_temp.t(28) - interval '15 minutes', pg_temp.t(29.5) + interval '10 minutes', '[)')), 0::bigint,
  'and the new time with setup and cleanup');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.mv('Move me', 'court_b', 28, 29.5)), '', 'the same place and time again is allowed');
select is(pg_temp.evs('booking.rescheduled', pg_temp.bid('Move me')), 1::bigint, 'and emits nothing');

-- ===========================================================================
-- Every update_booking rule applies
-- ===========================================================================
-- The clash, also through the holds of a divided space (the gym holds both courts).
select matches(pg_temp.v(pg_temp.mv('Move me', 'court_a', 40.5, 41.5)), '^ERR 23P01 ', 'a clash on the same space is refused with 23P01');
select matches(pg_temp.v(pg_temp.mv('Move me', 'gym', 40.5, 41.5)), '^ERR 23P01 ', 'the gym over a Court A booking is refused with 23P01');
select matches(pg_temp.v(pg_temp.mv('Move me', 'court_a', 40.5 - 0.25 - 1, 40)), '^ERR 23P01 ', 'the cleanup counts for the clash');
select is(pg_temp.v(pg_temp.mv('Move me', 'court_b', 40.5, 41.5)), '', 'twin: Court B at that time is free');
select is(pg_temp.ocnt('bookings', $$title = 'Move me' and space_id = '$$ || pg_temp.id('court_b') || $$' and start_at = '$$ || pg_temp.t(40.5) || $$'$$), 1::bigint,
  '(moved there)');
-- Same location only.
select matches(pg_temp.v(pg_temp.mv('Move me', 'hall_a2', 50, 51)), '^ERR 22023 unknown space at this location', 'a space of another location is refused');
select matches(pg_temp.v(pg_temp.mv('Move me', 'hall_b1', 50, 51)), '^ERR 22023 unknown space at this location', 'a space of another organization is refused');
select matches(pg_temp.v(pg_temp.mv('Move me', 'no_such_space', 50, 51)), '^ERR 22023 unknown space at this location', 'an unknown space is refused');
-- Times.
select matches(pg_temp.v(pg_temp.mv('Move me', 'court_b', 51, 50)), '^ERR 22023 ', 'an end before the start is refused');
select matches(pg_temp.v(format('public.move_booking(%L::uuid, %L::uuid, null, %L::timestamptz)', pg_temp.bid('Move me'), pg_temp.id('court_b'), pg_temp.t(51))),
  '^ERR 22023 ', 'a null start is refused');
-- Opening hours and closures: never overridden, even for a facility_schedule admin.
select matches(pg_temp.v(pg_temp.mvt('Move me', 'space_a1', pg_temp.lt(pg_temp.next_monday(), '22:30'), pg_temp.lt(pg_temp.next_monday(), '23:30'))),
  '^ERR 23514 that time is outside the opening hours of A1 Main Pool', 'outside opening hours is refused, also for an admin');
select is(pg_temp.v(pg_temp.mvt('Move me', 'space_a1', pg_temp.lt(pg_temp.next_monday(), '10:00'), pg_temp.lt(pg_temp.next_monday(), '11:00'))), '',
  'twin: inside opening hours is allowed');
select pg_temp.act_as('postgres');
insert into public.space_closures (id, organization_id, location_id, space_id, starts_at, ends_at) values
  (pg_temp.id('closure_gym'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('gym'), pg_temp.t(60), pg_temp.t(62));
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.mv('Move me', 'gym', 60.5, 61.5)), '^ERR 23514 .*closed', 'a closure is refused');
select matches(pg_temp.v(pg_temp.mv('Move me', 'gym', 62.1, 63)), '^ERR 23514 .*closed during the setup or cleanup', 'a closure during the setup is refused');
select is(pg_temp.v(pg_temp.mv('Move me', 'gym', 63, 64)), '', 'twin: after the closure and the setup is allowed');
-- An archived space as the target.
select pg_temp.act_as('postgres');
update public.spaces set archived_at = now() where id = pg_temp.id('hall_a2');
insert into public.spaces (id, organization_id, location_id, space_kind_id, name, archived_at)
select pg_temp.id('old_hall'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'Old hall', now()
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'gym';
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.mv('Move me', 'old_hall', 70, 71)), '^ERR 22023 unknown space at this location', 'an archived space is refused');
-- A cancelled booking, an ended one.
select matches(pg_temp.v(pg_temp.bkc('loc_a1', 'court_b', 'To cancel', 80, 81)), '^[0-9a-f-]{36}$', '(setup) a booking');
select is(pg_temp.v(format('public.cancel_booking(%L::uuid)', pg_temp.bid('To cancel'))), '', '(setup) cancelled');
select matches(pg_temp.v(pg_temp.mv('To cancel', 'court_b', 82, 83)), '^ERR 22023 this booking is cancelled', 'a cancelled booking cannot move');
select pg_temp.act_as('postgres');
insert into public.bookings (organization_id, location_id, space_id, title, kind, start_at, end_at, created_by_person_id, client_submission_id)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_b'), 'Ended', 'rental', pg_temp.t(-5), pg_temp.t(-4),
        pg_temp.id('p_manager_a1'), gen_random_uuid());
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.mv('Ended', 'court_b', 90, 91)), '^ERR 22023 a booking that has ended cannot change', 'an ended booking cannot move');
select pg_temp.act_as('postgres');
select is(((pg_temp.b('Move me')).space_id, (pg_temp.b('Move me')).start_at), (pg_temp.id('gym'), pg_temp.t(63)),
  'the refused moves changed nothing');
select is(((pg_temp.b('Move me')).contact_name, (pg_temp.b('Move me')).contact_note), ('Pat Secret'::text, 'Call Quiz Wolf'::text),
  'and the contact is still there after every move');

-- ===========================================================================
-- Who can move
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.mv('Move me', 'gym', 64, 65)), 'ERR 42501 not allowed', 'staff with view cannot move a booking');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v(pg_temp.mv('Move me', 'gym', 64, 65)), 'ERR 42501 not allowed', 'staff of another location cannot');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(pg_temp.mv('Move me', 'gym', 64, 65)), 'ERR 42501 not allowed', 'another organization''s admin cannot');
select is(pg_temp.v(format('public.move_booking(%L::uuid, %L::uuid, %L::timestamptz, %L::timestamptz)', pg_temp.id('no_such_booking'),
                           pg_temp.id('gym'), pg_temp.t(64), pg_temp.t(65))), 'ERR 42501 not allowed', 'an unknown booking gets the same refusal');
select pg_temp.act_as('anon');
select matches(pg_temp.v(pg_temp.mv('Move me', 'gym', 64, 65)), '^ERR 42501 permission denied', 'anon cannot call it');
select pg_temp.act_as('service_role');
select is(pg_temp.v(pg_temp.mv('Move me', 'gym', 64, 65)), 'ERR 42501 not signed in', 'the server key without a user is not signed in');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(pg_temp.mv('Move me', 'gym', 64, 65)), '', 'twin: the organization admin can');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.v(pg_temp.mv('Move me', 'gym', 66, 67)), 'ERR 42501 not allowed', 'but not at aal1 (admin tier)');
select pg_temp.act_as('postgres');
select is((pg_temp.b('Move me')).start_at, pg_temp.t(64), 'only the allowed moves changed it');

-- ===========================================================================
-- The booking_edit write limit (120 per 10 minutes, shared with update_booking)
-- ===========================================================================
select pg_temp.reset_limits();
select pg_temp.act_as('u_manager_a1');
select is((select count(*) from generate_series(1, 120) g
           where pg_temp.v(pg_temp.mv('Move me', 'gym', 100 + g, 100.5 + g)) = ''), 120::bigint, '120 moves in 10 minutes are allowed');
select matches(pg_temp.v(pg_temp.mv('Move me', 'gym', 300, 301)), '^ERR PT429 slow down', 'the 121st is refused with PT429');
select matches(pg_temp.v(pg_temp.upd('Move me', 'gym', 'Move me', 300, 301)), '^ERR PT429 slow down', 'and so is update_booking (one limit)');
select pg_temp.act_as('postgres');
select is(pg_temp.evs('booking.rescheduled', pg_temp.bid('Move me')), 1::bigint + 1 + 1 + 1 + 1 + 120,
  'one booking.rescheduled per move that changed something');
select results_eq($$select p.prosecdef, p.proconfig = array['search_path=""'], has_function_privilege('anon', p.oid, 'execute'),
                           has_function_privilege('authenticated', p.oid, 'execute'), has_function_privilege('public', p.oid, 'execute')
                    from pg_proc p where p.oid = 'public.move_booking(uuid, uuid, timestamptz, timestamptz)'::regprocedure$$,
  $$values (true, true, false, true, false)$$, 'move_booking: SECURITY DEFINER, search_path empty, authenticated, not anon');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
