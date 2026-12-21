-- Lane 10 schedule imports, review fixes (20261224000200_schedule_imports_review_fixes): R1 the cap of upcoming
-- bookings per source (a re-keyed feed still converges) and the hourly budget of import booking events per location,
-- an archive bounded by the cap and counted; R2 a booking moved into the past cancels its booking tasks once and is
-- not a cancellation for workflow rules; R3 secrets out of errors, warnings and the audit log; R4 an archive deletes
-- the link or key; R5 the source row locked before the run row; R6 a sync stops when facility_schedule is switched
-- off, the location archived or the source paused; R7 the waiver tied to the last refusal and cleared by any change;
-- R8 old runs of every source pruned.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(107);


-- Independent of supabase/seed.sql: clear the mock Phase 2 business rows a seeded database may hold, so counts below see only this file's rows.
-- Triggers are skipped (replica role) so neither the audit log nor the append-only guards see the cleanup; children go first.
delete from public.schedule_import_runs;
delete from public.schedule_import_kind_rules;
delete from public.schedule_import_place_rules;
delete from private.schedule_import_secrets;
delete from public.schedule_import_sources;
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
-- Helpers for this file (the same in 640, 650 and 660)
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
-- vd: like v, with the DETAIL: 'ERR <sqlstate> <detail>'.
create function pg_temp.vd(p_sql text) returns text language plpgsql as $f$
declare r text; d text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
exception when others then
  get stacked diagnostics d = pg_exception_detail;
  return 'ERR ' || sqlstate || ' ' || coalesce(d, '');
