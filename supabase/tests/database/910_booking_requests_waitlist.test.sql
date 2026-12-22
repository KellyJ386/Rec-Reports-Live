-- Phase 8 (20261225000200): booking requests and the waitlist. RLS (requester sees own, editors see their locations,
-- nobody else), request_booking (view at the location, replay, clash and fields in booking's words, the pending cap, the
-- submitted event and its cap), the contact only through booking_request_contact for editors, approve (edit only, through
-- create_booking: one request makes one booking, approve twice, a clash refused in plain words and the request left
-- waiting), decline (reason to the requester only, never in the outbox or the audit log), withdraw (own, pending),
-- the waitlist (join only when taken, replay, duplicates, per-person and per-window caps, leave), imported spaces off,
-- and the worker reads (who to tell; the waitlist told once per event when the drain runs twice).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(118);


-- Independent of supabase/seed.sql: clear the mock Phase 2 business rows a seeded database may hold, so counts below see only this file's rows.
-- Triggers are skipped (replica role) so neither the audit log nor the append-only guards see the cleanup; children go first.
set session_replication_role = replica;
delete from public.booking_waitlist_entries;
delete from public.booking_requests;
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
-- Helpers for this file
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
-- vd: 'ok', or '<sqlstate> | <message> | <detail>'.
create function pg_temp.vd(p_sql text) returns text language plpgsql as $f$
declare s text; m text; d text;
begin
  execute 'select (' || p_sql || ')';
  return 'ok';
exception when others then
  get stacked diagnostics s = returned_sqlstate, m = message_text, d = pg_exception_detail;
  return s || ' | ' || m || ' | ' || coalesce(d, '');
end $f$;
grant execute on function pg_temp.vd(text) to public;
create function pg_temp.reset_limits() returns void language sql as $f$ delete from private.rate_limit_counters $f$;
-- t: p_hours after the start of the current hour (fixed for the whole transaction).
create function pg_temp.t(p_hours numeric) returns timestamptz language sql stable
as $f$ select date_trunc('hour', now()) + make_interval(secs => p_hours * 3600) $f$;
grant execute on function pg_temp.t(numeric) to public;
-- rq: the SQL of a request_booking call at p_loc from t(p_from) to t(p_to) with a submission id.
create function pg_temp.rq(p_space text, p_title text, p_from numeric, p_to numeric, p_csid uuid,
                           p_loc text default 'loc_a1', p_contact text default null)
returns text language sql stable as $f$
  select format('public.request_booking(%L::uuid, %L::uuid, %L, %L, %L::timestamptz, %L::timestamptz, %L::uuid, %L, %L)',
                pg_temp.id(p_loc), pg_temp.id(p_space), p_title, 'rental', pg_temp.t(p_from), pg_temp.t(p_to), p_csid,
                p_contact, case when p_contact is not null then 'Side door' end)
$f$;
grant execute on function pg_temp.rq(text, text, numeric, numeric, uuid, text, text) to public;
-- bk: the SQL of a create_booking call at A1 from t(p_from) to t(p_to).
create function pg_temp.bk(p_space text, p_title text, p_from numeric, p_to numeric)
returns text language sql volatile as $f$
  select format('public.create_booking(%L::uuid, %L::uuid, %L, %L, %L::timestamptz, %L::timestamptz, %L::uuid)',
                pg_temp.id('loc_a1'), pg_temp.id(p_space), p_title, 'practice', pg_temp.t(p_from), pg_temp.t(p_to),
                gen_random_uuid())
$f$;
grant execute on function pg_temp.bk(text, text, numeric, numeric) to public;
-- wl: the SQL of a join_booking_waitlist call at A1 from t(p_from) to t(p_to).
create function pg_temp.wl(p_space text, p_from numeric, p_to numeric, p_csid uuid, p_loc text default 'loc_a1')
returns text language sql stable as $f$
  select format('public.join_booking_waitlist(%L::uuid, %L::uuid, %L::timestamptz, %L::timestamptz, %L::uuid)',
                pg_temp.id(p_loc), pg_temp.id(p_space), pg_temp.t(p_from), pg_temp.t(p_to), p_csid)
