-- Phase 8 (20261225000100): public links and public titles. issue_public_link / turn_off_public_link /
-- set_public_link_options (facility_schedule admin only; aal2 for the admin tier; only the token's SHA-256 is stored; a
-- rotate replaces it; off forgets it), RLS and grants on facility_public_links (admins read it without token_hash; no direct
-- writes; anon and service_role hold nothing; the hash is redacted in the audit log), set_booking_public_title and
-- set_booking_series_public_title (facility_schedule edit; 80 characters; no card number; update_booking leaves it alone),
-- and the write limits they count against (facility_config, booking_edit). Every deny has an allowed twin.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(84);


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
-- issue_public_link: who may turn a link on
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.issue('sched_a1', 'loc_a1', 'schedule'), '^[A-Za-z0-9_-]{43}$',
  'a facility_schedule admin (manager A1) turns the schedule link on and gets a 43-character token');
select pg_temp.act_as('postgres');
select is((pg_temp.link('loc_a1', 'schedule')).turned_on, true, 'the link is on');
select is((pg_temp.link('loc_a1', 'schedule')).token_hash, sha256(convert_to(pg_temp.tok('sched_a1'), 'UTF8')),
  'only the SHA-256 of the token is stored');
select is((select count(*) from public.facility_public_links l where encode(l.token_hash, 'escape') like '%' || pg_temp.tok('sched_a1') || '%'),
  0::bigint, 'the token itself is not stored');
select is((pg_temp.link('loc_a1', 'schedule')).issued_by_person_id, pg_temp.id('p_manager_a1'), 'issued_by_person_id is the caller');
select is((select count(*) from public.outbox_events), 0::bigint, 'turning a link on writes no event');

select pg_temp.act_as('u_staff_a1');
select is(pg_temp.issue('x', 'loc_a1', 'feed'), 'ERR 42501 not allowed', 'staff (facility_schedule view) cannot turn a link on');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.issue('x', 'loc_a1', 'feed'), 'ERR 42501 not allowed', 'staff of A2 cannot turn on a link of A1');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.issue('x', 'loc_a2', 'feed'), 'ERR 42501 not allowed', 'manager A1 cannot turn on a link of A2');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.issue('x', 'loc_a1', 'feed'), 'ERR 42501 not allowed', 'another organization''s admin cannot turn on a link of A1');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.issue('x', 'loc_a1', 'feed'), 'ERR 42501 not allowed', 'an organization admin at aal1 cannot (admin tier needs aal2)');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.issue('feed_a1', 'loc_a1', 'feed'), '^[A-Za-z0-9_-]{43}$', 'twin: the organization admin at aal2 can');
select is(pg_temp.issue('x', 'loc_a1', 'calendar'), 'ERR 22023 choose a kind of public link', 'an unknown kind of link is refused');
select is(pg_temp.issue('x', 'loc_a1', null), 'ERR 22023 choose a kind of public link', 'a null kind is refused');
select is(pg_temp.v(format('public.issue_public_link(%L::uuid, %L)', pg_temp.id('no_such_location'), 'feed')), 'ERR 42501 not allowed',
  'an unknown location is refused like a foreign one');
select pg_temp.act_as('anon');
select matches(pg_temp.issue('x', 'loc_a1', 'feed'), '^ERR 42501 permission denied', 'anon cannot call issue_public_link');
select pg_temp.act_as('service_role');
select is(pg_temp.issue('x', 'loc_a1', 'feed'), 'ERR 42501 not signed in', 'the server key without a user: not signed in');
select pg_temp.act_as('postgres');
update public.locations set archived_at = now() where id = pg_temp.id('loc_a2');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.issue('x', 'loc_a2', 'feed'), 'ERR 22023 this location is archived', 'an archived location gets no link');
select pg_temp.act_as('postgres');
update public.locations set archived_at = null where id = pg_temp.id('loc_a2');

