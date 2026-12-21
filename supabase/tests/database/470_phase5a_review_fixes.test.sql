-- Phase 5a review fixes (20261211000200): M1 a space with future bookings is not archived and a booking on an archived
-- space does not change; M2 a workflow-rule task on booking.confirmed follows the booking as it is now (cancel-before-rule
-- and reschedule-before-rule); L1 contacts only through booking_contact (column revoke, allow and deny); L2 closures
-- against setup and cleanup, opening hours against the booked time only, update_booking re-checks buffer-only changes;
-- L3 the lock order of update_booking; L4 clock-change dates left out of a weekly booking and listed; L5 1,000 booked
-- occurrences per person per hour.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(95);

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

-- ---------------------------------------------------------------------------
-- Helpers of this file only
-- ---------------------------------------------------------------------------
-- vd: 'ok', or 'SQLSTATE | message | detail' of the error a statement raised.
create function pg_temp.vd(p_sql text) returns text language plpgsql as $f$
declare s text; m text; d text;
begin
  execute p_sql;
  return 'ok';
exception when others then
  get stacked diagnostics s = returned_sqlstate, m = message_text, d = pg_exception_detail;
  return s || ' | ' || m || ' | ' || coalesce(d, '');
end $f$;
grant execute on function pg_temp.vd(text) to public;
-- use_volume: count p_n booked occurrences against p_who's booking_volume (as the owner, with their token).
create function pg_temp.use_volume(p_who text, p_n integer) returns void language plpgsql as $f$
begin
  perform set_config('request.jwt.claims', jsonb_build_object('sub', pg_temp.id(p_who), 'role', 'authenticated')::text, true);
  perform private.enforce_write_volume('booking_volume', p_n);
  perform set_config('request.jwt.claims', '', true);
end $f$;
-- sr: the SQL of a create_booking_series call (row as text) at A1.
create function pg_temp.sr(p_space text, p_title text, p_day integer, p_time time, p_minutes integer, p_from date, p_to date,
                           p_csid uuid, p_setup integer default 0, p_skip boolean default false)
returns text language sql stable as $f$
  select format($q$(select row(s.*)::text from public.create_booking_series(%L::uuid, %L::uuid, %L, 'practice', array[%s], %L::time, %s,
                %L::date, %L::date, %L::uuid, p_setup_minutes => %s, p_skip_conflicts => %L::boolean) s)$q$,
                pg_temp.id('loc_a1'), pg_temp.id(p_space), p_title, p_day, p_time, p_minutes, p_from, p_to, p_csid, p_setup, p_skip)
$f$;
grant execute on function pg_temp.sr(text, text, integer, time, integer, date, date, uuid, integer, boolean) to public;
-- upds: the SQL of an update_booking call with setup and cleanup.
create function pg_temp.upds(p_title text, p_space text, p_from numeric, p_to numeric, p_setup integer, p_cleanup integer)
returns text language sql stable as $f$
  select format('public.update_booking(%L::uuid, %L::uuid, %L, %L::timestamptz, %L::timestamptz, %s, %s, null, null, false)',
                pg_temp.bid(p_title), pg_temp.id(p_space), p_title, pg_temp.t(p_from), pg_temp.t(p_to), p_setup, p_cleanup)
$f$;
grant execute on function pg_temp.upds(text, text, numeric, numeric, integer, integer) to public;

-- A room without a parent, for the archived-space case.
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('side_room'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'Side room'
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'room';

-- ===========================================================================
-- M1: a space with future bookings is not archived; a booking on an archived space does not change
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bk('court_a', 'M1 court', 20, 21)), '^[0-9a-f-]{36}$', 'Court A is booked');
select matches(pg_temp.v(pg_temp.bk('gym', 'M1 gym', 30, 31)), '^[0-9a-f-]{36}$', 'the whole Gym is booked later (it holds Court A and Court B)');
select matches(pg_temp.v(pg_temp.bk('side_room', 'M1 legacy', 20, 21)), '^[0-9a-f-]{36}$', 'the side room is booked');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.vd(format('update public.spaces set archived_at = now() where id = %L', pg_temp.id('court_a'))),
  '23514 | Court A has future bookings. Cancel or move its future bookings first. | space_has_bookings',
  'archiving Court A (its own future booking) is refused: 23514, DETAIL space_has_bookings, plain words');