$f$;
grant execute on function pg_temp.wl(text, numeric, numeric, uuid, text) to public;
-- r: a request by title, b: a booking by title (owner's rights).
create function pg_temp.r(p_title text) returns public.booking_requests language sql stable security definer set search_path = ''
as $f$ select r from public.booking_requests r where r.title = p_title $f$;
grant execute on function pg_temp.r(text) to public;
create function pg_temp.rid(p_title text) returns uuid language sql stable security definer set search_path = ''
as $f$ select r.id from public.booking_requests r where r.title = p_title $f$;
grant execute on function pg_temp.rid(text) to public;
create function pg_temp.bid(p_title text) returns uuid language sql stable security definer set search_path = ''
as $f$ select b.id from public.bookings b where b.title = p_title and b.status = 'confirmed' $f$;
grant execute on function pg_temp.bid(text) to public;
-- ocnt: rows of public.<table> matching a where clause, with the owner's rights.
create function pg_temp.ocnt(p_table text, p_where text default 'true') returns bigint language plpgsql security definer
set search_path = '' as $f$
declare n bigint;
begin
  execute format('select count(*) from public.%I where %s', p_table, p_where) into n;
  return n;
end $f$;
grant execute on function pg_temp.ocnt(text, text) to public;
-- ev: the one event of a type about an entity (owner's rights).
create function pg_temp.ev(p_type text, p_entity uuid) returns uuid language sql stable security definer set search_path = ''
as $f$ select e.id from public.outbox_events e where e.type = p_type and e.entity_id = p_entity order by e.created_at desc limit 1 $f$;
grant execute on function pg_temp.ev(text, uuid) to public;
create temp table ids (k text primary key, id uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $f$ select id from ids where k = p_k $f$;
grant execute on function pg_temp.gid(text) to public;
-- use_limit: spend p_n hits of p_who's write limit p_action (as the owner, with their token).
create function pg_temp.use_limit(p_who text, p_action text, p_n integer) returns void language plpgsql as $f$
begin
  perform set_config('request.jwt.claims', jsonb_build_object('sub', pg_temp.id(p_who), 'role', 'authenticated')::text, true);
  for i in 1 .. p_n loop
    perform private.enforce_write_limit(p_action);
  end loop;
  perform set_config('request.jwt.claims', '', true);
end $f$;

-- Spaces of this file at A1, without opening hours (always open): Gym, with Court A and Court B under it (ADR-0006).
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('gym'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'Gym'
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'gym';
insert into public.spaces (id, organization_id, location_id, space_kind_id, parent_space_id, name)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, pg_temp.id('gym'), v.nm
from (values ('court_a', 'Court A'), ('court_b', 'Court B')) v (k, nm)
join public.space_kinds k on k.organization_id = pg_temp.id('org_a') and k.key = 'court';
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('b_hall'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), k.id, 'B Hall'
from public.space_kinds k where k.organization_id = pg_temp.id('org_b') and k.key = 'gym';

-- ===========================================================================
-- 1. The catalog: RLS on, no write grant, contact columns hidden
-- ===========================================================================
select ok((select bool_and(c.relrowsecurity) from pg_class c where c.oid in ('public.booking_requests'::regclass,
           'public.booking_waitlist_entries'::regclass)), 'RLS is on for both tables');
select is((select count(*)::int from information_schema.role_table_grants g
           where g.table_schema = 'public' and g.table_name in ('booking_requests', 'booking_waitlist_entries')
             and g.grantee in ('anon', 'authenticated', 'service_role') and g.privilege_type <> 'SELECT'), 0,
  'no API role may insert, update or delete either table');
select is((select count(*)::int from information_schema.role_table_grants g
           where g.table_schema = 'public' and g.table_name in ('booking_requests', 'booking_waitlist_entries')
             and g.grantee in ('anon', 'service_role')), 0, 'anon and service_role read neither table');
select ok(not has_column_privilege('authenticated', 'public.booking_requests', 'contact_name', 'select')
          and not has_column_privilege('authenticated', 'public.booking_requests', 'contact_note', 'select'),
  'authenticated cannot select contact_name or contact_note');
select ok(has_column_privilege('authenticated', 'public.booking_requests', 'decline_reason', 'select'),
  'authenticated may select decline_reason (the policy shows it to the requester and editors only)');
select ok(pg_get_constraintdef((select k.oid from pg_constraint k where k.conrelid = 'public.bookings'::regclass
                                and k.contype = 'c' and pg_get_constraintdef(k.oid) like '%status%'
                                and pg_get_constraintdef(k.oid) like '%confirmed%' limit 1)) not like '%pending%',
  'bookings gained no status value');

-- ===========================================================================
-- 2. request_booking
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
insert into ids values ('bk_gym40', pg_temp.v(pg_temp.bk('gym', 'Gym league', 40, 41))::uuid);
select pg_temp.act_as('u_staff_a1');
insert into ids values ('csid1', gen_random_uuid());
insert into ids values ('req1', pg_temp.v(pg_temp.rq('court_a', 'Birthday party', 30, 32, pg_temp.gid('csid1'), 'loc_a1', 'Pat Renter'))::uuid);
select ok(pg_temp.gid('req1') is not null, 'staff (facility_schedule view) at A1 asks for Court A');
select is(pg_temp.v(pg_temp.rq('court_a', 'Birthday party', 30, 32, pg_temp.gid('csid1'))), pg_temp.gid('req1')::text,
  'the same submission id again returns the first request (a replay)');
select is(pg_temp.ocnt('booking_requests', format('requested_by_person_id = %L', pg_temp.id('p_staff_a1'))), 1::bigint,
  'and writes nothing new');
select is((pg_temp.r('Birthday party')).status, 'pending', 'the request waits');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('outbox_events', format('type = %L and entity_id = %L', 'booking_request.submitted', pg_temp.gid('req1'))), 1::bigint,
  'one booking_request.submitted event');
select is((select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k
           where e.id = pg_temp.ev('booking_request.submitted', pg_temp.gid('req1'))),
  'actor_person_id,location_id,request_id,space_id', 'its payload is ids only');
select is(pg_temp.ocnt('outbox_events', $$payload::text like '%Pat Renter%' or payload::text like '%Birthday%' or payload::text like '%Side door%'$$),
  0::bigint, 'no title or contact in any event');
select pg_temp.act_as('u_staff_a1');
select alike(pg_temp.v(pg_temp.rq('court_a', 'Clash', 40, 41, gen_random_uuid())), 'ERR 23P01 Gym is already booked%',
  'a time that is taken is refused in booking''s own words (23P01, the parent Gym holds Court A)');
select alike(pg_temp.v(pg_temp.rq('court_a', '', 50, 51, gen_random_uuid())), 'ERR 22023 a title needs%', 'a title is required');
select alike(pg_temp.v(pg_temp.rq('court_a', 'Long', 50, 80, gen_random_uuid())), 'ERR 22023 a booking lasts at most 24 hours%', 'at most 24 hours');
select alike(pg_temp.v(pg_temp.rq('court_a', 'Past', -3, -2, gen_random_uuid())), 'ERR 22023 a booking must end in the future%', 'not in the past');
select alike(pg_temp.v(pg_temp.rq('court_a', 'Card', 50, 51, gen_random_uuid(), 'loc_a1', '4111 1111 1111 1111')), 'ERR 22023 do not enter card%',
  'no card numbers in the contact');
select alike(pg_temp.v(pg_temp.rq('space_a2', 'Other place', 50, 51, gen_random_uuid(), 'loc_a2')), 'ERR 42501%',
  'a viewer at A1 cannot ask at A2');
select alike(pg_temp.v(pg_temp.rq('b_hall', 'Other org', 50, 51, gen_random_uuid(), 'loc_b1')), 'ERR 42501%',
  'nor in another organization');
select alike(pg_temp.v(format('public.request_booking(%L::uuid, %L::uuid, %L, %L, %L::timestamptz, %L::timestamptz, null)',
                             pg_temp.id('loc_a1'), pg_temp.id('court_a'), 'No id', 'rental', pg_temp.t(50), pg_temp.t(51))),
  'ERR 22023 a request needs a submission id%', 'a submission id is required');
select alike(pg_temp.v(pg_temp.rq('space_b1', 'Wrong space', 50, 51, gen_random_uuid())), 'ERR 22023 unknown space%',
  'a space of another location is unknown here');
select pg_temp.act_as('u_staff_a2');
select alike(pg_temp.v(pg_temp.rq('court_a', 'A2 person', 50, 51, gen_random_uuid())), 'ERR 42501%', 'staff at A2 cannot ask at A1');
select pg_temp.act_as('u_orgadmin_a');
insert into ids values ('csid_oa', gen_random_uuid());
select ok(pg_temp.v(pg_temp.rq('court_b', 'Admin ask', 90, 91, pg_temp.gid('csid_oa'))) ~ '^[0-9a-f-]{36}$', 'an admin can ask too');
select alike(pg_temp.v(pg_temp.rq('space_a2', 'Admin ask A2', 90, 91, pg_temp.gid('csid_oa'), 'loc_a2')), 'ERR 22023 that submission id was already used%',
  'a submission id used at another location is refused');
select pg_temp.act_as('anon');
select alike(pg_temp.v(pg_temp.rq('court_a', 'Anon', 50, 51, gen_random_uuid())), 'ERR 42501%', 'anon cannot ask');
select pg_temp.act_as('service_role');
select alike(pg_temp.v(pg_temp.rq('court_a', 'Server', 50, 51, gen_random_uuid())), 'ERR 42501 not signed in%', 'the server key without a user cannot ask');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 3. Who sees what
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('booking_requests', format('id = %L', pg_temp.gid('req1'))), 1::bigint, 'the requester reads their request');
select is(pg_temp.try('select contact_name from public.booking_requests'), '42501', 'but not its contact column');
select alike(pg_temp.v(format('(select count(*) from public.booking_request_contact(%L::uuid))', pg_temp.gid('req1'))), 'ERR 42501%',
  'nor through booking_request_contact (editors only)');
select is(pg_temp.cnt('booking_requests', format('title = %L', 'Admin ask')), 0::bigint, 'a viewer does not read another person''s request');
select is(pg_temp.try($$insert into public.booking_requests (organization_id, location_id, space_id, title, kind, start_at, end_at,
                         requested_by_person_id, client_submission_id) select organization_id, location_id, space_id, 'x', kind,
                         start_at, end_at, requested_by_person_id, gen_random_uuid() from public.booking_requests limit 1$$), '42501',
  'no direct insert');
select is(pg_temp.affected($$update public.booking_requests set status = 'approved'$$), -1::bigint, 'no direct update');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('booking_requests'), 0::bigint, 'staff at A2 reads no request at A1');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('booking_requests', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint, 'another organization reads none');
select alike(pg_temp.v(format('(select count(*) from public.booking_request_contact(%L::uuid))', pg_temp.gid('req1'))), 'ERR 42501%',
  'nor its contact');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('booking_requests', format('location_id = %L', pg_temp.id('loc_a1'))), 2::bigint, 'an editor at A1 reads every request there');
