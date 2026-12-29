-- Phase 8 (20261225000100): public_facility_schedule, the one function anon can call. The roadmap gate: a public feed never
-- shows a contact or a private title (nor a kind, an id, a cancelled booking, or anything of another location or
-- organization); a wrong, mismatched, rotated or turned-off token, an archived location, the module switched off and a
-- foreign space filter all answer the same null; the windows are fixed per kind; at most 1,000 bookings; the per-link option
-- to hide public names; only anon may call it.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(93);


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

-- ===========================================================================
-- Setup: bookings at A1, A2 and B1, and a link of each kind
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select pg_temp.v(pg_temp.bkc('loc_a1', 'gym', 'Private Alpha', 26, 27, 'Pat Secret', 'Call Quiz Wolf'));
select pg_temp.v(pg_temp.bkc('loc_a1', 'court_a', 'Private Beta', 30, 31, 'Lee Hidden', 'Gate Xylo Yurt'));
select pg_temp.v(pg_temp.bkc('loc_a1', 'court_b', 'Private Gamma', 34, 35));
select pg_temp.v(format('public.cancel_booking(%L::uuid)', pg_temp.bid('Private Gamma')));
select pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Private Alpha'), 'Open gym'));
select pg_temp.issue('sched_a1', 'loc_a1', 'schedule');
select pg_temp.issue('feed_a1', 'loc_a1', 'feed');
select pg_temp.issue('board_a1', 'loc_a1', 'board');
-- Public names are off until an admin turns them on (20261225000100 review fix L2).
select pg_temp.act_as('postgres');
select is((select string_agg(l.kind || '=' || l.show_public_titles, ', ' order by l.kind) from public.facility_public_links l
           where l.location_id = pg_temp.id('loc_a1')),
  'board=false, feed=false, schedule=false', 'a new link hides public names by default');
select pg_temp.act_as('anon');
select is((select string_agg(distinct e ->> 'title', ', ') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed') -> 'bookings') e),
  'Booked', 'so the booking with a public name still shows as Booked');
select pg_temp.act_as('u_manager_a1');
select pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, true, 14)', pg_temp.id('loc_a1'), k))
from unnest(array['schedule', 'feed', 'board']) k;
select pg_temp.act_as('u_orgadmin_a');
select pg_temp.v(pg_temp.bkc('loc_a2', 'hall_a2', 'Private A2 party', 28, 29, 'Kim Other'));
select pg_temp.issue('sched_a2', 'loc_a2', 'schedule');
select pg_temp.act_as('u_orgadmin_b');
select pg_temp.v(pg_temp.bkc('loc_b1', 'hall_b1', 'Private B meeting', 26, 27, 'Bo Contact'));
select pg_temp.issue('sched_b1', 'loc_b1', 'schedule');
select pg_temp.act_as('postgres');
select is((select count(*) from toks where t ~ '^[A-Za-z0-9_-]{43}$'), 5::bigint, '(setup) five links are on');
select is(pg_temp.ocnt('bookings', $$title like 'Private%' and status = 'confirmed'$$), 4::bigint, '(setup) four confirmed bookings, one cancelled');