select is(pg_temp.vd(format('update public.spaces set archived_at = now() where id = %L', pg_temp.id('court_b'))),
  '23514 | Court B has future bookings. Cancel or move its future bookings first. | space_has_bookings',
  'archiving Court B is refused too: the booked Gym holds it');
select is(pg_temp.vd(format('update public.spaces set archived_at = now() where id = %L', pg_temp.id('gym'))),
  '23514 | Gym has future bookings. Cancel or move its future bookings first. | space_has_bookings',
  'and so is archiving the Gym itself');
select is(pg_temp.ocnt('spaces', format('id in (%L, %L, %L) and archived_at is null', pg_temp.id('court_a'), pg_temp.id('court_b'), pg_temp.id('gym'))),
  3::bigint, 'none of them was archived');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.cancel_booking(%L)', pg_temp.bid('M1 court'))), '', 'Court A''s own booking is cancelled');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.vd(format('update public.spaces set archived_at = now() where id = %L', pg_temp.id('court_a'))),
  '23514 | Court A has future bookings. Cancel or move its future bookings first. | space_has_bookings',
  'Court A is still refused: the Gym booking holds it');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.cancel_booking(%L)', pg_temp.bid('M1 gym'))), '', 'the Gym booking is cancelled too');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.vd(format('update public.spaces set archived_at = now() where id = %L', pg_temp.id('court_a'))), 'ok',
  'twin: with only cancelled bookings, Court A is archived ...');
select is(pg_temp.vd(format('update public.spaces set archived_at = null where id = %L', pg_temp.id('court_a'))), 'ok', '... and restored');
-- A space archived before this migration (the trigger is off for that one update) with a future booking.
select pg_temp.act_as('postgres');
alter table public.spaces disable trigger spaces_booking_archive;
update public.spaces set archived_at = now() where id = pg_temp.id('side_room');
alter table public.spaces enable trigger spaces_booking_archive;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.upd('M1 legacy', 'side_room', 'M1 legacy renamed', 20, 21)),
  'ERR 22023 the space of this booking is archived: cancel the booking, or restore the space first',
  'update_booking refuses a booking whose space is archived (22023, plain words)');
select is(pg_temp.v(pg_temp.upd('M1 legacy', 'court_b', 'M1 legacy', 22, 23)),
  'ERR 22023 the space of this booking is archived: cancel the booking, or restore the space first',
  'also when it would move to another space');
select is(pg_temp.ocnt('bookings', $$title = 'M1 legacy' and status = 'confirmed'$$), 1::bigint, 'the booking is unchanged');
select is(pg_temp.v(format('public.cancel_booking(%L)', pg_temp.bid('M1 legacy'))), '', 'twin: it can still be cancelled');

-- ===========================================================================
-- M2: a workflow-rule task on booking.confirmed follows the booking as it is now
-- ===========================================================================
select pg_temp.act_as('postgres');
insert into public.task_templates (id, organization_id, location_id, title, default_priority, due_offset_minutes, assign_to) values
  (pg_temp.id('tpl_m2'), pg_temp.id('org_a'), null, 'Set up the room', 'normal', 30, 'none');