select is(pg_temp.v(format('(select contact_name || '' / '' || contact_note from public.booking_request_contact(%L::uuid))', pg_temp.gid('req1'))),
  'Pat Renter / Side door', 'and reads the contact through booking_request_contact');
select alike(pg_temp.v(format('(select count(*) from public.booking_request_contact(%L::uuid))', gen_random_uuid())), 'ERR 42501 not allowed%',
  'an unknown request is the same not allowed');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 4. approve_booking_request: one request, one booking
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select alike(pg_temp.v(format('public.approve_booking_request(%L::uuid)', pg_temp.gid('req1'))), 'ERR 42501%', 'the requester (a viewer) cannot approve');
select pg_temp.act_as('u_staff_a2');
select alike(pg_temp.v(format('public.approve_booking_request(%L::uuid)', pg_temp.gid('req1'))), 'ERR 42501%', 'nor staff at another location');
select pg_temp.act_as('u_orgadmin_b');
select alike(pg_temp.v(format('public.approve_booking_request(%L::uuid)', pg_temp.gid('req1'))), 'ERR 42501%', 'nor an admin of another organization');
select pg_temp.act_as('u_manager_a1');
insert into ids values ('bk1', pg_temp.v(format('public.approve_booking_request(%L::uuid)', pg_temp.gid('req1')))::uuid);
select ok(pg_temp.gid('bk1') is not null, 'an editor at A1 approves it');
select is(pg_temp.v(format('public.approve_booking_request(%L::uuid)', pg_temp.gid('req1'))), pg_temp.gid('bk1')::text,
  'approving again returns the same booking');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('bookings', format('client_submission_id = %L', pg_temp.gid('req1'))), 1::bigint,
  'one request made exactly one booking (its submission id is the request id)');