-- ===========================================================================
-- What anon reads
-- ===========================================================================
select pg_temp.act_as('anon');
select is(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule') ->> 'location', 'A1 Arena', 'the schedule link names its location');
select is(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule') ->> 'time_zone', 'America/New_York', 'and its time zone');
select is((select string_agg(e ->> 'space' || ': ' || (e ->> 'title'), ', ' order by e ->> 'start_at')
           from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule') -> 'bookings') e where e ->> 'held_by' is null),
  'Gym: Open gym, Court A: Booked', 'the confirmed bookings: the public name, or Booked; the cancelled one is not there');
select is((select string_agg(k, ',' order by k) from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule') -> 'bookings') e,
                  jsonb_object_keys(e) k group by e ->> 'uid' limit 1),
  'end_at,held_by,space,space_key,start_at,title,uid', 'each booking has exactly: uid, space, space_key, start, end, title, held_by');
select is((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule')) k),
  'bookings,from,generated_at,kind,location,spaces,time_zone,to,truncated', 'and the answer has exactly these keys');
select is((select string_agg(e ->> 'name', ', ' order by (e ->> 'key')::int) from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule') -> 'spaces') e
           where e ->> 'name' in ('Gym', 'Court A', 'Court B')),
  'Court A, Court B, Gym', 'the active spaces are listed by name (sort order, then name)');
-- The gate: no contact, no private title, no id, no kind, nothing of another location or organization.
create temp table outs (k text, body text);
grant all on outs to public;
insert into outs select 'schedule', pg_temp.pub(pg_temp.tok('sched_a1'), 'schedule');
insert into outs select 'feed', pg_temp.pub(pg_temp.tok('feed_a1'), 'feed');
insert into outs select 'board', pg_temp.pub(pg_temp.tok('board_a1'), 'board');
insert into outs select 'feed court a', pg_temp.pub(pg_temp.tok('feed_a1'), 'feed', pg_temp.id('court_a'));
select pg_temp.act_as('postgres');
select is((select count(*) from outs where body like '{%'), 4::bigint, 'four answers to look into');
select is((select string_agg(k, ', ') from outs where body ilike '%private%'), null, 'no answer holds a private title');
select is((select string_agg(k, ', ') from outs where body ~* '(Pat Secret|Lee Hidden|Quiz Wolf|Xylo Yurt|Kim Other|Bo Contact)'), null,
  'no answer holds a contact name or note');
select is((select string_agg(k, ', ') from outs where body ~* '(rental|cancel|contact|series|override|person)'), null,
  'no answer holds a kind, a status, a series or a person');
select is((select string_agg(o.k, ', ') from outs o, public.bookings b where o.body like '%' || b.id::text || '%'), null,
  'no answer holds a booking id');
select is((select string_agg(o.k, ', ') from outs o where o.body like '%' || pg_temp.id('gym')::text || '%'
             or o.body like '%' || pg_temp.id('loc_a1')::text || '%' or o.body like '%' || pg_temp.id('org_a')::text || '%'), null,
  'no answer holds a space, location or organization id');
select is((select string_agg(k, ', ') from outs where body ~* '(A2 Hall|B Hall|B1 Pool|A2 Centre)'), null,
  'no answer holds a space or location of another location or organization');
select is((select count(distinct e ->> 'uid') from outs o, jsonb_array_elements(o.body::jsonb -> 'bookings') e
           where o.k in ('schedule', 'feed') and e ->> 'held_by' is null), 2::bigint,
  'the uid of a booking is the same in the schedule and the feed');
select matches((select e ->> 'uid' from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed') -> 'bookings') e limit 1),
  '^[0-9a-f]{64}$', 'a uid is 64 hex characters');
select is((select e ->> 'uid' from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed') -> 'bookings') e where e ->> 'title' = 'Open gym'),
  encode(sha256(convert_to('rec-reports-booking:' || pg_temp.bid('Private Alpha')::text, 'UTF8')), 'hex'), 'the uid is the hash of the booking id (stable)');

-- ADR-0006 holds without a space filter (review fix M2): the courts held by the gym booking are in use, not free.
select pg_temp.act_as('anon');
select is((select string_agg(e ->> 'space' || ': ' || (e ->> 'title') || ' (' || (e ->> 'held_by') || ')', ', ' order by e ->> 'space')
           from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('board_a1'), 'board') -> 'bookings') e where e ->> 'held_by' is not null),
  'Court A: Open gym (Gym), Court B: Open gym (Gym)', 'the board: each court the gym booking holds has its own row, held by Gym');
select is((select string_agg(e ->> 'space', ', ' order by e ->> 'space')
           from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule') -> 'bookings') e where e ->> 'held_by' = 'Gym'),
  'Court A, Court B', 'the schedule link too');
select is((select count(*) from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('board_a1'), 'board') -> 'bookings') e
           where e ->> 'held_by' is not null and e ->> 'start_at' <> to_jsonb((pg_temp.b('Private Alpha')).start_at) #>> '{}'), 0::bigint,
  'a held row has the parent booking''s times');
select is((select e ->> 'uid' from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('board_a1'), 'board') -> 'bookings') e where e ->> 'space' = 'Court B'),
  encode(sha256(convert_to('rec-reports-booking:' || pg_temp.bid('Private Alpha')::text || ':' || pg_temp.id('court_b')::text, 'UTF8')), 'hex'),
  'a held row''s uid is the hash of the booking id and the held space id (no id leaves)');
select is((select (e -> 'space_key') is not null and jsonb_typeof(e -> 'space_key') = 'number'
           from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('board_a1'), 'board') -> 'bookings') e
           where e ->> 'space' = 'Court A' and e ->> 'held_by' is not null),
  true, 'and the held space''s key');
