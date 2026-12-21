-- Lane 10 schedule imports (20261224000100_schedule_imports), part 1: sources, links and keys, place and kind rules,
-- the waiver, status changes, by level and across organizations (viewers, editors, org B, a switched-off module); RLS on
-- the four new tables (reads by facility_schedule admins only, no direct writes) and the secrets table that no API role
-- can read; the audit log without a link or a key; the write lock on bookings (a native booking on, or moved onto, an
-- imported space, its parent or child; any native write to an imported booking); the write limit.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(134);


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

-- Spaces of this file. A1: Rink with Rink Half under it (the League feed imports into Rink), Hall with Hall Court under
-- it (a place rule maps onto Hall Court), Field (a native booking), Field 2 (free), Pond (free). B1: B Rink.
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id(v.k), pg_temp.id(v.org), pg_temp.id(v.loc), k.id, v.nm
from (values ('rink', 'org_a', 'loc_a1', 'Rink'), ('hall', 'org_a', 'loc_a1', 'Hall'), ('field', 'org_a', 'loc_a1', 'Field'),
             ('field2', 'org_a', 'loc_a1', 'Field 2'), ('pond', 'org_a', 'loc_a1', 'Pond'), ('rink_b', 'org_b', 'loc_b1', 'B Rink')) v (k, org, loc, nm)
join public.space_kinds k on k.organization_id = pg_temp.id(v.org) and k.key = 'pool';
insert into public.spaces (id, organization_id, location_id, space_kind_id, parent_space_id, name)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, pg_temp.id(v.parent), v.nm
from (values ('rink_half', 'rink', 'Rink Half'), ('hall_court', 'hall', 'Hall Court')) v (k, parent, nm)
join public.space_kinds k on k.organization_id = pg_temp.id('org_a') and k.key = 'pool';

-- ===========================================================================
-- Sources: save_import_source
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.bk('field', 'Field practice', 24, 25)), '^[0-9a-f-]{36}$', 'manager A1 books Field (a native booking)');
insert into ids values ('src', public.save_import_source(null, pg_temp.id('loc_a1'), 'League', 'ical_feed', pg_temp.id('rink'), 'game'));
select ok(pg_temp.gid('src') is not null, 'manager A1 (facility_schedule admin) adds a calendar feed source into Rink');
select is((select row(s.status, s.provider, s.default_kind, s.window_past_days, s.window_future_days, s.secret_masked)::text
           from public.schedule_import_sources s where s.id = pg_temp.gid('src')),
  '(active,ical_feed,game,7,180,)', 'it is active, with a 7-day look back and 180-day look ahead, and no link yet');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), ' league ', 'ical_feed')$$),
  'ERR 22023 a source with that name already exists here', 'a second source with the same name (case and spaces ignored) is refused');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'Active', 'activenet')$$),
  'ERR 22023 ACTIVE Net is not available yet', 'ACTIVE Net is refused for now');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'Other', 'ftp')$$),
  'ERR 22023 choose where the schedule comes from', 'an unknown kind of source is refused');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), '', 'file')$$),
  'ERR 22023 a name needs 1 to 100 characters', 'an empty name is refused');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'Back', 'file', null, null, 32)$$),
  'ERR 22023 look back 0 to 31 days', 'a look back over 31 days is refused');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'Ahead', 'file', null, null, 7, 401)$$),
  'ERR 22023 look ahead 1 to 400 days', 'a look ahead over 400 days is refused');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'Kind', 'file', null, 'party')$$),
  'ERR 22023 choose a kind of booking', 'an unknown default kind is refused');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'Co', 'ical_feed', null, null, null, null, 'acme')$$),
  'ERR 22023 a DaySmart company is only for DaySmart sources', 'a DaySmart company on a feed source is refused');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'Elsewhere', 'file', pg_temp.id('space_a2'))$$),
  'ERR 22023 unknown space at this location', 'a default space of another location is refused');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'On field', 'file', pg_temp.id('field'))$$),
  'ERR 23514 Field has 1 booking made here. Cancel or move them first.', 'a default space with a future native booking is refused');