insert into public.workflow_rules (id, organization_id, location_id, name, event_type, condition, task_template_id) values
  (pg_temp.id('rule_m2'),  pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Booking set up', 'booking.confirmed', '{}', pg_temp.id('tpl_m2')),
  (pg_temp.id('rule_m2s'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Shift set up',   'shift.uncovered',   '{}', pg_temp.id('tpl_m2'));
update public.workflow_rules set enabled = true where id in (pg_temp.id('rule_m2'), pg_temp.id('rule_m2s'));

select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bk('court_a', 'M2 cancel', 50, 51)), '^[0-9a-f-]{36}$', 'a booking whose rule has not run yet');
select is(pg_temp.v(format('public.cancel_booking(%L)', pg_temp.bid('M2 cancel'))), '', 'is cancelled first');
select matches(pg_temp.v(pg_temp.bk('court_a', 'M2 move', 52, 53)), '^[0-9a-f-]{36}$', 'another booking whose rule has not run yet');
select is(pg_temp.v(pg_temp.upd('M2 move', 'court_b', 'M2 move', 60, 61)), '', 'is moved first (to Court B, 8 hours later)');
select matches(pg_temp.v(pg_temp.bk('court_a', 'M2 plain', 54, 55)), '^[0-9a-f-]{36}$', 'and a third stays as booked');

-- Test-only grant (rolled back with the test): since 20261221000100 service_role has no table privilege (580), but the
-- assertions below read rows while acting as the worker. Every function service_role can run is
-- SECURITY DEFINER (580), so this grant cannot make a worker call pass that would fail for real.
select pg_temp.act_as('postgres');
grant select on public.tasks to service_role;
select pg_temp.act_as('service_role');
select is(public.create_task_from_event((pg_temp.b('M2 cancel')).confirmed_event_id, pg_temp.id('rule_m2')), null,
  'cancel before the rule: create_task_from_event makes nothing (null)');
select isnt(public.create_task_from_event((pg_temp.b('M2 move')).confirmed_event_id, pg_temp.id('rule_m2')), null,
  'reschedule before the rule: it makes the task');
select isnt(public.create_task_from_event((pg_temp.b('M2 plain')).confirmed_event_id, pg_temp.id('rule_m2')), null,
  'twin: an untouched booking gets its task');
select is(public.create_task_from_event((pg_temp.b('M2 plain')).confirmed_event_id, pg_temp.id('rule_m2')),
  (select t.id from public.tasks t where t.source_event_id = (pg_temp.b('M2 plain')).confirmed_event_id),
  'a retry returns the same task');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('tasks', format('source_event_id = %L', (pg_temp.b('M2 cancel')).confirmed_event_id)), 0::bigint,
  'no task exists for the cancelled booking');
select is(pg_temp.ocnt('tasks', format('source_event_id = %L and source_rule_id = %L and due_at = %L and space_id = %L',
                                       (pg_temp.b('M2 move')).confirmed_event_id, pg_temp.id('rule_m2'), pg_temp.t(60.5), pg_temp.id('court_b'))),
  1::bigint, 'the moved booking''s task is due 30 minutes after its new start, at its new space (not the event''s old time and space)');
select is(pg_temp.ocnt('outbox_events', format($$id = %L and (payload ->> 'anchor_at')::timestamptz = %L$$,
                                               (pg_temp.b('M2 move')).confirmed_event_id, pg_temp.t(52))),
  1::bigint, '(the event itself still carries the old start)');
select is(pg_temp.ocnt('tasks', format('source_event_id = %L and due_at = %L and space_id = %L',
                                       (pg_temp.b('M2 plain')).confirmed_event_id, pg_temp.t(54.5), pg_temp.id('court_a'))),
  1::bigint, 'the untouched booking''s task is due 30 minutes after its start, at its space');
-- A booking.confirmed event that is not the booking's recorded confirmation makes nothing.
insert into ids values ('ev_stale', private.emit_event(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'booking.confirmed', 'bookings',
                                                        pg_temp.bid('M2 plain'), '{}'));
-- Other event types behave as before: anchor and space from the payload.
insert into ids values ('ev_shift', private.emit_event(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'shift.uncovered', 'shifts', gen_random_uuid(),
                                                        jsonb_build_object('anchor_at', '2030-01-01T10:00:00Z', 'space_id', pg_temp.id('space_a1')::text)));
select pg_temp.act_as('service_role');
select is(public.create_task_from_event(pg_temp.gid('ev_stale'), pg_temp.id('rule_m2')), null,
  'a booking.confirmed event the booking did not record as its confirmation makes nothing');
select isnt(public.create_task_from_event(pg_temp.gid('ev_shift'), pg_temp.id('rule_m2s')), null, 'a shift.uncovered rule still makes its task');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('tasks', format('source_event_id = %L and due_at = %L and space_id = %L', pg_temp.gid('ev_shift'),
                                       '2030-01-01T10:30:00Z'::timestamptz, pg_temp.id('space_a1'))),
  1::bigint, 'due 30 minutes after the payload''s anchor_at, at the payload''s space (unchanged behaviour)');