-- ===========================================================================
-- Rotate and turn off
-- ===========================================================================
insert into toks select 'sched_a1_old', t from toks where k = 'sched_a1';
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.issue('sched_a1', 'loc_a1', 'schedule'), '^[A-Za-z0-9_-]{43}$', 'turning it on again makes a new token (rotate)');
select isnt(pg_temp.tok('sched_a1'), pg_temp.tok('sched_a1_old'), 'the new token differs from the old one');
select pg_temp.act_as('postgres');
select is((select count(*) from public.facility_public_links l where l.token_hash = sha256(convert_to(pg_temp.tok('sched_a1_old'), 'UTF8'))),
  0::bigint, 'the old token''s hash is gone');
select is((select count(*) from public.facility_public_links l where l.location_id = pg_temp.id('loc_a1') and l.kind = 'schedule'),
  1::bigint, 'still one row per location and kind');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format('public.turn_off_public_link(%L::uuid, %L)', pg_temp.id('loc_a1'), 'schedule')), 'ERR 42501 not allowed',
  'staff cannot turn a link off');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.turn_off_public_link(%L::uuid, %L)', pg_temp.id('loc_a1'), 'schedule')), '', 'manager A1 turns it off');
select pg_temp.act_as('postgres');
select results_eq($$select l.turned_on, l.token_hash is null, l.turned_off_at is not null from public.facility_public_links l
                    where l.location_id = pg_temp.id('loc_a1') and l.kind = 'schedule'$$,
  $$values (false, true, true)$$, 'off: no token hash is kept, and when it was turned off is');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.turn_off_public_link(%L::uuid, %L)', pg_temp.id('loc_a1'), 'board')), '',
  'turning off a link that was never on does nothing');
select pg_temp.act_as('postgres');
select is((select count(*) from public.facility_public_links l where l.location_id = pg_temp.id('loc_a1') and l.kind = 'board'), 0::bigint,
  '(and makes no row)');

-- ===========================================================================
-- Options
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, false, 7)', pg_temp.id('loc_a1'), 'board')), '',
  'options for a link that was never on: the row is made, off');
select pg_temp.act_as('postgres');
select results_eq($$select l.turned_on, l.show_public_titles, l.days_ahead from public.facility_public_links l
                    where l.location_id = pg_temp.id('loc_a1') and l.kind = 'board'$$,
  $$values (false, false, 7)$$, 'the board row: off, public names hidden, 7 days');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, true, 0)', pg_temp.id('loc_a1'), 'schedule')),
  'ERR 22023 show 1 to 31 days', '0 days is refused');
select is(pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, true, 32)', pg_temp.id('loc_a1'), 'schedule')),
  'ERR 22023 show 1 to 31 days', '32 days is refused');
select is(pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, null, 7)', pg_temp.id('loc_a1'), 'schedule')),
  'ERR 22023 choose whether public names show', 'a null choice is refused');
select is(pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, true, 31)', pg_temp.id('loc_a1'), 'schedule')), '',
  '31 days is allowed');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, true, 7)', pg_temp.id('loc_a1'), 'schedule')),
  'ERR 42501 not allowed', 'staff cannot change the options');
select pg_temp.act_as('postgres');
select is((pg_temp.link('loc_a1', 'schedule')).days_ahead, 31, 'the refused calls changed nothing');

-- ===========================================================================
-- RLS and grants on facility_public_links
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('facility_public_links'), 3::bigint, 'a facility_schedule admin at A1 reads A1''s links');
select is(pg_temp.try('select token_hash from public.facility_public_links'), '42501', 'nobody can select token_hash');
select is(pg_temp.try('select * from public.facility_public_links'), '42501', 'so select * is refused');
select is(pg_temp.try($$insert into public.facility_public_links (organization_id, location_id, kind) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'feed')$$),
  '42501', 'no direct insert');