select is(pg_temp.vd($$public.save_import_source(null, pg_temp.id('loc_a1'), 'On field', 'file', pg_temp.id('field'))$$),
  'ERR 23514 native_bookings_on_space', 'with DETAIL native_bookings_on_space');
select is(pg_temp.v(format('public.save_import_source(%L, %L, %L, %L)', pg_temp.gid('src'), pg_temp.id('loc_a1'), 'League', 'file')),
  'ERR 22023 the kind of source cannot change', 'a source cannot change its kind');
select is(pg_temp.v(format('public.save_import_source(%L, %L, %L, %L, %L, %L, 3, 90)', pg_temp.gid('src'), pg_temp.id('loc_a1'),
                           'League feed', 'ical_feed', pg_temp.id('rink'), 'game')), pg_temp.gid('src')::text,
  'it can be renamed and its window changed');
select is((select row(s.name, s.window_past_days, s.window_future_days)::text from public.schedule_import_sources s where s.id = pg_temp.gid('src')),
  '("League feed",3,90)', 'and it is');

-- ===========================================================================
-- Links and keys: set_import_source_secret (never returned, never audited)
-- ===========================================================================
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'http://calendar.example.com/x.ics')),
  'ERR 22023 the link must start with https://', 'an http link is refused');
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'https://me:pw@calendar.example.com/x.ics')),
  'ERR 22023 the link cannot hold a user name or password', 'a link with a user name and password is refused');
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'https://calendar.example.com/a b.ics')),
  'ERR 22023 the link cannot contain spaces', 'a link with a space is refused');
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'https:///x.ics')),
  'ERR 22023 the link has no address', 'a link with no address is refused');
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'https://x.example.com/' || repeat('a', 2000))),
  'ERR 22023 the link is at most 2,000 characters', 'a link over 2,000 characters is refused');
select is(pg_temp.v(format('public.set_import_source_secret(%L)', pg_temp.gid('src'))),
  'ERR 22023 add the calendar link', 'no link is refused');
select is(pg_temp.v(format('public.set_import_source_secret(%L, null, %L, %L)', pg_temp.gid('src'), 'k', 's')),
  'ERR 22023 a calendar feed takes a link only', 'a key on a feed source is refused');
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'https://Calendar.Example.com/feeds/s3cr3tt0ken.ics')),
  '', 'a good link is stored');
select is((select s.secret_masked from public.schedule_import_sources s where s.id = pg_temp.gid('src')),
  'https://calendar.example.com/….ics', 'the source shows the masked link only');
select ok((select s.secret_updated_at is not null from public.schedule_import_sources s where s.id = pg_temp.gid('src')), 'and when it was set');
select pg_temp.act_as('postgres');
select is((select count(*) from public.schedule_import_sources s where s::text like '%s3cr3tt0ken%'), 0::bigint,
  'no column of the source holds the link');
select is((select count(*) from public.audit_log a where a::text like '%s3cr3tt0ken%'), 0::bigint, 'the audit log never holds the link');
select is((select count(*) from public.audit_log a where a.table_name = 'schedule_import_sources' and a.row_id = pg_temp.gid('src')::text) > 0, true,
  'the source itself is audited');
select is((select count(*) from public.audit_log a where a.table_name = 'schedule_import_secrets'), 0::bigint, 'the secrets table is never audited');
select is((select count(*) from public.outbox_events e where e::text like '%s3cr3tt0ken%'), 0::bigint, 'no event holds the link');
select is((select feed_url from private.schedule_import_secrets where source_id = pg_temp.gid('src')),
  'https://Calendar.Example.com/feeds/s3cr3tt0ken.ics', 'the link itself is kept in private.schedule_import_secrets');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.try('select * from private.schedule_import_secrets'), '42501', 'the admin cannot read the secrets table');
select pg_temp.act_as('u_platform');
select is(pg_temp.try('select * from private.schedule_import_secrets'), '42501', 'nor can a platform admin');
select pg_temp.act_as('anon');
select is(pg_temp.try('select * from private.schedule_import_secrets'), '42501', 'nor anon');
select pg_temp.act_as('service_role');
select is(pg_temp.try('select * from private.schedule_import_secrets'), '42501', 'nor the server key (only import_run_secret reads it, during a run)');
select is(pg_temp.try('select * from public.schedule_import_sources'), '42501', 'the server key reads no source table directly either');
select is(pg_temp.v(format('public.import_run_secret(%L)', gen_random_uuid())), 'ERR 55000 this import run is not running',
  'import_run_secret refuses a run that is not running');