select is((select b.status || ' ' || b.title || ' ' || b.space_id::text || ' ' || b.contact_name from public.bookings b where b.id = pg_temp.gid('bk1')),
  'confirmed Birthday party ' || pg_temp.id('court_a')::text || ' Pat Renter', 'a normal confirmed booking with the request''s fields and contact');
select is((select b.created_by_person_id from public.bookings b where b.id = pg_temp.gid('bk1')), pg_temp.id('p_manager_a1'),
  'booked by the approver');
select is((select r.status || ' ' || r.booking_id::text || ' ' || r.decided_by_person_id::text from public.booking_requests r where r.id = pg_temp.gid('req1')),
  'approved ' || pg_temp.gid('bk1')::text || ' ' || pg_temp.id('p_manager_a1')::text, 'the request is approved and points at its booking');
select is(pg_temp.ocnt('outbox_events', format('type = %L and entity_id = %L', 'booking_request.approved', pg_temp.gid('req1'))), 1::bigint,
  'one booking_request.approved event');
select is(pg_temp.ocnt('outbox_events', format('type = %L and entity_id = %L', 'booking.confirmed', pg_temp.gid('bk1'))), 1::bigint,
  'and the booking''s own booking.confirmed, once');
select is((select e.payload ->> 'booking_id' from public.outbox_events e where e.id = pg_temp.ev('booking_request.approved', pg_temp.gid('req1'))),
  pg_temp.gid('bk1')::text, 'the approved event names the booking');
select pg_temp.act_as('u_manager_a1');
select alike(pg_temp.v(format('public.decline_booking_request(%L::uuid, %L)', pg_temp.gid('req1'), 'No')), 'ERR 22023 this request is no longer waiting%',
  'an approved request cannot be declined');
select pg_temp.act_as('u_staff_a1');
select alike(pg_temp.v(format('public.withdraw_booking_request(%L::uuid)', pg_temp.gid('req1'))), 'ERR 22023 this request is no longer waiting%',
  'nor withdrawn');