select is(pg_temp.affected('update public.facility_public_links set show_public_titles = false'), -1::bigint, 'no direct update');
select is(pg_temp.affected('delete from public.facility_public_links'), -1::bigint, 'no direct delete');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('facility_public_links'), 0::bigint, 'staff (view) read no links');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('facility_public_links'), 0::bigint, 'another organization''s admin reads none');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('facility_public_links'), 3::bigint, 'the organization admin reads them');
select pg_temp.act_as('anon');
select is(pg_temp.cnt('facility_public_links'), -1::bigint, 'anon has no privilege on the table');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('facility_public_links'), -1::bigint, 'service_role has no privilege on the table');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log a where a.table_name = 'facility_public_links'
             and (coalesce(a.new_row ->> 'token_hash', '[redacted]') <> '[redacted]'
                  or coalesce(a.old_row ->> 'token_hash', '[redacted]') <> '[redacted]')), 0::bigint,
  'the audit log never holds a token hash (redacted)');
select cmp_ok((select count(*) from public.audit_log a where a.table_name = 'facility_public_links'), '>', 0::bigint,
  '(the link changes are audited)');

-- ===========================================================================
-- Public titles
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bkc('loc_a1', 'court_a', 'Private Alpha', 30, 31, 'Pat Lee', 'Call first')), '^[0-9a-f-]{36}$', '(setup) a booking');
select is((pg_temp.b('Private Alpha')).public_title, null, 'a new booking has no public title (shown as Booked)');
select is(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Private Alpha'), '  Open gym  ')), '',
  'an editor sets the public name');
select is((pg_temp.b('Private Alpha')).public_title, 'Open gym', 'trimmed and stored');
select is((pg_temp.b('Private Alpha')).title, 'Private Alpha', 'the private title is unchanged');
select is(pg_temp.v(format('(select b.public_title from public.bookings b where b.id = %L::uuid)', pg_temp.bid('Private Alpha'))), 'Open gym',
  'authenticated can read the public_title column');
select is(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Private Alpha'), repeat('x', 81))),
  'ERR 22023 a public name has at most 80 characters', '81 characters are refused');
select is(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Private Alpha'), 'Card 4111 1111 1111 1111')),
  'ERR 22023 do not enter card or account numbers', 'a card number is refused');
select is(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Private Alpha'), repeat('y', 80))), '',
  '80 characters are allowed');
select is(pg_temp.v(pg_temp.upd('Private Alpha', 'court_a', 'Private Alpha renamed', 30, 32)), '', '(update_booking changes the time)');
select is((pg_temp.b('Private Alpha renamed')).public_title, repeat('y', 80), 'update_booking leaves the public title alone');
select is(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Private Alpha renamed'), '   ')), '',
  'blank clears it');
select is((pg_temp.b('Private Alpha renamed')).public_title, null, '(cleared)');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Private Alpha renamed'), 'Hacked')),
  'ERR 42501 not allowed', 'staff with view cannot set a public name');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Private Alpha renamed'), 'Hacked')),
  'ERR 42501 not allowed', 'another organization cannot');
select pg_temp.act_as('anon');
select matches(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Private Alpha renamed'), 'Hacked')),
  '^ERR 42501 permission denied', 'anon cannot call it');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.cancel_booking(%L::uuid)', pg_temp.bid('Private Alpha renamed'))), '', '(cancel it)');
select is(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Private Alpha renamed'), 'Late')),
  'ERR 22023 this booking is cancelled', 'a cancelled booking keeps its public name');
select pg_temp.act_as('postgres');
insert into public.bookings (id, organization_id, location_id, space_id, title, kind, start_at, end_at, created_by_person_id, client_submission_id)
values (pg_temp.id('bk_past'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_b'), 'Past one', 'rental',
        pg_temp.t(-5), pg_temp.t(-4), pg_temp.id('p_manager_a1'), gen_random_uuid());
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.id('bk_past'), 'Late')),
  'ERR 22023 a booking that has ended cannot change', 'an ended booking cannot change');