-- ===========================================================================
-- L1: contacts only through booking_contact (facility_schedule edit)
-- ===========================================================================
select ok(not has_column_privilege('authenticated', 'public.bookings', 'contact_name', 'select')
          and not has_column_privilege('authenticated', 'public.bookings', 'contact_note', 'select'),
  'authenticated cannot select bookings.contact_name or bookings.contact_note');
select ok(not has_column_privilege('authenticated', 'public.booking_series', 'contact_name', 'select')
          and not has_column_privilege('authenticated', 'public.booking_series', 'contact_note', 'select'),
  'nor booking_series.contact_name or booking_series.contact_note');
select is((select string_agg(a.attname, ', ' order by a.attname) from pg_attribute a
           where a.attrelid = 'public.bookings'::regclass and a.attnum > 0 and not a.attisdropped
             and not has_column_privilege('authenticated', 'public.bookings', a.attname, 'select')),
  'contact_name, contact_note', 'every other bookings column stays readable');
select is((select string_agg(a.attname, ', ' order by a.attname) from pg_attribute a
           where a.attrelid = 'public.booking_series'::regclass and a.attnum > 0 and not a.attisdropped
             and not has_column_privilege('authenticated', 'public.booking_series', a.attname, 'select')),
  'contact_name, contact_note', 'every other booking_series column stays readable (skipped_dst_dates included)');
select ok(not has_table_privilege('service_role', 'public.bookings', 'select') and not has_any_column_privilege('service_role', 'public.bookings', 'select'),
  'service_role still reads no column of bookings');

select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bkc('loc_a1', 'court_a', 'L1 contact', 80, 81, gen_random_uuid(), 'Pat Lee', 'Call first')), '^[0-9a-f-]{36}$',
  'a booking with a contact');
select is(pg_temp.v(format('(select row(c.*)::text from public.booking_contact(%L) c)', pg_temp.bid('L1 contact'))), '("Pat Lee","Call first")',
  'booking_contact: a facility_schedule editor (manager A1) reads the contact');
select is(pg_temp.try('select contact_name from public.bookings'), '42501', 'but even an editor cannot select the column directly');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v(format('(select row(c.*)::text from public.booking_contact(%L) c)', pg_temp.bid('L1 contact'))), '("Pat Lee","Call first")',
  'booking_contact: the location admin reads it');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('bookings', $$title = 'L1 contact'$$), 1::bigint, 'staff A1 (view) still sees the booking');
select is(pg_temp.try('select contact_name from public.bookings'), '42501', 'staff A1 cannot select bookings.contact_name');
select is(pg_temp.try('select contact_note from public.bookings'), '42501', 'nor bookings.contact_note');
select is(pg_temp.try('select * from public.bookings'), '42501', 'nor select * from bookings');
select is(pg_temp.try('select contact_name, contact_note from public.booking_series'), '42501', 'nor the contact of a series');
select is(pg_temp.try('select id, title, start_at, status from public.bookings'), 'ok', 'twin: the other columns read fine');
select is(pg_temp.v(format('(select count(*) from public.booking_contact(%L))', pg_temp.bid('L1 contact'))), 'ERR 42501 not allowed',
  'booking_contact refuses staff with view only (42501)');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v(format('(select count(*) from public.booking_contact(%L))', pg_temp.bid('L1 contact'))), 'ERR 42501 not allowed',
  'and staff of another location');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(format('(select count(*) from public.booking_contact(%L))', pg_temp.bid('L1 contact'))), 'ERR 42501 not allowed',
  'and the admin of another organization');
select is(pg_temp.v(format('(select count(*) from public.booking_contact(%L))', pg_temp.id('no_such_booking'))), 'ERR 42501 not allowed',
  'and an unknown booking');
select pg_temp.act_as('anon');
select is(pg_temp.v(format('(select count(*) from public.booking_contact(%L))', pg_temp.bid('L1 contact'))),
  'ERR 42501 permission denied for function booking_contact', 'anon cannot call it');