-- A request whose time was booked meanwhile is refused in plain words and keeps waiting.
insert into ids values ('req2', pg_temp.v(pg_temp.rq('court_b', 'Late request', 50, 51, gen_random_uuid()))::uuid);
select pg_temp.act_as('u_manager_a1');
select ok(pg_temp.v(pg_temp.bk('gym', 'Gym tournament', 50, 51)) ~ '^[0-9a-f-]{36}$', 'meanwhile the whole Gym is booked');
select alike(pg_temp.v(format('public.approve_booking_request(%L::uuid)', pg_temp.gid('req2'))), 'ERR 23P01 Gym is already booked%',
  'approving it now is refused: 23P01 in plain words');
select pg_temp.act_as('postgres');
select is((pg_temp.r('Late request')).status, 'pending', 'and the request still waits');
select is(pg_temp.ocnt('bookings', format('client_submission_id = %L', pg_temp.gid('req2'))), 0::bigint, 'with no booking');

-- ===========================================================================
-- 5. decline_booking_request and withdraw_booking_request
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select alike(pg_temp.v(format('public.decline_booking_request(%L::uuid, %L)', pg_temp.gid('req2'), 'No')), 'ERR 42501%', 'a viewer cannot decline');
select pg_temp.act_as('u_manager_a1');
select alike(pg_temp.v(format('public.decline_booking_request(%L::uuid, %L)', pg_temp.gid('req2'), '  ')), 'ERR 22023 a reason needs%',
  'a decline needs a reason');
select is(pg_temp.v(format('public.decline_booking_request(%L::uuid, %L)', pg_temp.gid('req2'), 'Gym tournament that night')), '',
  'an editor declines with a reason');
select pg_temp.act_as('u_staff_a1');
select is((select r.status || ': ' || r.decline_reason from public.booking_requests r where r.id = pg_temp.gid('req2')),
  'declined: Gym tournament that night', 'the requester reads the status and the reason');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('outbox_events', format('type = %L and entity_id = %L', 'booking_request.declined', pg_temp.gid('req2'))), 1::bigint,
  'one booking_request.declined event');
select is(pg_temp.ocnt('outbox_events', $$payload::text like '%tournament that night%'$$), 0::bigint, 'the reason is in no event');
select is((select count(*) from public.audit_log a where a.table_name = 'booking_requests'
             and (coalesce(a.new_row::text, '') || coalesce(a.old_row::text, '')) ~ '(tournament that night|Pat Renter|Side door)'),
  0::bigint, 'nor in the audit log (reason and contact redacted)');
select cmp_ok((select count(*) from public.audit_log a where a.table_name = 'booking_requests'), '>', 0::bigint, 'requests are audited');

select pg_temp.act_as('u_staff_a1');
insert into ids values ('req3', pg_temp.v(pg_temp.rq('court_b', 'Changed my mind', 60, 61, gen_random_uuid()))::uuid);
select pg_temp.act_as('u_manager_a1');
select alike(pg_temp.v(format('public.withdraw_booking_request(%L::uuid)', pg_temp.gid('req3'))), 'ERR 42501%', 'only the requester withdraws (not an editor)');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format('public.withdraw_booking_request(%L::uuid)', pg_temp.gid('req3'))), '', 'the requester withdraws while it waits');
select alike(pg_temp.v(format('public.withdraw_booking_request(%L::uuid)', pg_temp.gid('req3'))), 'ERR 22023%', 'once');
select pg_temp.act_as('u_manager_a1');
select alike(pg_temp.v(format('public.approve_booking_request(%L::uuid)', pg_temp.gid('req3'))), 'ERR 22023 this request is no longer waiting%',
  'a withdrawn request cannot be approved');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('outbox_events', format('entity_id = %L', pg_temp.gid('req3'))), 1::bigint, 'withdrawing emits no event (only the submitted one)');

-- ===========================================================================
-- 6. Caps: the hourly event cap, the per-person write limit, the pending cap
-- ===========================================================================
select pg_temp.reset_limits();
select ok(bool_and(public.consume_rate_limit('booking_request.submitted', pg_temp.id('org_a')::text || ':' || pg_temp.id('loc_a1')::text, 30, 3600)),
  'fill the location''s hourly cap of submitted events (30)') from generate_series(1, 30);