end $f$;
grant execute on function pg_temp.vd(text) to public;
create function pg_temp.reset_limits() returns void language sql as $f$ delete from private.rate_limit_counters $f$;
-- t: p_hours after the start of the current hour (fixed for the whole transaction).
create function pg_temp.t(p_hours numeric) returns timestamptz language sql stable
as $f$ select date_trunc('hour', now()) + make_interval(secs => p_hours * 3600) $f$;
grant execute on function pg_temp.t(numeric) to public;
create temp table ids (k text primary key, id uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $f$ select id from ids where k = p_k $f$;
grant execute on function pg_temp.gid(text) to public;
-- ocnt: rows of public.<table> matching a where clause, with the owner's rights.
create function pg_temp.ocnt(p_table text, p_where text default 'true') returns bigint language plpgsql security definer
set search_path = '' as $f$
declare n bigint;
begin
  execute format('select count(*) from public.%I where %s', p_table, p_where) into n;
  return n;
end $f$;
grant execute on function pg_temp.ocnt(text, text) to public;
-- bk: the SQL of a create_booking call (a practice) on p_space from t(p_from) to t(p_to).
create function pg_temp.bk(p_space text, p_title text, p_from numeric, p_to numeric, p_loc text default 'loc_a1')
returns text language sql volatile as $f$
  select format('public.create_booking(%L::uuid, %L::uuid, %L, %L, %L::timestamptz, %L::timestamptz, %L::uuid)',
                pg_temp.id(p_loc), pg_temp.id(p_space), p_title, 'practice', pg_temp.t(p_from), pg_temp.t(p_to), gen_random_uuid())
$f$;
grant execute on function pg_temp.bk(text, text, numeric, numeric, text) to public;
-- ev: one event for apply_import_run, from t(p_from) to t(p_to) (occurrence start t(p_occ), default t(p_from)).
create function pg_temp.ev(p_uid text, p_from numeric, p_to numeric, p_space text, p_title text default null,
                           p_kind text default null, p_occ numeric default null, p_place text default null)
returns jsonb language sql stable as $f$
  select jsonb_build_object('uid', p_uid, 'occurrence_start', pg_temp.t(coalesce(p_occ, p_from)), 'start_at', pg_temp.t(p_from),
                            'end_at', pg_temp.t(p_to), 'title', coalesce(p_title, p_uid), 'place', p_place,
                            'space_id', pg_temp.id(p_space), 'kind', p_kind)
$f$;
grant execute on function pg_temp.ev(text, numeric, numeric, text, text, text, numeric, text) to public;
-- sync: (as the server key) start a cron run of the source with key p_source in ids and apply p_events with the window
-- [t(-168), t(4320)); returns apply_import_run's answer, or start_import_run's when it did not start.
create function pg_temp.sync(p_source text, p_events jsonb, p_complete boolean default true, p_unreadable text[] default '{}')
returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  r := public.start_import_run(pg_temp.gid(p_source), 'cron');
  if r ->> 'status' is distinct from 'started' then
    return r;
  end if;
  return public.apply_import_run((r ->> 'run_id')::uuid, p_events, pg_temp.t(-168), pg_temp.t(4320), p_complete, p_unreadable);
end $f$;
grant execute on function pg_temp.sync(text, jsonb, boolean, text[]) to public;
-- sc: the counts of a sync answer as 'status i/u/r/s/c'.
create function pg_temp.sc(p jsonb) returns text language sql immutable as $f$
  select (p ->> 'status') || ' ' || (p ->> 'inserted') || '/' || (p ->> 'updated') || '/' || (p ->> 'removed') || '/'
         || (p ->> 'skipped') || '/' || (p ->> 'clashes')
$f$;
grant execute on function pg_temp.sc(jsonb) to public;
-- ib: the imported booking with this uid (owner rights); holds: its active holds; evs: its events of a type.
create function pg_temp.ib(p_uid text) returns public.bookings language sql stable security definer set search_path = ''
as $f$ select b from public.bookings b where b.import_uid = p_uid $f$;
grant execute on function pg_temp.ib(text) to public;
create function pg_temp.holds(p_uid text) returns bigint language sql stable security definer set search_path = ''
as $f$ select count(*) from public.booking_space_holds h join public.bookings b on b.id = h.booking_id
       where b.import_uid = p_uid and h.active $f$;
grant execute on function pg_temp.holds(text) to public;
create function pg_temp.evs(p_type text, p_uid text) returns bigint language sql stable security definer set search_path = ''
as $f$ select count(*) from public.outbox_events e join public.bookings b on b.id = e.entity_id
       where e.type = p_type and b.import_uid = p_uid $f$;
grant execute on function pg_temp.evs(text, text) to public;
-- src: the source row (owner rights).
create function pg_temp.src(p_k text) returns public.schedule_import_sources language sql stable security definer
set search_path = '' as $f$ select s from public.schedule_import_sources s where s.id = pg_temp.gid(p_k) $f$;
grant execute on function pg_temp.src(text) to public;
-- evid: the id of the one event of a type (and entity), with owner rights (service_role reads no table since 20261221000100).
create function pg_temp.evid(p_type text, p_entity_id uuid default null) returns uuid language sql stable security definer
set search_path = '' as $f$ select e.id from public.outbox_events e where e.type = p_type
                          and (p_entity_id is null or e.entity_id = p_entity_id) $f$;
grant execute on function pg_temp.evid(text, uuid) to public;


delete from private.import_event_hours;

-- Constants of this file: the cap and the hourly budget are replaced inside this transaction (rolled back) so the
-- limits can be reached with a handful of events.
create function pg_temp.set_cap(p integer) returns void language plpgsql as $f$
begin
  execute format('create or replace function private.max_import_future_bookings() returns integer language sql immutable set search_path = %L as $c$ select %s $c$', '', p);
end $f$;
create function pg_temp.set_budget(p integer) returns void language plpgsql as $f$
begin
  execute format('create or replace function private.import_event_budget() returns integer language sql immutable set search_path = %L as $c$ select %s $c$', '', p);
end $f$;
-- keep: remember a sync answer under p_k (its run id goes in ids) and return it; run_of: that run (owner rights).
create function pg_temp.keep(p_k text, p jsonb) returns jsonb language sql volatile as $f$
  insert into ids values (p_k, (p ->> 'run_id')::uuid) returning p $f$;
grant execute on function pg_temp.keep(text, jsonb) to public;
create function pg_temp.run_of(p_k text) returns public.schedule_import_runs language sql stable security definer
set search_path = '' as $f$ select r from public.schedule_import_runs r where r.id = pg_temp.gid(p_k) $f$;
grant execute on function pg_temp.run_of(text) to public;
-- hour_events: what the imports of a location emitted this clock hour.
create function pg_temp.hour_events(p_loc text) returns integer language sql stable security definer set search_path = '' as $f$
  select coalesce((select h.events from private.import_event_hours h where h.location_id = pg_temp.id(p_loc)), 0) $f$;
grant execute on function pg_temp.hour_events(text) to public;
-- fut: confirmed imported bookings of a source that end in the future.
create function pg_temp.fut(p_k text) returns bigint language sql stable security definer set search_path = '' as $f$
  select count(*) from public.bookings b where b.import_source_id = pg_temp.gid(p_k) and b.status = 'confirmed' and b.end_at > now() $f$;
grant execute on function pg_temp.fut(text) to public;
-- evs_loc: booking events at a location.
create function pg_temp.evs_loc(p_loc text) returns bigint language sql stable security definer set search_path = '' as $f$
  select count(*) from public.outbox_events e where e.location_id = pg_temp.id(p_loc) and e.type like 'booking.%' $f$;
grant execute on function pg_temp.evs_loc(text) to public;
-- feed_n: p_n events '<prefix>1'.. starting 24 hours ahead, 3 hours apart, on p_space.
create function pg_temp.feed_n(p_prefix text, p_n integer, p_space text, p_from numeric default 24) returns jsonb language sql stable as $f$
  select coalesce(jsonb_agg(pg_temp.ev(p_prefix || g, p_from + 3 * g, p_from + 3 * g + 1, p_space) order by g), '[]'::jsonb)
  from generate_series(1, p_n) g $f$;
grant execute on function pg_temp.feed_n(text, integer, text, numeric) to public;

-- Spaces: Rink and Ice 2 and Ice 3 at A1, A2 Rink at A2. Sources: the League feed at A1 (Rink, place rule Ice 2), a
-- DaySmart source at A1, and the A2 feed (A2 Rink). Two game task templates at A1.
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id(v.loc), k.id, v.nm
from (values ('rink', 'loc_a1', 'Rink'), ('ice2', 'loc_a1', 'Ice 2'), ('ice3', 'loc_a1', 'Ice 3'), ('a2rink', 'loc_a2', 'A2 Rink')) v (k, loc, nm)
join public.space_kinds k on k.organization_id = pg_temp.id('org_a') and k.key = 'pool';
insert into public.task_templates (id, organization_id, location_id, title, default_priority) values
  (pg_temp.id('tt_nets'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Set up nets', 'high');
select pg_temp.act_as('u_manager_a1');
insert into ids values
  ('btt_nets', public.save_booking_task_template(pg_temp.id('loc_a1'), 'game', pg_temp.id('tt_nets'), 'before_start', 45)),
  ('src', public.save_import_source(null, pg_temp.id('loc_a1'), 'League', 'ical_feed', pg_temp.id('rink'))),
  ('ds', public.save_import_source(null, pg_temp.id('loc_a1'), 'DaySmart', 'daysmart'));
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'https://Calendar.Example.com/league/T0ken-abc.ics?k=Q1w2e3')), '',
  'manager A1 sets up the League feed');