-- file and DaySmart sources
select pg_temp.act_as('u_manager_a1');
insert into ids values ('file', public.save_import_source(null, pg_temp.id('loc_a1'), 'Uploads', 'file', pg_temp.id('pond')));
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('file'), 'https://x.example.com/a.ics')),
  'ERR 22023 a file source has no link or key', 'a file source takes no link');
insert into ids values ('ds', public.save_import_source(null, pg_temp.id('loc_a1'), 'DaySmart', 'daysmart', null, null, null, null, 'acme'));
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('ds'), 'https://x.example.com/a.ics')),
  'ERR 22023 DaySmart takes a key and a secret, not a link', 'a DaySmart source takes no link');
select is(pg_temp.v(format('public.set_import_source_secret(%L, null, %L)', pg_temp.gid('ds'), 'key-only')),
  'ERR 22023 enter the DaySmart key and secret', 'a key without a secret is refused');
select is(pg_temp.v(format('public.set_import_source_secret(%L, null, %L, %L)', pg_temp.gid('ds'), 'dskey-0042', 'dssecret-xyz')), '',
  'a DaySmart key and secret are stored');
select is((select s.secret_masked from public.schedule_import_sources s where s.id = pg_temp.gid('ds')), 'DaySmart key …42',
  'the source shows the last two characters of the key only');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log a where a::text like '%dssecret-xyz%' or a::text like '%dskey-0042%'), 0::bigint,
  'the audit log never holds the key or the secret');

-- ===========================================================================
-- Place and kind rules
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
insert into ids values ('pr', public.save_import_place_rule(null, pg_temp.gid('src'), 'contains', 'Court', pg_temp.id('hall_court'), 200));
select ok(pg_temp.gid('pr') is not null, 'a place rule maps "Court" onto Hall Court');
select is(pg_temp.v(format('public.save_import_place_rule(null, %L, %L, %L, %L)', pg_temp.gid('src'), 'contains', ' court ', pg_temp.id('rink'))),
  'ERR 22023 a rule like that already exists', 'the same match and pattern again (case and spaces ignored) is refused');
select is(pg_temp.v(format('public.save_import_place_rule(null, %L, %L, %L, %L)', pg_temp.gid('src'), 'regex', 'x', pg_temp.id('rink'))),
  'ERR 22023 choose is, starts with or contains', 'an unknown match type (no regex) is refused');
select is(pg_temp.v(format('public.save_import_place_rule(null, %L, %L, %L, %L)', pg_temp.gid('src'), 'exact', '  ', pg_temp.id('rink'))),
  'ERR 22023 a pattern needs 1 to 200 characters', 'an empty pattern is refused');
select is(pg_temp.v(format('public.save_import_place_rule(null, %L, %L, %L, %L, 1001)', pg_temp.gid('src'), 'exact', 'x', pg_temp.id('rink'))),
  'ERR 22023 the priority is 0 to 1000', 'a priority over 1000 is refused');
select is(pg_temp.v(format('public.save_import_place_rule(null, %L, %L, %L, %L)', pg_temp.gid('src'), 'exact', 'B', pg_temp.id('rink_b'))),
  'ERR 22023 unknown space at this location', 'a space of another organization is refused');
select is(pg_temp.v(format('public.save_import_place_rule(null, %L, %L, %L, %L)', pg_temp.gid('src'), 'exact', 'Field', pg_temp.id('field'))),
  'ERR 23514 Field has 1 booking made here. Cancel or move them first.', 'a rule onto a space with future native bookings is refused');
select is(pg_temp.v(format('public.save_import_place_rule(%L, %L, %L, %L, %L)', pg_temp.gid('pr'), pg_temp.gid('src'), 'exact', 'Field', pg_temp.id('field'))),
  'ERR 23514 Field has 1 booking made here. Cancel or move them first.', 'so is moving a rule onto it');