select pg_temp.act_as('u_staff_a1');
insert into ids values ('req_cap', pg_temp.v(pg_temp.rq('court_b', 'Over the cap', 62, 63, gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select is((select r.status || ' ' || r.events_capped::text from public.booking_requests r where r.id = pg_temp.gid('req_cap')), 'pending true',
  'over the cap the request still saves, marked events_capped');
select is(pg_temp.ocnt('outbox_events', format('entity_id = %L', pg_temp.gid('req_cap'))), 0::bigint, 'with no event');
select pg_temp.reset_limits();
select pg_temp.use_limit('u_staff_a1', 'booking_request', 20);
select pg_temp.act_as('u_staff_a1');
select alike(pg_temp.vd(pg_temp.rq('court_b', 'Too many', 64, 65, gen_random_uuid())), 'PT429%', 'a 21st request in an hour is PT429');
select is(pg_temp.v(pg_temp.rq('court_a', 'Birthday party', 30, 32, pg_temp.gid('csid1'))), pg_temp.gid('req1')::text,
  'a replay is free even then');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
insert into public.booking_requests (organization_id, location_id, space_id, title, kind, start_at, end_at, requested_by_person_id, client_submission_id)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_b'), 'Filler ' || g, 'rental', pg_temp.t(100 + g), pg_temp.t(100.5 + g),
       pg_temp.id('p_staff_a1'), gen_random_uuid()
from generate_series(1, 19) g;   -- with req_cap: 20 waiting
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.vd(pg_temp.rq('court_b', 'Twenty-first', 66, 67, gen_random_uuid())),
  '23514 | you have 20 requests waiting already | too_many_requests', 'at most 20 waiting requests per person');
select pg_temp.act_as('postgres');
delete from public.booking_requests where title like 'Filler %';

-- ===========================================================================
-- 7. The waitlist
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
insert into ids values ('wcsid', gen_random_uuid());
insert into ids values ('w1', pg_temp.v(pg_temp.wl('court_a', 40, 41, pg_temp.gid('wcsid')))::uuid);
select ok(pg_temp.gid('w1') is not null, 'staff joins the waitlist for Court A while the Gym is booked');
select is(pg_temp.v(pg_temp.wl('court_a', 40, 41, pg_temp.gid('wcsid'))), pg_temp.gid('w1')::text, 'a replay returns the same entry');
select alike(pg_temp.v(pg_temp.wl('court_a', 40.5, 41.5, gen_random_uuid())), 'ERR 22023 you are already on the waitlist%',
  'one waiting entry per person, space and overlapping window');
select alike(pg_temp.v(pg_temp.wl('court_b', 70, 71, gen_random_uuid())), 'ERR 22023 that space is free then%',
  'a free time cannot be waited for (book it or ask for it)');
select alike(pg_temp.v(pg_temp.wl('court_a', -3, -2, gen_random_uuid())), 'ERR 22023 a window must end in the future%', 'not in the past');
select alike(pg_temp.v(pg_temp.wl('court_a', 40, 70, gen_random_uuid())), 'ERR 22023 a window lasts at most 24 hours%', 'at most 24 hours');
select alike(pg_temp.v(pg_temp.wl('b_hall', 40, 41, gen_random_uuid(), 'loc_b1')), 'ERR 42501%', 'not in another organization');
select is(pg_temp.cnt('booking_waitlist_entries', format('id = %L', pg_temp.gid('w1'))), 1::bigint, 'the person reads their entry');
select is(pg_temp.try($$update public.booking_waitlist_entries set status = 'left'$$), '42501', 'no direct update');
select pg_temp.act_as('u_staff_a2');
select alike(pg_temp.v(pg_temp.wl('court_a', 40, 41, gen_random_uuid())), 'ERR 42501%', 'staff at A2 cannot wait at A1');
select is(pg_temp.cnt('booking_waitlist_entries', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint, 'nor reads A1''s entries');
select alike(pg_temp.v(format('public.leave_booking_waitlist(%L::uuid)', pg_temp.gid('w1'))), 'ERR 42501%', 'nor leaves someone else''s entry');
select pg_temp.act_as('u_manager_a1');
select cmp_ok(pg_temp.cnt('booking_waitlist_entries', format('location_id = %L', pg_temp.id('loc_a1'))), '>=', 1::bigint, 'an editor at A1 reads them');
select alike(pg_temp.v(format('public.leave_booking_waitlist(%L::uuid)', pg_temp.gid('w1'))), 'ERR 42501%', 'but only the person leaves');
select pg_temp.act_as('postgres');
-- per person: 20 waiting entries
insert into public.booking_waitlist_entries (organization_id, location_id, space_id, person_id, window_start, window_end, client_submission_id)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_b'), pg_temp.id('p_staff_a1'), pg_temp.t(200 + g), pg_temp.t(200.5 + g), gen_random_uuid()
from generate_series(1, 19) g;   -- with w1: 20
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.vd(pg_temp.wl('court_b', 50, 51, gen_random_uuid())), '23514 | you are on 20 waitlists already | too_many_waitlists',
  'at most 20 waiting entries per person');
select pg_temp.act_as('postgres');
delete from public.booking_waitlist_entries where window_start >= pg_temp.t(200);
-- per window: 25 waiting entries for one space and overlapping time
insert into public.booking_waitlist_entries (organization_id, location_id, space_id, person_id, window_start, window_end, client_submission_id)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_b'), pg_temp.id('p_unassigned_a'), pg_temp.t(50), pg_temp.t(51), gen_random_uuid()
from generate_series(1, 25) g;
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.vd(pg_temp.wl('court_b', 50, 51, gen_random_uuid())), '23514 | the waitlist for that time is full | waitlist_full',
  'at most 25 waiting entries per space and window');
select pg_temp.act_as('postgres');
delete from public.booking_waitlist_entries where person_id = pg_temp.id('p_unassigned_a');
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format('public.leave_booking_waitlist(%L::uuid)', pg_temp.gid('w1'))), '', 'the person leaves their entry');
select alike(pg_temp.v(format('public.leave_booking_waitlist(%L::uuid)', pg_temp.gid('w1'))), 'ERR 22023 you already left%', 'once');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('outbox_events', format('entity_table = %L', 'booking_waitlist_entries')), 0::bigint, 'the waitlist emits no event of its own');