select is(pg_temp.v(format('public.set_import_source_secret(%L, null, %L, %L)', pg_temp.gid('ds'), 'dskey-4242', 'dssecret-9876')), '',
  'and a DaySmart source with its key');
insert into ids values ('pr_ice2', public.save_import_place_rule(null, pg_temp.gid('src'), 'exact', 'Ice 2', pg_temp.id('ice2')));
select pg_temp.act_as('u_orgadmin_a');
insert into ids values ('src2', public.save_import_source(null, pg_temp.id('loc_a2'), 'A2 feed', 'ical_feed', pg_temp.id('a2rink')));
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src2'), 'https://calendar.example.com/a2.ics')), '',
  'org admin A sets up a feed at A2');

-- ===========================================================================
-- R1: at most N upcoming bookings per source (N = 3 here)
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.set_cap(3);
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.keep('cap_run', pg_temp.sync('src', pg_temp.feed_n('f', 5, 'rink')))), 'ok 3/0/0/2/0', 'cap 3: five new upcoming events, three imported, two skipped');
select is((pg_temp.run_of('cap_run')).warnings, array['This source holds the most upcoming bookings it can (3). 2 new ones were skipped.'],
  'the run says why in a warning');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.feed_n('f', 3, 'rink') || jsonb_build_array(pg_temp.ev('p1', -48, -47, 'rink')))), 'ok 1/0/0/0/0',
  'a booking in the past takes no place under the cap');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.feed_n('n', 3, 'rink', 60) || jsonb_build_array(pg_temp.ev('p1', -48, -47, 'rink')))), 'ok 3/0/3/0/0',
  'a re-keyed feed on a full source converges: the three old ones are removed, the three new ones imported');
select is(pg_temp.fut('src'), 3::bigint, 'the source still holds 3 upcoming bookings');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.feed_n('n', 3, 'rink', 60) || pg_temp.feed_n('x', 2, 'rink', 200), false)), 'ok 0/0/0/2/0',
  'on an incomplete read a full source skips new events and removes nothing');
select is(pg_temp.fut('src'), 3::bigint, 'still 3');
select pg_temp.act_as('postgres');
select pg_temp.set_cap(5000);