insert into ids values ('kr', public.save_import_kind_rule(null, pg_temp.gid('src'), 'prefix', 'Practice', 'practice'));
select ok(pg_temp.gid('kr') is not null, 'a kind rule maps titles starting with "Practice" to practices');
select is(pg_temp.v(format('public.save_import_kind_rule(null, %L, %L, %L, %L)', pg_temp.gid('src'), 'prefix', 'Party', 'party')),
  'ERR 22023 choose a kind of booking', 'an unknown kind is refused');
select is(pg_temp.v(format('public.save_import_kind_rule(%L, %L, %L, %L, %L, 5)', pg_temp.gid('kr'), pg_temp.gid('src'), 'prefix', 'Practice', 'program')),
  pg_temp.gid('kr')::text, 'a kind rule can be changed');
select is(pg_temp.v(format('public.delete_import_kind_rule(%L)', pg_temp.gid('kr'))), '', 'and deleted');
select is(pg_temp.ocnt('schedule_import_kind_rules', format('id = %L', pg_temp.gid('kr'))), 0::bigint, 'it is gone');
select is(pg_temp.v(format('public.confirm_import_removal(%L, 0)', pg_temp.gid('src'))),
  'ERR 22023 choose how many bookings may be removed (1 to 5,000)', 'a waiver of 0 bookings is refused');
-- 20261224000200 R7: a waiver answers a refused sync only (670 covers the waiver itself).
select is(pg_temp.vd(format('public.confirm_import_removal(%L, 40)', pg_temp.gid('src'))), 'ERR 55000 no_refused_removal',
  'with no refused sync there is nothing to confirm');
select is((select row(s.removal_waiver_max, s.removal_waiver_person_id, s.removal_waiver_expires_at)::text
           from public.schedule_import_sources s where s.id = pg_temp.gid('src')), '(,,)',
  'and no waiver is recorded');

-- ===========================================================================
-- Who may: viewers, editors, other organizations, a switched-off module
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('schedule_import_sources'), 0::bigint, 'staff A1 (facility_schedule view) reads no sources');
select is(pg_temp.cnt('schedule_import_place_rules'), 0::bigint, 'nor place rules');
select is(pg_temp.cnt('schedule_import_runs'), 0::bigint, 'nor runs');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'Staff', 'file')$$), 'ERR 42501 not allowed', 'staff A1 cannot add a source');
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'https://evil.example.com/x.ics')), 'ERR 42501 not allowed',
  'nor change its link');
select is(pg_temp.v(format('public.start_import_run(%L, %L)', pg_temp.gid('src'), 'manual')), 'ERR 42501 not allowed', 'nor start a sync');
select is(pg_temp.v(format('public.confirm_import_removal(%L, 5)', pg_temp.gid('src'))), 'ERR 42501 not allowed', 'nor confirm a removal');
select is(pg_temp.v(format('(select count(*) from public.import_schedule_status(%L))', pg_temp.id('loc_a1'))), '3',
  'but staff A1 (view) reads the sync status of the three sources at A1 (the banner)');
select is((select string_agg(x.name || ':' || x.provider || ':' || x.stale, ', ' order by x.name) from public.import_schedule_status(pg_temp.id('loc_a1')) x),
  'DaySmart:daysmart:true, League feed:ical_feed:true, Uploads:file:false', 'feed and DaySmart sources never synced are stale; a file source never is');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'facility_schedule', 'edit');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('schedule_import_sources'), 0::bigint, 'staff A1 with facility_schedule edit still reads no sources');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'Editor', 'file')$$), 'ERR 42501 not allowed', 'nor adds one');
select is(pg_temp.v(format('public.save_import_place_rule(null, %L, %L, %L, %L)', pg_temp.gid('src'), 'exact', 'Ed', pg_temp.id('pond'))),
  'ERR 42501 not allowed', 'nor a place rule');
select is(pg_temp.v(format('public.delete_import_place_rule(%L)', pg_temp.gid('pr'))), 'ERR 42501 not allowed', 'nor deletes one');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'paused')), 'ERR 42501 not allowed', 'nor pauses a source');

select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('schedule_import_sources', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint, 'org admin B reads no source of org A');
select is(pg_temp.cnt('schedule_import_runs', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint, 'nor its runs');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'Intruder', 'file')$$), 'ERR 42501 not allowed',
  'org admin B cannot add a source at A1');