-- ===========================================================================
-- 8. Imported spaces: requests and the waitlist are off (a schedule import source reads into Court B)
-- ===========================================================================
insert into public.schedule_import_sources (id, organization_id, location_id, name, provider, default_space_id)
values (md5('rec-reports-test-fixture:import_court_b')::uuid, pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Town calendar', 'file',
        pg_temp.id('court_b'));
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.vd(pg_temp.rq('court_b', 'Imported', 80, 81, gen_random_uuid())),
  '42501 | This space gets its schedule from another system. Ask the office. | imported_space', 'no request for an imported space');
select alike(pg_temp.vd(pg_temp.rq('gym', 'Imported parent', 80, 81, gen_random_uuid())), '42501 | %| imported_space',
  'nor for its parent');
select alike(pg_temp.vd(pg_temp.wl('court_b', 50, 51, gen_random_uuid())), '42501 | %| imported_space', 'nor a waitlist');
select ok(pg_temp.v(pg_temp.rq('court_a', 'Not imported', 80, 81, gen_random_uuid())) ~ '^[0-9a-f-]{36}$', 'a sibling space is unaffected');
select pg_temp.act_as('postgres');
delete from public.schedule_import_sources where id = md5('rec-reports-test-fixture:import_court_b')::uuid;

-- ===========================================================================
-- 9. The worker reads
-- ===========================================================================
select pg_temp.act_as('service_role');
select is((select string_agg(x.reason, ',') from public.worker_booking_request_recipients(pg_temp.ev('booking_request.approved', pg_temp.gid('req1'))) x
           where x.person_id = pg_temp.id('p_staff_a1')), 'requester', 'approved: the requester is told');
select is((select count(*) from public.worker_booking_request_recipients(pg_temp.ev('booking_request.approved', pg_temp.gid('req1')))), 1::bigint,
  'and nobody else');
select is((select count(*) from public.worker_booking_request_recipients(pg_temp.ev('booking_request.declined', pg_temp.gid('req2')))), 1::bigint,
  'declined: the requester');
select is((select count(*) from public.worker_booking_request_recipients(pg_temp.ev('booking_request.submitted', pg_temp.gid('req1')))), 0::bigint,
  'submitted: nobody once it is no longer waiting');
select pg_temp.act_as('u_staff_a1');
insert into ids values ('req4', pg_temp.v(pg_temp.rq('court_b', 'Fresh request', 82, 83, gen_random_uuid()))::uuid);
select pg_temp.act_as('service_role');
select ok((select bool_and(x.reason = 'editor') and bool_or(x.person_id = pg_temp.id('p_manager_a1'))
                  and not bool_or(x.person_id = pg_temp.id('p_staff_a1')) and not bool_or(x.person_id = pg_temp.id('p_staff_a2'))
           from public.worker_booking_request_recipients(pg_temp.ev('booking_request.submitted', pg_temp.gid('req4'))) x),
  'submitted: the facility_schedule editors at A1, not the requester, not other locations');
select is((select x.space_name || ' | ' || x.location_name || ' | ' || x.location_timezone
           from public.worker_booking_request_for_event(pg_temp.ev('booking_request.submitted', pg_temp.gid('req4'))) x),
  'Court B | A1 Arena | America/New_York', 'the place of a request event: names and time zone');
select is((select string_agg(a.attname, ',') from pg_proc p, unnest(p.proargnames) a(attname)
           where p.oid in ('public.worker_booking_request_for_event(uuid)'::regprocedure, 'public.worker_waitlist_recipients(uuid)'::regprocedure)
             and a.attname ~ '(title|contact|reason|note)'), null, 'no worker read returns a title, a contact, a note or a reason');