-- ===========================================================================
-- R1: the hourly budget of booking events per location (4 here, at A2)
-- ===========================================================================
select pg_temp.set_budget(4);
select pg_temp.act_as('service_role');
select is(pg_temp.sync('src2', pg_temp.feed_n('b', 5, 'a2rink')) - 'run_id',
  '{"status": "refused", "events_seen": 5, "inserted": 0, "updated": 0, "removed": 0, "skipped": 0, "clashes": 0, "refused_removals": null, "error": "This sync would make too many changes at once. It will try again next hour."}'::jsonb,
  'budget 4: a sync that would emit five booking events is refused');
select pg_temp.act_as('postgres');
select is((pg_temp.ocnt('bookings', format('import_source_id = %L', pg_temp.gid('src2'))), pg_temp.evs_loc('loc_a2'), pg_temp.hour_events('loc_a2'))::text,
  '(0,0,0)', 'nothing was written: no booking, no booking event, nothing counted');
select is(((pg_temp.src('src2')).last_status, (pg_temp.src('src2')).last_refused_removals, (pg_temp.src('src2')).consecutive_failures)::text,
  '(refused,,1)', 'the source records a refusal (not one for removals)');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.vd(format('public.confirm_import_removal(%L, 5)', pg_temp.gid('src2'))), 'ERR 55000 no_refused_removal',
  'a refusal for volume cannot be waived');
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src2', pg_temp.feed_n('b', 4, 'a2rink'))), 'ok 4/0/0/0/0', 'four events fit');
select is(pg_temp.hour_events('loc_a2'), 4, 'and are counted for the hour');
select is(pg_temp.sync('src2', pg_temp.feed_n('b', 5, 'a2rink')) ->> 'status', 'refused', 'one more this hour is refused');
select is(pg_temp.sc(pg_temp.sync('src2', pg_temp.feed_n('b', 4, 'a2rink'))), 'ok 0/0/0/0/0', 'a sync that emits nothing still runs');
select pg_temp.act_as('postgres');
select is(pg_temp.hour_events('loc_a1') > 0 and pg_temp.hour_events('loc_a2') = 4, true, 'each location has its own count');
select pg_temp.set_budget(10000);

-- ===========================================================================
-- R2: a booking moved from the future into the past
-- ===========================================================================
create function pg_temp.base() returns jsonb language sql stable as $f$
  select pg_temp.feed_n('n', 3, 'rink', 60) || jsonb_build_array(pg_temp.ev('p1', -48, -47, 'rink')) $f$;
grant execute on function pg_temp.base() to public;
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.base() || jsonb_build_array(pg_temp.ev('m1', 2, 3, 'rink', 'Game', 'game')))), 'ok 1/0/0/0/0',
  'a game two hours ahead is imported');
insert into ids values ('m1_conf', (pg_temp.ib('m1')).confirmed_event_id);
select is(public.create_booking_tasks(pg_temp.gid('m1_conf')), 1, 'and gets its booking task');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.base() || jsonb_build_array(pg_temp.ev('m1', -3, -2, 'rink', 'Game', 'game', 2)))), 'ok 0/1/0/0/0',
  'the feed moves it into the past');
select pg_temp.act_as('postgres');
insert into ids values ('m1_cancel', pg_temp.evid('booking.cancelled', (pg_temp.ib('m1')).id));
select is((select (e.payload ->> 'imported') || ' ' || (e.payload ->> 'moved_to_past') || ' ' || ((e.payload ->> 'confirmed_event_id')::uuid = pg_temp.gid('m1_conf'))::text
           from public.outbox_events e where e.id = pg_temp.gid('m1_cancel')), 'true true true',
  'one booking.cancelled, imported, moved_to_past, naming its confirmation');
select is(((pg_temp.ib('m1')).status, (pg_temp.ib('m1')).confirmed_event_id)::text, '(confirmed,)',
  'the booking stays confirmed in the past, its confirmation cleared');