-- ===========================================================================
-- L2: closures against setup and cleanup; opening hours against the booked time only
-- ===========================================================================
select pg_temp.act_as('postgres');
insert into public.space_closures (id, organization_id, location_id, space_id, starts_at, ends_at) values
  (pg_temp.id('closure_l2'),  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('gym'), pg_temp.t(100), pg_temp.t(101)),
  (pg_temp.id('closure_l2b'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('gym'), pg_temp.t(120), pg_temp.t(121)),
  (pg_temp.id('closure_l2c'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('gym'),
   pg_temp.lt(pg_temp.mon() + 21, '06:00'), pg_temp.lt(pg_temp.mon() + 21, '07:00'));
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.vd('select ' || pg_temp.bk('gym', 'L2 setup', 101.5, 102.5, 60, 0)),
  '23514 | Gym is closed during the setup or cleanup time | closed', 'setup time inside a closure is refused (23514, DETAIL closed)');
select is(pg_temp.v(pg_temp.bk('gym', 'L2 cleanup', 98, 99, 0, 90)), 'ERR 23514 Gym is closed during the setup or cleanup time',
  'and so is cleanup time inside a closure');
select is(pg_temp.v(pg_temp.bk('court_a', 'L2 child', 98, 99, 0, 90)), 'ERR 23514 Court A is closed during the setup or cleanup time',
  'a closure of the parent covers the setup and cleanup of a child''s booking too');
select is(pg_temp.v(pg_temp.bk('gym', 'L2 inside', 100, 101)), 'ERR 23514 Gym is closed at that time', 'the booked time inside a closure keeps its message');
select matches(pg_temp.v(pg_temp.bk('gym', 'L2 setup ok', 101.5, 102.5, 30, 0)), '^[0-9a-f-]{36}$',
  'twin: setup that ends where the closure ends is fine');
select is(pg_temp.v(pg_temp.upds('L2 setup ok', 'gym', 101.5, 102.5, 120, 0)), 'ERR 23514 Gym is closed during the setup or cleanup time',
  'update_booking checks a buffer-only change against closures');
select is(pg_temp.v(pg_temp.upds('L2 setup ok', 'gym', 101.5, 102.5, 0, 15)), '', 'twin: a buffer-only change clear of the closure saves');
select is(pg_temp.ocnt('bookings', $$title = 'L2 setup ok' and setup_minutes = 0 and cleanup_minutes = 15 and not hours_override$$), 1::bigint,
  'with the new buffers');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(pg_temp.bk('gym', 'L2 override', 98, 99, 0, 90, 'practice', true)), '^[0-9a-f-]{36}$',
  'a facility schedule admin can override a closure in the cleanup time');
select is((pg_temp.b('L2 override')).hours_override, true, 'recorded as hours_override');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bkt('space_a1', 'L2 early pool', pg_temp.lt(pg_temp.mon() + 14, '06:00'), pg_temp.lt(pg_temp.mon() + 14, '07:00'), 60, 0)),
  '^[0-9a-f-]{36}$', 'opening hours ignore setup: the pool opens at 06:00 and setup starts at 05:00');
select matches(pg_temp.v(pg_temp.bkt('space_a1', 'L2 late pool', pg_temp.lt(pg_temp.mon() + 14, '21:00'), pg_temp.lt(pg_temp.mon() + 14, '22:00'), 0, 60)),
  '^[0-9a-f-]{36}$', 'and cleanup: it closes at 22:00 and cleanup ends at 23:00');
select is(pg_temp.v(pg_temp.bkt('space_a1', 'L2 too early', pg_temp.lt(pg_temp.mon() + 14, '05:00'), pg_temp.lt(pg_temp.mon() + 14, '05:30'))),
  'ERR 23514 that time is outside the opening hours of A1 Main Pool', 'twin: the booked time itself is still held to the hours');
select is((select coalesce(string_agg(f.space_name, ', ' order by f.space_name), '')
           from public.find_free_spaces(pg_temp.id('loc_a1'), pg_temp.t(123), pg_temp.t(124), 180, 0) f
           where f.space_name in ('Gym', 'Court A', 'Court B')), '',
  'find_free_spaces leaves out spaces closed during the setup');
select is((select coalesce(string_agg(f.space_name, ', ' order by f.space_name), '')
           from public.find_free_spaces(pg_temp.id('loc_a1'), pg_temp.t(117), pg_temp.t(118), 0, 180) f
           where f.space_name in ('Gym', 'Court A', 'Court B')), '',
  'or the cleanup');