-- The waitlist: two people wait for Court A at 120-121 while the Gym is booked; the booking is cancelled.
select pg_temp.act_as('u_manager_a1');
insert into ids values ('bk_wait', pg_temp.v(pg_temp.bk('gym', 'Gym camp', 120, 122))::uuid);
select pg_temp.act_as('u_staff_a1');
insert into ids values ('w_staff', pg_temp.v(pg_temp.wl('court_a', 120, 121, gen_random_uuid()))::uuid);
select pg_temp.act_as('u_manager_a1');
insert into ids values ('w_mgr', pg_temp.v(pg_temp.wl('court_a', 120.5, 121.5, gen_random_uuid()))::uuid);
select pg_temp.act_as('u_locadmin_a1');
insert into ids values ('w_left', pg_temp.v(pg_temp.wl('court_a', 120, 121, gen_random_uuid()))::uuid);
select is(pg_temp.v(format('public.leave_booking_waitlist(%L::uuid)', pg_temp.gid('w_left'))), '', 'a third person waits, then leaves');
select pg_temp.act_as('postgres');
-- One transaction gives every row the same now(): put the staff member's entry a minute earlier (join order), past the guards.
set session_replication_role = replica;
update public.booking_waitlist_entries set created_at = now() - interval '1 minute' where id = pg_temp.gid('w_staff');
set session_replication_role = origin;
insert into public.booking_waitlist_entries (organization_id, location_id, space_id, person_id, window_start, window_end, client_submission_id, created_at)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_b'), pg_temp.id('p_orgadmin_a'), now() - interval '2 hours', now() - interval '1 hour',
        gen_random_uuid(), now() - interval '3 hours');   -- ended: never told
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_waitlist_recipients(pg_temp.ev('booking.confirmed', pg_temp.gid('bk_wait')))), 0::bigint,
  'a confirmed booking frees nothing');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.cancel_booking(%L::uuid)', pg_temp.gid('bk_wait'))), '', 'the Gym booking is cancelled');
select pg_temp.act_as('service_role');
insert into ids values ('ev_cx', pg_temp.ev('booking.cancelled', pg_temp.gid('bk_wait')));
select is((select string_agg(x.person_id::text || ':' || x.space_name, ',' order by x.entry_id = pg_temp.gid('w_mgr'))
           from public.worker_waitlist_recipients(pg_temp.gid('ev_cx')) x),
  pg_temp.id('p_staff_a1')::text || ':Court A,' || pg_temp.id('p_manager_a1')::text || ':Court A',
  'booking.cancelled: the two people still waiting for that space and time, not the one who left');
select is((select string_agg(x.person_id::text, ',') from public.worker_waitlist_recipients(pg_temp.gid('ev_cx')) x),
  pg_temp.id('p_staff_a1')::text || ',' || pg_temp.id('p_manager_a1')::text, 'in join order');
-- The drain runs the handler twice: create_notifications keys on (event, person, kind), so each person is told once.
select is(public.create_notifications(pg_temp.gid('ev_cx'), array(select x.person_id from public.worker_waitlist_recipients(pg_temp.gid('ev_cx')) x),
                                      'booking_waitlist_free', 'A space may be free: Court A, A1 Arena'), 2, 'the first run tells two people');
select is(public.create_notifications(pg_temp.gid('ev_cx'), array(select x.person_id from public.worker_waitlist_recipients(pg_temp.gid('ev_cx')) x),
                                      'booking_waitlist_free', 'A space may be free: Court A, A1 Arena'), 2, 'the second run finds the same two (it adds nothing, below)');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('notifications', format('source_event_id = %L', pg_temp.gid('ev_cx'))), 2::bigint, 'one notification per person for the event');
select is(pg_temp.ocnt('bookings', $$title = 'Gym camp' and status = 'confirmed'$$), 0::bigint, 'and nothing is booked for them');

-- booking.rescheduled: the booking moves away from Court A's waiting window -> told; a waiter it still overlaps is not.
select pg_temp.act_as('u_manager_a1');
insert into ids values ('bk_mv', pg_temp.v(pg_temp.bk('gym', 'Gym move', 130, 132))::uuid);
select pg_temp.act_as('u_staff_a1');
insert into ids values ('w_mv1', pg_temp.v(pg_temp.wl('court_a', 130, 131, gen_random_uuid()))::uuid);
select pg_temp.act_as('u_manager_a1');
insert into ids values ('w_mv2', pg_temp.v(pg_temp.wl('court_a', 131.5, 132, gen_random_uuid()))::uuid);
select is(pg_temp.v(format('public.update_booking(%L::uuid, %L::uuid, %L, %L::timestamptz, %L::timestamptz, 0, 0, null, null)',
                           pg_temp.gid('bk_mv'), pg_temp.id('gym'), 'Gym move', pg_temp.t(131.5), pg_temp.t(133))), '',
  'the booking moves later (it now starts at 131.5)');
select pg_temp.act_as('service_role');
select is((select string_agg(x.person_id::text, ',') from public.worker_waitlist_recipients(pg_temp.ev('booking.rescheduled', pg_temp.gid('bk_mv'))) x),
  pg_temp.id('p_staff_a1')::text, 'booking.rescheduled: only the waiter whose window it left is told');
select pg_temp.act_as('u_staff_a1');
select alike(pg_temp.v(format('(select count(*) from public.worker_waitlist_recipients(%L::uuid))', pg_temp.gid('ev_cx'))), 'ERR 42501%',
  'a signed-in user cannot call the worker reads');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