select is(pg_temp.v(format('public.save_import_source(%L, %L, %L, %L)', pg_temp.gid('src'), pg_temp.id('loc_b1'), 'Stolen', 'ical_feed')),
  'ERR 42501 not allowed', 'nor move an org A source to B1 by its id');
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'https://evil.example.com/x.ics')), 'ERR 42501 not allowed',
  'nor change its link');
select is(pg_temp.v(format('public.save_import_kind_rule(null, %L, %L, %L, %L)', pg_temp.gid('src'), 'exact', 'X', 'game')), 'ERR 42501 not allowed',
  'nor add a rule to it');
select is(pg_temp.v(format('public.start_import_run(%L, %L)', pg_temp.gid('src'), 'manual')), 'ERR 42501 not allowed', 'nor start its sync');
select is(pg_temp.v(format('public.confirm_import_removal(%L, 5)', pg_temp.gid('src'))), 'ERR 42501 not allowed', 'nor confirm a removal');
select is(pg_temp.v(format('(select count(*) from public.import_schedule_status(%L))', pg_temp.id('loc_a1'))), 'ERR 42501 not allowed',
  'nor read the sync status at A1');
insert into ids values ('src_b', public.save_import_source(null, pg_temp.id('loc_b1'), 'B feed', 'file'));
select is(pg_temp.v(format('public.save_import_place_rule(null, %L, %L, %L, %L)', pg_temp.gid('src_b'), 'exact', 'A space', pg_temp.id('rink'))),
  'ERR 22023 unknown space at this location', 'org admin B''s own source cannot map onto an org A space');

select pg_temp.act_as('postgres');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'facility_schedule', false);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('schedule_import_sources', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint,
  'with facility_schedule off at A1 even the org admin reads no source there');
select is(pg_temp.v($$public.save_import_source(null, pg_temp.id('loc_a1'), 'Off', 'file')$$), 'ERR 42501 not allowed', 'nor adds one');
select is(pg_temp.v(format('public.start_import_run(%L, %L)', pg_temp.gid('src'), 'manual')), 'ERR 42501 not allowed', 'nor starts a sync');
select is(pg_temp.v(format('(select count(*) from public.import_schedule_status(%L))', pg_temp.id('loc_a1'))), 'ERR 42501 not allowed',
  'nor reads the sync status');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1');

-- RLS: reads only, and only for facility_schedule admins
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('schedule_import_sources', format('location_id = %L', pg_temp.id('loc_a1'))), 3::bigint,
  'the org admin reads the three sources at A1');
select is(pg_temp.cnt('schedule_import_place_rules', format('source_id = %L', pg_temp.gid('src'))), 1::bigint, 'and the place rule');
select is(pg_temp.try(format($$insert into public.schedule_import_sources (organization_id, location_id, name, provider) values (%L, %L, 'Direct', 'file')$$,
                             pg_temp.id('org_a'), pg_temp.id('loc_a1'))), '42501', 'but cannot insert a source directly');
select is(pg_temp.try(format($$update public.schedule_import_sources set name = 'Direct' where id = %L$$, pg_temp.gid('src'))), '42501',
  'nor update one');
select is(pg_temp.try(format($$delete from public.schedule_import_place_rules where id = %L$$, pg_temp.gid('pr'))), '42501', 'nor delete a rule');
select is(pg_temp.try(format($$insert into public.schedule_import_runs (organization_id, location_id, source_id, trigger) values (%L, %L, %L, 'cron')$$,
                             pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('src'))), '42501', 'nor write a run');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.cnt('schedule_import_sources', format('location_id = %L', pg_temp.id('loc_a1'))), 3::bigint, 'the A1 location admin reads them too');
select is(pg_temp.cnt('schedule_import_sources', format('id = %L', pg_temp.gid('src_b'))), 0::bigint, 'but not org B''s source');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('schedule_import_sources'), 0::bigint, 'staff A2 reads none');
select pg_temp.act_as('anon');
select is(pg_temp.cnt('schedule_import_sources'), -1::bigint, 'anon has no privilege on sources');
select is(pg_temp.cnt('schedule_import_runs'), -1::bigint, 'nor on runs');