insert into public.workflow_rules (organization_id, location_id, name, event_type, task_template_id, enabled)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'On cancel', 'booking.cancelled', pg_temp.id('tt_nets'), true);
update public.workflow_rules set enabled = true where name = 'On cancel';
select is((select r.enabled from public.workflow_rules r where r.name = 'On cancel'), true, 'a workflow rule on booking.cancelled at A1 is on');
select pg_temp.act_as('service_role');
select is(public.cancel_booking_tasks(pg_temp.gid('m1_cancel')), 1, 'cancel_booking_tasks cancels its open task');
select is(public.cancel_booking_tasks(pg_temp.gid('m1_cancel')), 0, 'once');
select is((select count(*) from public.match_workflow_rules(pg_temp.gid('m1_cancel'))), 0::bigint,
  'a workflow rule on booking.cancelled does not treat it as a cancellation');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('tasks', format($$source_event_id = %L and status = 'cancelled'$$, pg_temp.gid('m1_conf'))), 1::bigint, 'the task is cancelled');
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.base() || jsonb_build_array(pg_temp.ev('m1', -3, -2, 'rink', 'Game', 'game', 2)))), 'ok 0/0/0/0/0',
  'the same past booking again changes nothing');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.base() || jsonb_build_array(pg_temp.ev('m1', 5, 6, 'rink', 'Game', 'game', 2)))), 'ok 0/1/0/0/0',
  'moved back into the future');
select pg_temp.act_as('postgres');
select is((pg_temp.evs('booking.confirmed', 'm1'), (pg_temp.ib('m1')).confirmed_event_id is not null
           and (pg_temp.ib('m1')).confirmed_event_id <> pg_temp.gid('m1_conf'))::text, '(2,t)', 'it is confirmed again with a new event');
select pg_temp.act_as('service_role');
select is(public.cancel_booking_tasks(pg_temp.gid('m1_cancel')), 0, 'a late run of the old cancellation finds no open task');

-- ===========================================================================
-- R3: secrets never reach an error text, a warning or the audit log
-- ===========================================================================
insert into ids values ('runf', (public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id')::uuid);
select is(pg_temp.v(format('public.fail_import_run(%L, %L)', pg_temp.gid('runf'),
  'GET HTTPS://calendar.example.com/league/t0ken-abc.ics?k=Q1w2e3 -> calendar.example.com/league/T0ken-abc.ics?k=q1w2e3 (Calendar.Example.com/league/T0ken-abc.ics) 404')), '',
  'the app fails a run with the link in three shapes');
select pg_temp.act_as('postgres');
select is((select r.error from public.schedule_import_runs r where r.id = pg_temp.gid('runf')), 'GET [secret] -> [secret] ([secret]) 404',
  'the link, the link without https:// and its host and path are [secret] (case ignored)');
select is((pg_temp.src('src')).last_error, 'GET [secret] -> [secret] ([secret]) 404', 'and so on the source');
select pg_temp.act_as('service_role');
insert into ids values ('rund', (public.start_import_run(pg_temp.gid('ds'), 'cron') ->> 'run_id')::uuid);
select is(pg_temp.v(format('public.fail_import_run(%L, %L)', pg_temp.gid('rund'), 'auth failed for key dskey-4242 / DSSECRET-9876')), '',
  'the app fails a DaySmart run quoting the key and secret');
select pg_temp.act_as('postgres');
select is((select r.error from public.schedule_import_runs r where r.id = pg_temp.gid('rund')), 'auth failed for key [secret] / [secret]',
  'the key and the secret are [secret]');
select pg_temp.act_as('service_role');
select is(pg_temp.keep('warn_run', public.apply_import_run((public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id')::uuid, pg_temp.base(), pg_temp.t(-168), pg_temp.t(4320),
  true, '{}', 0, '[]', array['could not follow calendar.example.com/league/T0ken-abc.ics'])) ->> 'status', 'ok', 'a sync with a warning that quotes the link');
select pg_temp.act_as('postgres');
select is((pg_temp.run_of('warn_run')).warnings, array['could not follow [secret]'], 'the warning keeps no secret');
select is((select count(*) from public.schedule_import_runs r where lower(r::text) like '%t0ken-abc%' or lower(r::text) like '%dskey-4242%' or lower(r::text) like '%dssecret-9876%')
          + (select count(*) from public.schedule_import_sources s where lower(s::text) like '%t0ken-abc%' or lower(s::text) like '%dskey-4242%' or lower(s::text) like '%dssecret-9876%')
          + (select count(*) from public.audit_log a where lower(a::text) like '%t0ken-abc%' or lower(a::text) like '%dskey-4242%' or lower(a::text) like '%dssecret-9876%')
          + (select count(*) from public.outbox_events e where lower(e::text) like '%t0ken-abc%' or lower(e::text) like '%dskey%' or lower(e::text) like '%dssecret%'),
  0::bigint, 'no run, source, audit row or event holds the link, the key or the secret');
select is((select count(*) from public.audit_log a where a.table_name = 'schedule_import_sources' and a.action = 'update'
             and coalesce(a.new_row ->> 'last_error', '[redacted]') <> '[redacted]'), 0::bigint,
  'the audit log redacts a source''s last_error');
select is((select count(*) from public.audit_log a where a.table_name = 'schedule_import_runs'
             and coalesce(a.new_row ->> 'error', '[redacted]') <> '[redacted]'), 0::bigint, 'and a run''s error');
select is((select count(*) from public.audit_log a where a.table_name = 'schedule_import_runs' and a.new_row ->> 'error' = '[redacted]') > 0, true,
  'the redaction is there (errors were written)');

-- ===========================================================================
-- R4: an archived source forgets its link or key
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('ds'), 'archived')), '', 'manager A1 archives the DaySmart source');
select pg_temp.act_as('postgres');
select is(((select count(*) from private.schedule_import_secrets x where x.source_id = pg_temp.gid('ds')), (pg_temp.src('ds')).secret_masked,
           (pg_temp.src('ds')).secret_updated_at)::text, '(0,,)', 'its key is deleted and no masked key is shown');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('ds'), 'active')), '', 'it is restored');