select is(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.id('no_such_booking'), 'X')),
  'ERR 42501 not allowed', 'an unknown booking is refused like a foreign one');

-- Series
select is(pg_temp.v(format($$(select s.booking_count from public.create_booking_series(%L::uuid, %L::uuid, 'Club nights', 'program', array[1,2,3,4,5,6,7], '20:00', 60, %L::date, %L::date, gen_random_uuid()) s)$$,
                           pg_temp.id('loc_a1'), pg_temp.id('court_b'), pg_temp.today_a1() + 1, pg_temp.today_a1() + 3)), '3',
  '(setup) a weekly booking of three nights');
select is(pg_temp.v(format('public.set_booking_series_public_title((select s.id from public.booking_series s where s.title = %L), %L)', 'Club nights', 'Club night')),
  '3', 'the series public name is set on its three bookings');
select is(pg_temp.ocnt('bookings', $$title = 'Club nights' and public_title = 'Club night'$$), 3::bigint, 'each booking has it');
select is(pg_temp.ocnt('booking_series', $$title = 'Club nights' and public_title = 'Club night'$$), 1::bigint, 'and the series');
select is(pg_temp.v(format('public.set_booking_series_public_title((select s.id from public.booking_series s where s.title = %L), %L)', 'Club nights', 'Club night')),
  '0', 'the same again changes nothing');
select is(pg_temp.v(format('public.set_booking_series_public_title((select s.id from public.booking_series s where s.title = %L), %L)', 'Club nights', repeat('z', 81))),
  'ERR 22023 a public name has at most 80 characters', 'the same limit for a series');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format('public.set_booking_series_public_title(%L::uuid, %L)', (select s.id from public.booking_series s where s.title = 'Club nights'), 'X')),
  'ERR 42501 not allowed', 'staff cannot set a series public name');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(format('public.set_booking_series_public_title(%L::uuid, %L)', (select s.id from public.booking_series s where s.organization_id = pg_temp.id('org_a') and s.title = 'Club nights'), 'X')),
  'ERR 42501 not allowed', 'another organization cannot');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log a where a.table_name = 'bookings' and a.changed_columns @> array['public_title']), 6::bigint,
  'each public name change is audited (Alpha set, 80 characters, cleared, and the three series bookings)');

-- ===========================================================================
-- Write limits: facility_config for the links, booking_edit for the public names
-- ===========================================================================
select pg_temp.reset_limits();
create function pg_temp.spam(p_sql text, p_n integer) returns text language plpgsql as $f$
declare i integer; r text := '';
begin
  for i in 1 .. p_n loop
    r := pg_temp.v(p_sql);
    if r like 'ERR%' then return i || ' ' || r; end if;
  end loop;
  return r;
end $f$;
grant execute on function pg_temp.spam(text, integer) to public;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.spam(format('public.set_public_link_options(%L::uuid, %L, true, 14)', pg_temp.id('loc_a1'), 'feed'), 120), '',
  '120 link changes in 10 minutes are allowed');
select matches(pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, true, 14)', pg_temp.id('loc_a1'), 'feed')), '^ERR PT429',
  'the 121st is refused with PT429 (facility_config)');
select matches(pg_temp.issue('x', 'loc_a1', 'feed'), '^ERR PT429', 'issue_public_link counts against the same limit');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v(format('public.set_public_link_options(%L::uuid, %L, true, 14)', pg_temp.id('loc_a1'), 'feed')), '',
  'another admin is not affected');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bkc('loc_a1', 'court_a', 'Limit me', 40, 41)), '^[0-9a-f-]{36}$', '(setup) a booking');
select is(pg_temp.spam(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Limit me'), 'Open'), 119), '',
  'public names count against booking_edit (119 more after the booking)');
select matches(pg_temp.v(format('public.set_booking_public_title(%L::uuid, %L)', pg_temp.bid('Limit me'), 'Open')), '^ERR PT429',
  'the 121st booking edit is refused with PT429');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