select is((select coalesce(string_agg(f.space_name, ', ' order by f.space_name), '')
           from public.find_free_spaces(pg_temp.id('loc_a1'), pg_temp.t(123), pg_temp.t(124), 0, 0) f
           where f.space_name in ('Gym', 'Court A', 'Court B')), 'Court A, Court B, Gym',
  'twin: without the buffers they are free');
select is(pg_temp.v(pg_temp.sr('gym', 'L2 series', 1, '07:00', 60, pg_temp.mon() + 14, pg_temp.mon() + 28, gen_random_uuid(), 30)),
  format('(,0,{},{%s},{})', pg_temp.mon() + 21),
  'a weekly booking whose setup falls in a closure on one date lists it as closed, and (all or nothing) writes nothing');

-- ===========================================================================
-- L3: update_booking takes both space locks in uuid order
-- ===========================================================================
select ok(pg_get_functiondef('public.update_booking(uuid, uuid, text, timestamptz, timestamptz, integer, integer, text, text, boolean)'::regprocedure)
          ~ 'unnest\(array\[v_old\.space_id, v_b\.space_id\]\) x order by x',
  'update_booking locks the old and the new space in uuid order before rewriting the holds');
select matches(pg_temp.v(pg_temp.bk('court_a', 'L3 move', 140, 141)), '^[0-9a-f-]{36}$', 'a booking of Court A');
select is(pg_temp.v(pg_temp.upd('L3 move', 'court_b', 'L3 move', 140, 141)), '', 'moves to Court B');
select is(pg_temp.ocnt('booking_space_holds', format('booking_id = %L and active', pg_temp.bid('L3 move'))) * 10
          + pg_temp.ocnt('booking_space_holds', format('booking_id = %L and active and space_id = %L', pg_temp.bid('L3 move'), pg_temp.id('court_b'))),
  11::bigint, 'and holds Court B only');
select is(pg_temp.v(pg_temp.upd('L3 move', 'court_a', 'L3 move', 140, 141)), '', 'and back');

-- ===========================================================================
-- L4: clock-change dates are left out of a weekly booking and listed
-- ===========================================================================
select pg_temp.act_as('postgres');
select is(private.local_time_status('2027-03-14 02:30', 'America/New_York'), 'missing', 'local_time_status: 02:30 on the spring-forward day does not exist');
select is(private.local_time_status('2027-11-07 01:30', 'America/New_York'), 'ambiguous', '01:30 on the fall-back day happens twice');
select is(private.local_time_status('2027-03-14 03:30', 'America/New_York'), 'ok', 'twin: 03:30 on the spring-forward day is fine');
select is(private.local_time_status('2027-11-07 02:30', 'America/New_York'), 'ok', 'twin: 02:30 on the fall-back day is fine');
select is(private.local_time_status('2027-03-14 02:30', 'UTC'), 'ok', 'twin: a zone without clock changes');
select pg_temp.act_as('postgres');
create temp table dsts (k text primary key, d date);
grant all on dsts to public;
insert into dsts
select 'spring', min(d)::date from generate_series(pg_temp.today_a1() + 8, pg_temp.today_a1() + 400, interval '1 day') d
where extract(isodow from d) = 7 and private.local_time_status(d::date + time '02:30', 'America/New_York') = 'missing';
insert into dsts
select 'fall', min(d)::date from generate_series(pg_temp.today_a1() + 8, pg_temp.today_a1() + 400, interval '1 day') d
where extract(isodow from d) = 7 and private.local_time_status(d::date + time '01:30', 'America/New_York') = 'ambiguous';
create function pg_temp.dd(p_k text) returns date language sql stable as $f$ select d from dsts where k = p_k $f$;
grant execute on function pg_temp.dd(text) to public;
select pg_temp.reset_limits();
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.sr('gym', 'L4 spring', 7, '02:30', 60, pg_temp.dd('spring') - 7, pg_temp.dd('spring') + 7, pg_temp.id('csid_l4'))),
  format('^\([0-9a-f-]{36},2,\{\},\{\},\{%s\}\)$', pg_temp.dd('spring')),
  'Sundays at 02:30 around the spring change: written (all or nothing is not blocked), 2 bookings, the change date in dst_dates');