select is((select count(*) from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed') -> 'bookings') e where e ->> 'held_by' is not null),
  0::bigint, 'the whole-location feed lists each booking once (no held rows)');
select is((select count(*) from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed', pg_temp.id('court_a')) -> 'bookings') e
           where e ->> 'held_by' is not null), 0::bigint, 'a per-space feed lists the parent''s booking itself, as before');
select is((select count(*) from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('board_a1'), 'board') -> 'bookings') e where e ->> 'space' = 'Court B'
           and e ->> 'held_by' is null), 0::bigint, 'the cancelled Court B booking still does not show');
select pg_temp.act_as('u_manager_a1');
select pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, false, 14)', pg_temp.id('loc_a1'), 'board'));
select pg_temp.act_as('anon');
select is((select string_agg(distinct e ->> 'title', ', ') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('board_a1'), 'board') -> 'bookings') e
           where e ->> 'held_by' is not null), 'Booked', 'a held row follows the link''s public-name option');
select pg_temp.act_as('u_manager_a1');
select pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, true, 14)', pg_temp.id('loc_a1'), 'board'));
select pg_temp.act_as('postgres');
-- (an archive the booking rules would refuse now; skipped triggers simulate one made before the booking)
set local session_replication_role = replica;
update public.spaces set archived_at = now() where id = pg_temp.id('court_b');
set local session_replication_role = origin;
select pg_temp.act_as('anon');
select is((select string_agg(e ->> 'space', ', ') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('board_a1'), 'board') -> 'bookings') e
           where e ->> 'held_by' is not null), 'Court A', 'an archived held space gets no row');
select pg_temp.act_as('postgres');
set local session_replication_role = replica;
update public.spaces set archived_at = null where id = pg_temp.id('court_b');
set local session_replication_role = origin;
select pg_temp.act_as('u_manager_a1');
select pg_temp.v(pg_temp.bkc('loc_a1', 'gym', 'Private Delta', 40, 41));
select pg_temp.act_as('anon');
select is((select count(*) from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('board_a1'), 'board') -> 'bookings') e where e ->> 'held_by' is not null),
  4::bigint, '(a second gym booking holds both courts too)');
select pg_temp.act_as('u_manager_a1');
select pg_temp.v(format('public.cancel_booking(%L::uuid)', pg_temp.bid('Private Delta')));
select pg_temp.act_as('anon');
select is((select count(*) from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('board_a1'), 'board') -> 'bookings') e where e ->> 'held_by' is not null),
  2::bigint, 'a cancelled parent booking holds nothing on the board');

-- Another location's link shows only that location.
select pg_temp.act_as('anon');
select is((select string_agg(e ->> 'space', ', ') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('sched_a2'), 'schedule') -> 'bookings') e),
  'A2 Hall', 'the A2 link shows only A2''s booking');
select is(pg_temp.pubj(pg_temp.tok('sched_b1'), 'schedule') ->> 'location', 'B1 Pool', 'the B1 link names B1');
select is((select string_agg(e ->> 'space', ', ') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('sched_b1'), 'schedule') -> 'bookings') e),
  'B Hall', 'and shows only B1''s booking');

-- ===========================================================================
-- Wrong, mismatched, rotated and turned-off tokens: the same null
-- ===========================================================================
select is(pg_temp.pub(pg_temp.tok('feed_a1'), 'schedule'), '', 'a feed token does not open the schedule');
select is(pg_temp.pub(pg_temp.tok('sched_a1'), 'board'), '', 'a schedule token does not open the board');
select is(pg_temp.pub(pg_temp.tok('board_a1'), 'feed'), '', 'a board token does not open the feed');
select is(pg_temp.pub(rpad('A', 43, 'b'), 'schedule'), '', 'a made-up token of the right shape gets null');
select is(pg_temp.pub(left(pg_temp.tok('sched_a1'), 42), 'schedule'), '', 'a token one character short gets null');
select is(pg_temp.pub(pg_temp.tok('sched_a1') || 'x', 'schedule'), '', 'a token one character long gets null');
select is(pg_temp.pub(left(pg_temp.tok('sched_a1'), 42) || '=', 'schedule'), '', 'a token with a character outside base64url gets null');
select is(pg_temp.pub(null, 'schedule'), '', 'a null token gets null');
select is(pg_temp.pub(pg_temp.tok('sched_a1'), null), '', 'a null kind gets null');
select is(pg_temp.pub(pg_temp.tok('sched_a1'), 'calendar'), '', 'an unknown kind gets null');
select is(pg_temp.pub(repeat('a', 100000), 'schedule'), '', 'a huge input gets null');