select pg_temp.act_as('service_role');
select is(public.start_import_run(pg_temp.gid('ds'), 'cron'), '{"status": "no_secret"}'::jsonb, 'and needs its key again before it syncs');
insert into ids values ('run_arch', (public.start_import_run(pg_temp.gid('src2'), 'cron') ->> 'run_id')::uuid);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src2'), 'archived')), '', 'org admin A archives the A2 feed during a sync');
select pg_temp.act_as('postgres');
select is((select row(r.status, r.error)::text from public.schedule_import_runs r where r.id = pg_temp.gid('run_arch')),
  '(failed,"The source was paused or archived during the sync.")', 'the running sync is stopped');
select is(((pg_temp.src('src2')).consecutive_failures, (pg_temp.src('src2')).lock_run_id)::text, '(0,)',
  'not counted as a failure of the source, and no lock is left');
select is(pg_temp.ocnt('bookings', format($$import_source_id = %L and status = 'confirmed' and end_at > now()$$, pg_temp.gid('src2'))), 0::bigint,
  'its upcoming bookings are cancelled');
select is(pg_temp.hour_events('loc_a2'), 8, 'and their four booking.cancelled events count for the hour');

-- ===========================================================================
-- R5: the source row is locked before the run row
-- ===========================================================================
select is((select string_agg(p.proname, ',' order by p.proname) from pg_proc p
           where p.pronamespace = 'public'::regnamespace and p.proname in ('apply_import_run', 'fail_import_run', 'import_run_secret')
             and strpos(p.prosrc, 'from public.schedule_import_sources s where s.id = v_sid for update') between 1
                 and strpos(p.prosrc, 'from public.schedule_import_runs r where r.id = p_run_id for update')),
  'apply_import_run,fail_import_run,import_run_secret', 'apply, fail and secret lock the source before the run (as start_import_run)');