select is(pg_temp.ocnt('bookings', format($$title = 'L4 spring' and (start_at at time zone 'America/New_York')::date = %L$$, pg_temp.dd('spring'))),
  0::bigint, 'nothing is booked on the change date');
select is(pg_temp.ocnt('bookings', $$title = 'L4 spring' and (start_at at time zone 'America/New_York')::time = '02:30'$$), 2::bigint,
  'the other two start at 02:30 local');
select is(pg_temp.ocnt('booking_series', format($$title = 'L4 spring' and skipped_dst_dates = '{%s}' and booking_count = 2$$, pg_temp.dd('spring'))),
  1::bigint, 'the series keeps the date in skipped_dst_dates');
select is(pg_temp.v(pg_temp.sr('gym', 'L4 spring', 7, '02:30', 60, pg_temp.dd('spring') - 7, pg_temp.dd('spring') + 7, pg_temp.id('csid_l4'))),
  pg_temp.v(format($$(select row(s.id, s.booking_count, s.skipped_clash_dates, s.skipped_closed_dates, s.skipped_dst_dates)::text
                     from public.booking_series s where s.title = 'L4 spring')$$)),
  'a retry with the same submission id returns the same answer, dst_dates included');
select matches(pg_temp.v(pg_temp.sr('court_b', 'L4 fall', 7, '01:30', 30, pg_temp.dd('fall') - 7, pg_temp.dd('fall') + 7, gen_random_uuid(), 0, true)),
  format('^\([0-9a-f-]{36},2,\{\},\{\},\{%s\}\)$', pg_temp.dd('fall')),
  'Sundays at 01:30 around the fall change: the repeated hour is left out and listed');
select matches(pg_temp.v(pg_temp.sr('court_a', 'L4 normal', 7, '03:30', 60, pg_temp.dd('spring') - 7, pg_temp.dd('spring') + 7, gen_random_uuid())),
  '^\([0-9a-f-]{36},3,\{\},\{\},\{\}\)$', 'twin: 03:30 exists on every date, all 3 are booked');

-- ===========================================================================
-- L5: at most 1,000 booked occurrences per person per hour
-- ===========================================================================
select pg_temp.act_as('postgres');
select results_eq($$select max_hits, window_seconds from private.write_limits() where action = 'booking_volume'$$, $$values (1000, 3600)$$,
  'booking_volume: 1,000 per hour');
select pg_temp.reset_limits();
select pg_temp.use_volume('u_manager_a1', 999);
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bk('court_a', 'L5 last', 150, 151)), '^[0-9a-f-]{36}$', 'the 1,000th booking in the hour is written');
select is(pg_temp.v(pg_temp.bk('court_a', 'L5 over', 152, 153)), 'ERR PT429 slow down', 'the 1,001st is refused (PT429)');
select is(pg_temp.ocnt('bookings', $$title = 'L5 over'$$), 0::bigint, 'and not written');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(pg_temp.bk('court_a', 'L5 someone else', 152, 153)), '^[0-9a-f-]{36}$', 'twin: the limit is per person');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.use_volume('u_manager_a1', 998);
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.sr('court_a', 'L5 series', 3, '12:00', 60, pg_temp.mon() + 30, pg_temp.mon() + 44, gen_random_uuid())),
  'ERR PT429 slow down', 'a series counts each booking: 3 more than 998 is refused (PT429)');
select is(pg_temp.ocnt('bookings', $$title = 'L5 series'$$) + pg_temp.ocnt('booking_series', $$title = 'L5 series'$$), 0::bigint,
  'and nothing of it is written');
select matches(pg_temp.v(pg_temp.sr('court_a', 'L5 series', 3, '12:00', 60, pg_temp.mon() + 30, pg_temp.mon() + 37, gen_random_uuid())),
  '^\([0-9a-f-]{36},2,\{\},\{\},\{\}\)$', 'twin: 2 more fit exactly');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.sr('court_b', 'L5 year', 4, '12:00', 60, pg_temp.mon() + 10, pg_temp.mon() + 367, gen_random_uuid())),
  '^\([0-9a-f-]{36},52,\{\},\{\},\{\}\)$', 'a 52-week weekly booking fits well inside the limit');

select * from finish();
rollback;