select pg_temp.act_as('u_manager_a1');
insert into toks select 'sched_a1_old', t from toks where k = 'sched_a1';
select pg_temp.issue('sched_a1', 'loc_a1', 'schedule');
select pg_temp.act_as('anon');
select is(pg_temp.pub(pg_temp.tok('sched_a1_old'), 'schedule'), '', 'after a rotate the old token gets null');
select is(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule') ->> 'location', 'A1 Arena', 'and the new one works');
select pg_temp.act_as('u_manager_a1');
select pg_temp.v(format('public.turn_off_public_link(%L::uuid, %L)', pg_temp.id('loc_a1'), 'schedule'));
select pg_temp.act_as('anon');
select is(pg_temp.pub(pg_temp.tok('sched_a1'), 'schedule'), '', 'a turned-off link gets null');
select isnt(pg_temp.pub(pg_temp.tok('feed_a1'), 'feed'), '', 'the other links of the location still work');
select pg_temp.act_as('u_manager_a1');
select pg_temp.issue('sched_a1', 'loc_a1', 'schedule');

-- ===========================================================================
-- Options, windows and bounds
-- ===========================================================================
select pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, false, 14)', pg_temp.id('loc_a1'), 'schedule'));
select pg_temp.act_as('anon');
select is((select string_agg(distinct e ->> 'title', ', ') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule') -> 'bookings') e),
  'Booked', 'public names hidden: everything shows as Booked');
select is((select string_agg(distinct e ->> 'title', ', ') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed') -> 'bookings') e),
  'Booked, Open gym', 'the option is per link (the feed still shows the public name)');
select pg_temp.act_as('u_manager_a1');
select pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, true, 1)', pg_temp.id('loc_a1'), 'schedule'));
select pg_temp.act_as('anon');
select is(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule') ->> 'to',
  to_jsonb((pg_temp.today_a1() + 1)::timestamp at time zone 'America/New_York') #>> '{}', '1 day: the window ends at the start of tomorrow at A1');
select is(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule') ->> 'from',
  to_jsonb(pg_temp.today_a1()::timestamp at time zone 'America/New_York') #>> '{}', 'and starts at the start of today');
select is(jsonb_array_length(pg_temp.pubj(pg_temp.tok('sched_a1'), 'schedule') -> 'bookings'), 0,
  'the bookings 26 hours and more ahead are not in a 1-day window');
select is(pg_temp.pubj(pg_temp.tok('board_a1'), 'board') ->> 'to',
  to_jsonb((pg_temp.today_a1() + 7)::timestamp at time zone 'America/New_York') #>> '{}', 'the board shows today and the next 6 days');
select is(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed') ->> 'from',
  to_jsonb((pg_temp.today_a1() - 7)::timestamp at time zone 'America/New_York') #>> '{}', 'the feed starts 7 days back');
select is(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed') ->> 'to',
  to_jsonb((pg_temp.today_a1() + 90)::timestamp at time zone 'America/New_York') #>> '{}', 'and ends 90 days ahead');
select is(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed') ->> 'truncated', 'false', 'not truncated');

-- Space filter (feeds only): the space's own bookings and those of its parent that hold it.
select is((select string_agg(e ->> 'space', ', ' order by e ->> 'start_at') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed', pg_temp.id('court_a')) -> 'bookings') e),
  'Gym, Court A', 'the Court A feed: the gym booking (it holds Court A) and the Court A booking');
select is((select string_agg(e ->> 'space', ', ' order by e ->> 'start_at') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed', pg_temp.id('court_b')) -> 'bookings') e),
  'Gym', 'the Court B feed: only the gym booking (the Court B booking is cancelled)');
select is(pg_temp.pub(pg_temp.tok('feed_a1'), 'feed', pg_temp.id('hall_a2')), '', 'a space of another location gets null');
select is(pg_temp.pub(pg_temp.tok('feed_a1'), 'feed', pg_temp.id('hall_b1')), '', 'a space of another organization gets null');
select is(pg_temp.pub(pg_temp.tok('feed_a1'), 'feed', pg_temp.id('no_such_space')), '', 'an unknown space gets null');
select is(pg_temp.pub(pg_temp.tok('sched_a1'), 'schedule', pg_temp.id('court_a')), '', 'a space filter on a schedule link gets null');
select is(pg_temp.pub(pg_temp.tok('board_a1'), 'board', pg_temp.id('court_a')), '', 'and on a board link');

-- The module switched off at the location, and an archived location.
select pg_temp.act_as('postgres');
insert into public.location_modules (organization_id, location_id, module_key, enabled)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'facility_schedule', false);
select pg_temp.act_as('anon');
select is(pg_temp.pub(pg_temp.tok('feed_a1'), 'feed'), '', 'facility_schedule off at A1: null');
select pg_temp.act_as('postgres');
update public.location_modules set enabled = true where location_id = pg_temp.id('loc_a1') and module_key = 'facility_schedule';
update public.locations set archived_at = now() where id = pg_temp.id('loc_a2');
select pg_temp.act_as('anon');
select isnt(pg_temp.pub(pg_temp.tok('feed_a1'), 'feed'), '', 'back on: the feed works again');
select is(pg_temp.pub(pg_temp.tok('sched_a2'), 'schedule'), '', 'an archived location: null');
select pg_temp.act_as('postgres');
update public.locations set archived_at = null where id = pg_temp.id('loc_a2');

-- At most 1,000 bookings, then "truncated".
insert into public.bookings (organization_id, location_id, space_id, title, kind, start_at, end_at, created_by_person_id, client_submission_id)
select pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('hall_b1'), 'Private bulk ' || g, 'rental',
       pg_temp.t(48) + make_interval(mins => g), pg_temp.t(48) + make_interval(mins => g + 1), pg_temp.id('p_orgadmin_b'), gen_random_uuid()
from generate_series(1, 1001) g;
select pg_temp.act_as('anon');
select is(jsonb_array_length(pg_temp.pubj(pg_temp.tok('sched_b1'), 'schedule') -> 'bookings'), 1000, 'at most 1,000 bookings come back');
select is(pg_temp.pubj(pg_temp.tok('sched_b1'), 'schedule') ->> 'truncated', 'true', 'and the answer says it was cut');
select is((select (e ->> 'start_at') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('sched_b1'), 'schedule') -> 'bookings') e limit 1),
  to_jsonb((pg_temp.b('Private B meeting')).start_at) #>> '{}', 'the earliest come first');

-- ===========================================================================
-- Who can call what
-- ===========================================================================
select is(pg_temp.try('select count(*) from public.bookings'), '42501', 'anon cannot read bookings');
select is(pg_temp.try('select count(*) from public.facility_public_links'), '42501', 'anon cannot read the links');
select is(pg_temp.try('select count(*) from public.spaces'), '42501', 'anon cannot read spaces');
select matches(pg_temp.v(format('public.booking_contact(%L::uuid)', pg_temp.bid('Private Alpha'))), '^ERR 42501 permission denied',
  'anon cannot call booking_contact');
-- Through EXECUTE (pg_temp.v), so each call is planned and its privilege checked as the current role (a PL/pgSQL simple
-- expression keeps the privilege check of its first call for the rest of the transaction).
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(format('public.public_facility_schedule(%L, %L, null)', pg_temp.tok('feed_a1'), 'feed')),
  '^ERR 42501 permission denied', 'authenticated cannot call public_facility_schedule');
select pg_temp.act_as('service_role');
select matches(pg_temp.v(format('public.public_facility_schedule(%L, %L, null)', pg_temp.tok('feed_a1'), 'feed')),
  '^ERR 42501 permission denied', 'nor can service_role');
select pg_temp.act_as('anon');
select matches(pg_temp.v(format('public.public_facility_schedule(%L, %L, null)', pg_temp.tok('feed_a1'), 'feed')),
  '^[{]', 'twin: anon can');
select pg_temp.act_as('postgres');
select results_eq($$select p.prosecdef, p.provolatile::text, has_function_privilege('anon', p.oid, 'execute'),
                           has_function_privilege('authenticated', p.oid, 'execute'), has_function_privilege('service_role', p.oid, 'execute'),
                           has_function_privilege('public', p.oid, 'execute'), p.proconfig = array['search_path=""']
                    from pg_proc p where p.oid = 'public.public_facility_schedule(text, text, uuid)'::regprocedure$$,
  $$values (true, 'v', true, false, false, false, true)$$,
  'public_facility_schedule: SECURITY DEFINER, VOLATILE (it counts the rate limit), search_path empty, anon only');
select is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname in ('public', 'private') and has_function_privilege('anon', p.oid, 'execute')
             and p.proname !~ '^kiosk_' and p.proname not in ('staff_shift_feed', 'rink_pass_swap')), 1::bigint,
  'it is the only function anon can execute besides the kiosk functions (slice 5e), staff_shift_feed (20261227000100) and rink_pass_swap (20261228000100)');

-- ===========================================================================
-- An imported booking never shows its title (bookings.source = 'imported', 20261224000100)
-- ===========================================================================
insert into public.schedule_import_sources (id, organization_id, location_id, name, provider)
values (md5('rec-reports-test-fixture:import_src_a1')::uuid, pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Town calendar', 'file');
select set_config('rec.import_apply', 'on', true);
insert into public.bookings (id, organization_id, location_id, space_id, title, kind, start_at, end_at, source,
                             import_source_id, import_uid, import_occurrence_start, public_title)
values (md5('rec-reports-test-fixture:imported_a1')::uuid, pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_a'),
        'Hawks v Owls', 'game', pg_temp.t(40), pg_temp.t(41), 'imported',
        md5('rec-reports-test-fixture:import_src_a1')::uuid, 'ext-1', pg_temp.t(40), 'Should not show');
select set_config('rec.import_apply', '', true);
select pg_temp.act_as('anon');
select is((select string_agg(e ->> 'title', ', ') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed') -> 'bookings') e
           where e ->> 'uid' = encode(sha256(convert_to('rec-reports-booking:' || md5('rec-reports-test-fixture:imported_a1')::uuid::text, 'UTF8')), 'hex')),
  'Booked', 'an imported booking shows Booked even with a public name');
select is((select count(*) from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed') -> 'bookings') e
           where e ->> 'title' in ('Hawks v Owls', 'Should not show')), 0::bigint, 'neither its title nor its public name is shown');
select is((select string_agg(e ->> 'title', ', ') from jsonb_array_elements(pg_temp.pubj(pg_temp.tok('feed_a1'), 'feed') -> 'bookings') e
           where e ->> 'uid' = encode(sha256(convert_to('rec-reports-booking:' || pg_temp.bid('Private Alpha')::text, 'UTF8')), 'hex')),
  'Open gym', 'twin: a native booking shows its public name');
select pg_temp.act_as('postgres');
select set_config('rec.import_apply', 'on', true);
delete from public.bookings where id = md5('rec-reports-test-fixture:imported_a1')::uuid;
select set_config('rec.import_apply', '', true);
delete from public.schedule_import_sources where id = md5('rec-reports-test-fixture:import_src_a1')::uuid;

-- ===========================================================================
-- Rate limit per token: 1,200 answers a minute (a backstop behind the app's cache), then PT429
-- ===========================================================================
select pg_temp.reset_limits();
select pg_temp.act_as('anon');
select is((select count(*) from generate_series(1, 1200) g where pg_temp.pubj(pg_temp.tok('board_a1'), 'board') is not null), 1200::bigint,
  '1,200 answers in a minute for one token are allowed');
select matches(pg_temp.pub(pg_temp.tok('board_a1'), 'board'), '^ERR PT429 slow down', 'the 1,201st is refused with PT429');
select is((select count(*) from generate_series(1, 50) g
           where pg_temp.pub(pg_temp.tok('feed_a1'), 'feed', gen_random_uuid()) = ''), 50::bigint,
  'made-up space ids on a feed get the same null');
select matches(pg_temp.pub(pg_temp.tok('feed_a1'), 'feed'), '^[{]', 'another token of the same location is not affected');
select is(pg_temp.pub(rpad('Z', 43, 'q'), 'board'), '', 'an unknown token still gets the same null (it is never counted)');
select pg_temp.act_as('postgres');
select is((select count(*) from private.rate_limit_counters where bucket = 'public_link'), 2::bigint,
  'only the two known tokens have a counter (unknown tokens write nothing)');
select is((select c.hits from private.rate_limit_counters c where c.bucket = 'public_link'
           and c.key_hash = extensions.hmac(convert_to('public_link', 'UTF8') || '\x00'::bytea
                                            || convert_to(encode(sha256(convert_to(pg_temp.tok('feed_a1'), 'UTF8')), 'hex'), 'UTF8'),
                                            (select r.secret from private.rate_limit_secret r), 'sha256')), 1,
  'and the made-up space ids cost the feed''s budget nothing (only its one real answer counted)');
select pg_temp.act_as('u_manager_a1');
select pg_temp.issue('board_a1', 'loc_a1', 'board');
select pg_temp.act_as('anon');
select matches(pg_temp.pub(pg_temp.tok('board_a1'), 'board'), '^[{]', 'a rotated token starts afresh');
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events e where e.type not like 'booking.%'), 0::bigint, 'reading wrote no event');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