-- ===========================================================================
-- R6: switched off, archived or paused during a sync
-- ===========================================================================
select pg_temp.act_as('service_role');
insert into ids values ('run_off', (public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id')::uuid);
select pg_temp.act_as('postgres');
create temp table f0 as select (pg_temp.src('src')).consecutive_failures as f,
  (select count(*) from public.bookings b where b.import_source_id = pg_temp.gid('src')) as b;
insert into public.location_modules (organization_id, location_id, module_key, enabled)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'facility_schedule', false);
select pg_temp.act_as('service_role');
select is(public.import_run_secret(pg_temp.gid('run_off')), '{"status": "stopped"}'::jsonb,
  'facility_schedule switched off at A1: import_run_secret gives no link and says stopped');
select pg_temp.act_as('postgres');
select is((select row(r.status, r.error)::text from public.schedule_import_runs r where r.id = pg_temp.gid('run_off')),
  '(failed,"Facility schedule was switched off here, or the location was archived, during the sync.")', 'the run is failed in plain words');
select is(((pg_temp.src('src')).consecutive_failures = (select f from f0), (pg_temp.src('src')).lock_run_id)::text, '(t,)',
  'not counted as a failure of the source, and the lock is released');
delete from public.location_modules where location_id = pg_temp.id('loc_a1');
select pg_temp.act_as('service_role');
insert into ids values ('run_off2', (public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id')::uuid);
select is(public.import_run_secret(pg_temp.gid('run_off2')) ->> 'feed_url', 'https://Calendar.Example.com/league/T0ken-abc.ics?k=Q1w2e3', 'switched on again, a sync gets its link');
select pg_temp.act_as('postgres');
insert into public.location_modules (organization_id, location_id, module_key, enabled)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'facility_schedule', false);
select pg_temp.act_as('service_role');
select is(pg_temp.sc(public.apply_import_run(pg_temp.gid('run_off2'), pg_temp.base() || pg_temp.feed_n('z', 2, 'rink', 300), pg_temp.t(-168), pg_temp.t(4320), true)),
  'failed 0/0/0/0/0', 'switched off before the apply: the apply fails');
select pg_temp.act_as('postgres');
select is(((pg_temp.src('src')).consecutive_failures = (select f from f0),
           (select count(*) from public.bookings b where b.import_source_id = pg_temp.gid('src')) = (select b from f0))::text, '(t,t)',
  'writes no booking and is not a failure of the source');
delete from public.location_modules where location_id = pg_temp.id('loc_a1');
select pg_temp.act_as('service_role');
insert into ids values ('run_arch2', (public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id')::uuid);
select pg_temp.act_as('postgres');
update public.locations set archived_at = now() where id = pg_temp.id('loc_a1');
select pg_temp.act_as('service_role');
select is(public.apply_import_run(pg_temp.gid('run_arch2'), pg_temp.base() || pg_temp.feed_n('z', 2, 'rink', 300), pg_temp.t(-168), pg_temp.t(4320), true) ->> 'error',
  'Facility schedule was switched off here, or the location was archived, during the sync.', 'the location archived during the sync: the apply fails');
select pg_temp.act_as('postgres');
update public.locations set archived_at = null where id = pg_temp.id('loc_a1');
select is((pg_temp.src('src')).consecutive_failures = (select f from f0), true, 'not a failure of the source either');
select pg_temp.act_as('service_role');
insert into ids values ('run_pause', (public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id')::uuid);
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'paused')), '', 'manager A1 pauses the feed during a sync');
select pg_temp.act_as('service_role');
select is(public.import_run_secret(pg_temp.gid('run_pause')), '{"status": "stopped"}'::jsonb, 'a paused source''s sync gets no link either');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'active')), '', 'and it is resumed');

-- ===========================================================================
-- R7: the waiver answers the last refusal and goes with any change
-- ===========================================================================
create function pg_temp.waiver() returns integer language sql stable security definer set search_path = '' as $f$
  select s.removal_waiver_max from public.schedule_import_sources s where s.id = pg_temp.gid('src') $f$;
grant execute on function pg_temp.waiver() to public;
create function pg_temp.confirm(p integer) returns text language sql as $f$
  select pg_temp.v(format('public.confirm_import_removal(%L, %s)', pg_temp.gid('src'), p)) $f$;
grant execute on function pg_temp.confirm(integer) to public;
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.base() || pg_temp.feed_n('w', 25, 'rink', 400))), 'ok 25/0/0/0/0', '25 more bookings are imported');
select is(pg_temp.sync('src', pg_temp.base()) ->> 'refused_removals', '25', 'a sync without them is refused: it would remove 25');
select pg_temp.act_as('postgres');
select is(((pg_temp.src('src')).last_status, (pg_temp.src('src')).last_refused_removals)::text, '(refused,25)', 'the source keeps the number');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.vd(format('public.confirm_import_removal(%L, 26)', pg_temp.gid('src'))), 'ERR 22023 removal_waiver_too_big',
  'a waiver for more than the refusal is refused (DETAIL removal_waiver_too_big)');
select is(pg_temp.confirm(26), 'ERR 22023 The last sync would have removed 25 bookings. Confirm 25 or fewer.', 'in plain words');
select is(pg_temp.confirm(25), '', 'a waiver for 25 is recorded');
select is(pg_temp.v(format('public.save_import_source(%L, %L, %L, %L, %L)', pg_temp.gid('src'), pg_temp.id('loc_a1'), 'League', 'ical_feed', pg_temp.id('rink'))),
  pg_temp.gid('src')::text, 'saving the source unchanged');
select is(pg_temp.waiver(), 25, 'keeps the waiver');
select is(pg_temp.v(format('public.save_import_source(%L, %L, %L, %L, %L, null, null, 200)', pg_temp.gid('src'), pg_temp.id('loc_a1'), 'League', 'ical_feed', pg_temp.id('rink'))),
  pg_temp.gid('src')::text, 'changing its window');