-- ===========================================================================
-- The write lock on bookings
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.bk('rink', 'Native on rink', 30, 31)), 'ERR 42501 Rink gets its schedule from League feed. Book it there.',
  'a native booking on the space a source imports into is refused');
select is(pg_temp.vd(pg_temp.bk('rink', 'Native on rink', 30, 31)), 'ERR 42501 imported_space', 'with DETAIL imported_space');
select is(pg_temp.v(pg_temp.bk('rink_half', 'Native on half', 30, 31)), 'ERR 42501 Rink Half gets its schedule from League feed. Book it there.',
  'so is one on a child of that space');
select is(pg_temp.v(pg_temp.bk('hall', 'Native on hall', 30, 31)), 'ERR 42501 Hall gets its schedule from League feed. Book it there.',
  'and one on the parent of a place rule''s space');
select is(pg_temp.v(pg_temp.bk('hall_court', 'Native on court', 30, 31)), 'ERR 42501 Hall Court gets its schedule from League feed. Book it there.',
  'and one on the place rule''s space itself');
select is(pg_temp.v(format($$public.create_booking_series(%L, %L, 'Weekly rink', 'practice', array[1,2,3,4,5,6,7], '10:00', 60, current_date + 1, current_date + 14, %L, p_skip_conflicts => true)$$,
                           pg_temp.id('loc_a1'), pg_temp.id('rink'), gen_random_uuid())),
  'ERR 42501 Rink gets its schedule from League feed. Book it there.', 'a weekly booking on it is refused, even skipping clashes');
insert into ids values ('f2', public.create_booking(pg_temp.id('loc_a1'), pg_temp.id('field2'), 'On field 2', 'practice', pg_temp.t(40), pg_temp.t(41), gen_random_uuid()));
select is(pg_temp.v(format('public.update_booking(%L, %L, %L, %L, %L, 0, 0, null, null)', pg_temp.gid('f2'), pg_temp.id('rink'), 'On field 2',
                           pg_temp.t(40), pg_temp.t(41))),
  'ERR 42501 Rink gets its schedule from League feed. Book it there.', 'moving a native booking onto it is refused');
select is(pg_temp.v(format('public.update_booking(%L, %L, %L, %L, %L, 0, 0, null, null)', pg_temp.gid('f2'), pg_temp.id('field2'), 'Renamed',
                           pg_temp.t(40), pg_temp.t(42))), '', 'a native booking elsewhere is changed as before');
select is(pg_temp.v(pg_temp.bk('pond', 'Native on pond', 30, 31)), 'ERR 42501 Pond gets its schedule from Uploads. Book it there.',
  'a file source locks its default space too');

-- an imported booking: one sync of the feed
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', jsonb_build_array(pg_temp.ev('game-1', 48, 50, 'rink', 'Game: Hawks v Owls')))), 'ok 1/0/0/0/0',
  'a sync of the feed imports one game');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.update_booking(%L, %L, %L, %L, %L, 0, 0, null, null)', (pg_temp.ib('game-1')).id, pg_temp.id('rink'), 'Changed',
                           pg_temp.t(48), pg_temp.t(50))),
  'ERR 42501 This booking comes from an outside schedule. Change it there.', 'update_booking refuses an imported booking');
select is(pg_temp.vd(format('public.update_booking(%L, %L, %L, %L, %L, 0, 0, null, null)', (pg_temp.ib('game-1')).id, pg_temp.id('rink'), 'Changed',
                            pg_temp.t(48), pg_temp.t(50))), 'ERR 42501 imported_booking', 'with DETAIL imported_booking');
select is(pg_temp.v(format('public.cancel_booking(%L)', (pg_temp.ib('game-1')).id)),
  'ERR 42501 This booking comes from an outside schedule. Change it there.', 'cancel_booking refuses it too');
select pg_temp.act_as('postgres');
select is(pg_temp.try(format($$update public.bookings set title = 'Owner' where id = %L$$, (pg_temp.ib('game-1')).id)), '42501',
  'even the owner cannot write an imported booking outside a sync');