select is(pg_temp.waiver(), null, 'clears the waiver');
select is(pg_temp.confirm(25), '', 'confirmed again');
insert into ids values ('kr', public.save_import_kind_rule(null, pg_temp.gid('src'), 'prefix', 'Game', 'game'));
select is(pg_temp.waiver(), null, 'a new kind rule clears it');
select is(pg_temp.confirm(25), '', 'confirmed again');
select is(pg_temp.v(format('public.delete_import_kind_rule(%L)', pg_temp.gid('kr'))), '', 'the kind rule is deleted');
select is(pg_temp.waiver(), null, 'which clears it');
select is(pg_temp.confirm(25), '', 'confirmed again');
insert into ids values ('pr3', public.save_import_place_rule(null, pg_temp.gid('src'), 'exact', 'Ice 3', pg_temp.id('ice3')));
select is(pg_temp.waiver(), null, 'a new place rule clears it');
select is(pg_temp.confirm(25), '', 'confirmed again');
select is(pg_temp.v(format('public.delete_import_place_rule(%L)', pg_temp.gid('pr3'))), '', 'the place rule is deleted');
select is(pg_temp.waiver(), null, 'which clears it');
select is(pg_temp.confirm(25), '', 'confirmed again');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'paused')), '', 'paused');
select is(pg_temp.waiver(), null, 'a status change clears it');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'active')), '', 'resumed');
select is(pg_temp.confirm(25), '', 'confirmed again');
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'https://Calendar.Example.com/league/T0ken-abc.ics?k=Q1w2e3')), '',
  'the link is saved again');
select is(pg_temp.waiver(), null, 'which clears it too');
select is(pg_temp.confirm(25), '', 'confirmed again');
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.base() || pg_temp.feed_n('w', 25, 'rink', 400))), 'ok 0/0/0/0/0', 'a sync that removes nothing ends ok');
select pg_temp.act_as('postgres');
select is((pg_temp.waiver(), (pg_temp.src('src')).last_refused_removals)::text, '(,)', 'and the waiver goes with the refusal it answered');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.confirm(25), 'ERR 55000 The last sync was not held back for removals, so there is nothing to confirm.',
  'with no refusal standing there is nothing to confirm');
select pg_temp.act_as('service_role');
select is(pg_temp.sync('src', pg_temp.base()) ->> 'status', 'refused', 'refused again');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.confirm(25), '', 'confirmed');
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.base())), 'ok 0/0/25/0/0', 'the waiver lets the 25 go');
select is((select count(*) from public.match_workflow_rules(pg_temp.evid('booking.cancelled', (pg_temp.ib('w1')).id))), 1::bigint,
  'a real cancellation still matches the workflow rule on booking.cancelled');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.confirm(25), 'ERR 55000 The last sync was not held back for removals, so there is nothing to confirm.', 'and is used up');

-- ===========================================================================
-- R8: old runs of every source are pruned by the hourly job
-- ===========================================================================
select pg_temp.act_as('postgres');
insert into public.schedule_import_runs (organization_id, location_id, source_id, trigger, status, started_at, finished_at)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('src'), 'cron', 'ok', now() - interval '100 days', now() - interval '100 days'),
       (pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.gid('src2'), 'cron', 'failed', now() - interval '95 days', now() - interval '95 days'),
       (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('ds'), 'cron', 'running', now() - interval '100 days', null),
       (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('ds'), 'cron', 'ok', now() - interval '89 days', now() - interval '89 days');
select pg_temp.act_as('service_role');
select ok((select count(*) from public.import_sources_due(1)) >= 0, 'the hourly job asks which sources are due');
select pg_temp.act_as('postgres');
select is((select string_agg(r.status, ',' order by r.status) from public.schedule_import_runs r where r.started_at < now() - interval '80 days'), 'ok,running',
  'finished runs older than 90 days are gone, of any source (an archived one too); a running one and an 89-day-old one stay');
select is((select count(*) from pg_indexes where schemaname = 'public' and indexname = 'schedule_import_runs_started_idx'), 1::bigint,
  'the prune reads by start time');

-- ===========================================================================
-- R1: an archive cancels at most the cap (2 here) and counts its events
-- ===========================================================================
select pg_temp.set_cap(2);
create temp table h0 as select pg_temp.hour_events('loc_a1') as n, pg_temp.fut('src') as f;
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'archived')), '', 'manager A1 archives the League feed');
select pg_temp.act_as('postgres');
select is((select f from h0) - pg_temp.fut('src'), 2::bigint, 'cap 2: the archive cancels two upcoming bookings');
select is(pg_temp.hour_events('loc_a1') - (select n from h0), 2, 'and counts their two events for the hour');
select pg_temp.set_cap(5000);

select * from finish();
rollback;