select is(pg_temp.try(format($$insert into public.bookings (organization_id, location_id, space_id, title, kind, start_at, end_at, source, import_source_id, import_uid, import_occurrence_start)
                              values (%L, %L, %L, 'Forged', 'game', %L, %L, 'imported', %L, 'forged', %L)$$,
                             pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rink'), pg_temp.t(60), pg_temp.t(61), pg_temp.gid('src'), pg_temp.t(60))),
  '42501', 'nor forge one');
select is(((pg_temp.ib('game-1')).title, (pg_temp.ib('game-1')).status)::text, '("Game: Hawks v Owls",confirmed)', 'the imported booking is unchanged');

-- ===========================================================================
-- Status: paused, archived, restored; at most 10 per location
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'stopped')),
  'ERR 22023 choose active, paused or archived', 'an unknown status is refused');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'paused')), '', 'manager A1 pauses the feed');
select is(pg_temp.v(pg_temp.bk('rink', 'Native on rink', 30, 31)), 'ERR 42501 Rink gets its schedule from League feed. Book it there.',
  'a paused source still holds its spaces');
select pg_temp.act_as('service_role');
select is(pg_temp.sync('src', '[]'::jsonb) ->> 'status', 'inactive', 'and does not sync');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'archived')), '', 'manager A1 archives the feed');
select is(((pg_temp.ib('game-1')).status)::text, 'cancelled', 'its future imported booking is cancelled');
select is(pg_temp.holds('game-1'), 0::bigint, 'and holds nothing');
select is(pg_temp.evs('booking.cancelled', 'game-1'), 1::bigint, 'with one booking.cancelled');
select pg_temp.act_as('postgres');
select is((select (e.payload ->> 'imported') || ' ' || (e.payload ? 'title')::text from public.outbox_events e
           where e.type = 'booking.cancelled' and e.entity_id = (pg_temp.ib('game-1')).id), 'true false',
  'marked imported, with no title');
select pg_temp.act_as('u_manager_a1');
select is(((pg_temp.src('src')).archived_at is not null and (pg_temp.src('src')).removal_waiver_max is null), true,
  'the source is archived and its waiver cleared');
select matches(pg_temp.v(pg_temp.bk('rink', 'Native on rink', 30, 31)), '^[0-9a-f-]{36}$', 'Rink takes native bookings again');
select matches(pg_temp.v(format('public.save_import_source(null, %L, %L, %L)', pg_temp.id('loc_a1'), 'League feed', 'file')), '^[0-9a-f-]{36}$',
  'an archived source''s name is free again');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'active')),
  'ERR 23514 Rink has 1 booking made here. Cancel or move them first.', 'restoring it while Rink has a native booking is refused');
select is(pg_temp.v(format('public.save_import_source(%L, %L, %L, %L)', pg_temp.gid('src'), pg_temp.id('loc_a1'), 'Again', 'ical_feed')),
  'ERR 22023 this source is archived', 'an archived source cannot be changed');
select pg_temp.act_as('postgres');
insert into public.schedule_import_sources (organization_id, location_id, name, provider)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Extra ' || g, 'file' from generate_series(1, 7) g;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.save_import_source(null, %L, %L, %L)', pg_temp.id('loc_a1'), 'Eleventh', 'file')),
  'ERR 23514 a location has at most 10 schedule sources', 'an eleventh source at a location is refused');
select is(pg_temp.vd(format('public.save_import_source(null, %L, %L, %L)', pg_temp.id('loc_a1'), 'Eleventh', 'file')),
  'ERR 23514 too_many_import_sources', 'with DETAIL too_many_import_sources');

-- write limits: schedule_import_admin
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_manager_a1');
select is((select count(*) from generate_series(1, 120) g
           where pg_temp.v(format('public.save_import_source(%L, %L, %L, %L)', pg_temp.gid('ds'), pg_temp.id('loc_a1'), 'DaySmart', 'daysmart')) like 'ERR%'),
  0::bigint, '120 source changes in 10 minutes pass');
select is(pg_temp.v(format('public.save_import_source(%L, %L, %L, %L)', pg_temp.gid('ds'), pg_temp.id('loc_a1'), 'DaySmart', 'daysmart')),
  'ERR PT429 slow down', 'the next one is refused (PT429)');

select * from finish();
rollback;
