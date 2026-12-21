-- Lane 10 schedule imports (20261224000100_schedule_imports), part 2: start_import_run, import_run_secret,
-- apply_import_run and fail_import_run. Insert, update, a move that places the holds again, clashes flagged and not
-- refused, an incomplete read that removes nothing, unreadable uids that are kept, the past never touched or announced,
-- removal and revival, skipped and cut events, the empty-feed refusal, the 5,000-event cap, a finished run's stored
-- answer, a plain error without the link, and organizations kept apart.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(78);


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

-- Spaces of this file at A1: Rink with Rink Half under it, and Ice 2. The League feed imports into Rink (its default
-- space), Rink Half and Ice 2 (place rules). B1: B Rink, for org B's own feed.
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id(v.k), pg_temp.id(v.org), pg_temp.id(v.loc), k.id, v.nm
from (values ('rink', 'org_a', 'loc_a1', 'Rink'), ('ice2', 'org_a', 'loc_a1', 'Ice 2'), ('rink_b', 'org_b', 'loc_b1', 'B Rink')) v (k, org, loc, nm)
join public.space_kinds k on k.organization_id = pg_temp.id(v.org) and k.key = 'pool';
insert into public.spaces (id, organization_id, location_id, space_kind_id, parent_space_id, name)
select pg_temp.id('rink_half'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, pg_temp.id('rink'), 'Rink Half'
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'pool';

select pg_temp.act_as('u_manager_a1');
insert into ids values ('src', public.save_import_source(null, pg_temp.id('loc_a1'), 'League', 'ical_feed', pg_temp.id('rink')));
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'https://calendar.example.com/league/t0ken.ics')), '',
  'manager A1 sets up the League feed into Rink, with place rules onto Ice 2 and Rink Half');
insert into ids values ('pr_ice2', public.save_import_place_rule(null, pg_temp.gid('src'), 'exact', 'Ice 2', pg_temp.id('ice2'))),
                       ('pr_half', public.save_import_place_rule(null, pg_temp.gid('src'), 'prefix', 'Half', pg_temp.id('rink_half')));
select pg_temp.act_as('u_orgadmin_b');
insert into ids values ('src_b', public.save_import_source(null, pg_temp.id('loc_b1'), 'B League', 'ical_feed', pg_temp.id('rink_b')));
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src_b'), 'https://calendar.example.com/b/t0ken.ics')), '',
  'org admin B sets up a feed into B Rink');

-- ===========================================================================
-- start_import_run and import_run_secret
-- ===========================================================================
select pg_temp.act_as('service_role');
insert into ids values ('run1', (public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id')::uuid);
select ok(pg_temp.gid('run1') is not null, 'the server key starts a cron sync of the feed');
select is(public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'status', 'locked', 'a second start while it runs is locked');
select cmp_ok((public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'retry_after_seconds')::int, '>', 500, 'and says when to try again');
select is(public.start_import_run(gen_random_uuid(), 'cron') ->> 'status', 'not_found', 'an unknown source is not found');
select is(pg_temp.v(format('public.start_import_run(%L, %L)', pg_temp.gid('src'), 'manual')), 'ERR 42501 not allowed',
  'the server key may start cron syncs only');
select is(public.import_run_secret(pg_temp.gid('run1')), '{"feed_url": "https://calendar.example.com/league/t0ken.ics"}'::jsonb,
  'while the run holds the lock, import_run_secret gives the link');
select is(pg_temp.v(format('public.apply_import_run(%L, %L::jsonb, %L, %L, true)', pg_temp.gid('run1'), '[]', pg_temp.t(10), pg_temp.t(5))),
  'ERR 22023 invalid window', 'a window that ends before it starts is refused');
select is(pg_temp.v(format('public.apply_import_run(%L, %L::jsonb, %L, %L, true)', pg_temp.gid('run1'), '{}', pg_temp.t(-168), pg_temp.t(4320))),
  'ERR 22023 events must be a list', 'events that are not a list are refused');

-- ===========================================================================
-- Insert
-- ===========================================================================
select is(pg_temp.sc(public.apply_import_run(pg_temp.gid('run1'),
  jsonb_build_array(pg_temp.ev('g1', 24, 26, 'rink', 'Game: Hawks v Owls', 'game', p_place => 'Main Rink'),
                    pg_temp.ev('g2', 30, 31, 'ice2', 'Practice', null, p_place => 'Ice 2'),
                    pg_temp.ev('p1', -48, -47, 'rink', 'Last week')),
  pg_temp.t(-168), pg_temp.t(4320), true)), 'ok 3/0/0/0/0', 'the first apply inserts three bookings');
select is(pg_temp.v(format('public.import_run_secret(%L)', pg_temp.gid('run1'))), 'ERR 55000 this import run is not running',
  'once it finished, import_run_secret refuses');
select pg_temp.act_as('postgres');
select is(pg_temp.v(format($$(select status from public.schedule_import_runs where id = %L)$$, pg_temp.gid('run1'))), 'ok', 'the run finished ok');
select is(((pg_temp.src('src')).lock_run_id is null and (pg_temp.src('src')).last_status = 'ok' and (pg_temp.src('src')).last_synced_at is not null),
  true, 'the lock is released and the source records the success');
select is(((pg_temp.ib('g1')).source, (pg_temp.ib('g1')).created_by_person_id, (pg_temp.ib('g1')).kind, (pg_temp.ib('g1')).title,
           (pg_temp.ib('g1')).import_place, (pg_temp.ib('g1')).import_clash, (pg_temp.ib('g1')).status)::text,
  '(imported,,game,"Game: Hawks v Owls","Main Rink",f,confirmed)', 'g1 is an imported game with no author, its place kept');
select is((pg_temp.ib('g2')).kind, 'other', 'g2 takes the source''s default kind');
select is(pg_temp.holds('g1'), 2::bigint, 'g1 holds Rink and Rink Half (ADR-0006)');
select is(pg_temp.holds('g2'), 1::bigint, 'g2 holds Ice 2');
select is(pg_temp.evs('booking.confirmed', 'g1'), 1::bigint, 'g1 has one booking.confirmed');
insert into ids values ('g2_ev1', (pg_temp.ib('g2')).confirmed_event_id);
select is((pg_temp.ib('g1')).confirmed_event_id, pg_temp.evid('booking.confirmed', (pg_temp.ib('g1')).id),
  'recorded as its confirmation');
select is((select (e.payload ->> 'imported') || ' ' || (e.payload ? 'title')::text || ' ' || (e.payload ? 'place')::text || ' ' || coalesce(e.payload ->> 'actor_person_id', '-')
           from public.outbox_events e where e.type = 'booking.confirmed' and e.entity_id = (pg_temp.ib('g1')).id), 'true false false -',
  'its payload says imported and holds no title, no place and no person');
select is(pg_temp.evs('booking.confirmed', 'p1'), 0::bigint, 'a booking in the past gets no event');
select is((pg_temp.ib('p1')).confirmed_event_id, null, 'nor a confirmation');

-- ===========================================================================
-- Update, move, clash
-- ===========================================================================
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', jsonb_build_array(
    pg_temp.ev('g1', 24, 26, 'rink', 'Game: Hawks v Eagles', 'game', p_place => 'Main Rink'),
    pg_temp.ev('g2', 30, 31, 'ice2', 'Practice', null, p_place => 'Ice 2'),
    pg_temp.ev('p1', -48, -47, 'rink', 'Last week')))), 'ok 0/1/0/0/0', 'a changed title updates one booking');
select pg_temp.act_as('postgres');
select is((pg_temp.ib('g1')).title, 'Game: Hawks v Eagles', 'g1 has its new title');
select is(pg_temp.evs('booking.rescheduled', 'g1') + pg_temp.evs('booking.confirmed', 'g1'), 1::bigint, 'a title change emits nothing new');
select is(pg_temp.holds('g1'), 2::bigint, 'and keeps its holds');

select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', jsonb_build_array(
    pg_temp.ev('g1', 27, 28, 'ice2', 'Game: Hawks v Eagles', 'game', 24, 'Ice 2'),
    pg_temp.ev('g2', 30, 31, 'ice2', 'Practice', null, p_place => 'Ice 2'),
    pg_temp.ev('p1', -48, -47, 'rink', 'Last week')))), 'ok 0/1/0/0/0', 'g1 moves to Ice 2 three hours later (same occurrence)');
select pg_temp.act_as('postgres');
select is(((pg_temp.ib('g1')).space_id = pg_temp.id('ice2') and (pg_temp.ib('g1')).start_at = pg_temp.t(27)), true, 'it is on Ice 2 at the new time');
select is(pg_temp.holds('g1'), 1::bigint, 'its holds are placed again: Ice 2 only');
select is((select count(*) from public.booking_space_holds h where h.booking_id = (pg_temp.ib('g1')).id and h.space_id in (pg_temp.id('rink'), pg_temp.id('rink_half'))),
  0::bigint, 'none left on Rink or Rink Half');
select is(pg_temp.evs('booking.rescheduled', 'g1'), 1::bigint, 'one booking.rescheduled');
select is((select (e.payload ->> 'previous_space_id')::uuid = pg_temp.id('rink') and (e.payload ->> 'imported')::boolean
           from public.outbox_events e where e.type = 'booking.rescheduled' and e.entity_id = (pg_temp.ib('g1')).id), true,
  'with the previous space, marked imported');
select matches(pg_temp.v(pg_temp.bk('rink', 'Native', 24, 26)), '^ERR 42501', 'Rink is still an imported space (no native booking)');

select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', jsonb_build_array(
    pg_temp.ev('g1', 27, 28, 'ice2', 'Game: Hawks v Eagles', 'game', 24, 'Ice 2'),
    pg_temp.ev('g2', 30, 31, 'ice2', 'Practice', null, p_place => 'Ice 2'),
    pg_temp.ev('c1', 30.5, 31.5, 'ice2', 'Overlap'),
    pg_temp.ev('c2', 27.5, 28.5, 'rink_half', 'Half overlap'),
    pg_temp.ev('c3', 27.5, 28.5, 'rink', 'Parent overlap'),
    pg_temp.ev('p1', -48, -47, 'rink', 'Last week')))), 'ok 3/0/0/0/2',
  'bookings that clash with other imported ones are imported and flagged, not refused');
select pg_temp.act_as('postgres');
select is(((pg_temp.ib('c1')).status, (pg_temp.ib('c1')).import_clash, pg_temp.holds('c1'))::text, '(confirmed,t,0)', 'c1 is confirmed, flagged, with no holds');
select is(pg_temp.holds('g2'), 1::bigint, 'g2 keeps its hold');
select is((pg_temp.holds('c2'), pg_temp.holds('c3'), (pg_temp.ib('c3')).import_clash)::text, '(1,0,t)',
  'c2 holds Rink Half; c3 on Rink at the same time clashes with its child and is flagged');
select is(pg_temp.evs('booking.confirmed', 'c1'), 1::bigint, 'a flagged booking still gets its booking.confirmed');

-- ===========================================================================
-- Removals: incomplete reads, unreadable uids, the past
-- ===========================================================================
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', jsonb_build_array(pg_temp.ev('c1', 30.5, 31.5, 'ice2', 'Overlap')), false)), 'ok 0/0/0/0/1',
  'an incomplete read removes nothing');
select is(pg_temp.sc(pg_temp.sync('src', jsonb_build_array(pg_temp.ev('c1', 30.5, 31.5, 'ice2', 'Overlap'), pg_temp.ev('c2', 27.5, 28.5, 'rink_half', 'Half overlap'),
                                                           pg_temp.ev('c3', 27.5, 28.5, 'rink', 'Parent overlap')),
                                  true, array['g1'])), 'ok 0/0/1/0/2',
  'a complete read that could not read g1 removes only g2');
select pg_temp.act_as('postgres');
select is(((pg_temp.ib('g1')).status, (pg_temp.ib('g2')).status, (pg_temp.ib('p1')).status)::text, '(confirmed,cancelled,confirmed)',
  'g1 (unreadable) stays, g2 is cancelled, and p1 (in the past) is never removed');
select is(pg_temp.evs('booking.cancelled', 'g2'), 1::bigint, 'g2 has one booking.cancelled');
select is(pg_temp.holds('g2'), 0::bigint, 'and no active hold');
select is((pg_temp.ib('g2')).cancelled_by_person_id, null, 'cancelled by the sync, not a person');

select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', jsonb_build_array(pg_temp.ev('c1', 30.5, 31.5, 'ice2', 'Overlap'), pg_temp.ev('c2', 27.5, 28.5, 'rink_half', 'Half overlap'),
                                                           pg_temp.ev('c3', 27.5, 28.5, 'rink', 'Parent overlap')))), 'ok 0/1/1/0/1',
  'without g1 it is removed, and c1 (its clash with g2 gone) gets its hold');
select pg_temp.act_as('postgres');
select is(((pg_temp.ib('c1')).import_clash, pg_temp.holds('c1'))::text, '(f,1)', 'c1 is no longer flagged and holds Ice 2');
select is((pg_temp.ib('g1')).status, 'cancelled', 'g1 is cancelled');

-- revival
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', jsonb_build_array(pg_temp.ev('c1', 30.5, 31.5, 'ice2', 'Overlap'), pg_temp.ev('c2', 27.5, 28.5, 'rink_half', 'Half overlap'),
                                                           pg_temp.ev('c3', 27.5, 28.5, 'rink', 'Parent overlap'),
                                                           pg_temp.ev('g2', 30, 31, 'ice2', 'Practice', null, p_place => 'Ice 2')))), 'ok 0/1/0/0/2',
  'g2 comes back: confirmed again, but now c1 holds Ice 2 then, so g2 is flagged');
select pg_temp.act_as('postgres');
select is(((pg_temp.ib('g2')).status, (pg_temp.ib('g2')).import_clash, pg_temp.holds('g2'))::text, '(confirmed,t,0)', 'g2 is confirmed and flagged');
select is(pg_temp.evs('booking.confirmed', 'g2'), 2::bigint, 'with a second booking.confirmed');
select is((pg_temp.ib('g2')).confirmed_event_id is not null and (pg_temp.ib('g2')).confirmed_event_id <> pg_temp.gid('g2_ev1'), true,
  'the new event is recorded as its confirmation');

-- ===========================================================================
-- What is skipped, cut or refused
-- ===========================================================================
select pg_temp.act_as('service_role');
select is(pg_temp.sync('src', jsonb_build_array(
    pg_temp.ev('', 40, 41, 'rink'),                                   -- no uid
    pg_temp.ev(repeat('u', 501), 40, 41, 'rink'),                     -- uid too long
    pg_temp.ev('s-end', 41, 40, 'rink'),                              -- ends before it starts
    pg_temp.ev('s-long', 40, 65, 'rink'),                             -- over 24 hours
    pg_temp.ev('s-past', -200, -199, 'rink'),                         -- before the window
    pg_temp.ev('s-space', 40, 41, 'space_a1'),                        -- not a space of this source
    pg_temp.ev('s-kind', 40, 41, 'rink', 'Party', 'party'),           -- unknown kind
    '"not an object"'::jsonb,
    jsonb_build_object('uid', 's-time', 'occurrence_start', 'soon', 'start_at', 'soon', 'end_at', 'later', 'space_id', pg_temp.id('rink')),
    pg_temp.ev('s-dup', 42, 43, 'rink'), pg_temp.ev('s-dup', 42, 43, 'rink'),          -- the same key twice
    pg_temp.ev('s-title', 44, 45, 'rink', repeat('T', 300)),
    pg_temp.ev('s-empty', 46, 47, 'rink', '   ')), false, '{}') - 'run_id' - 'error' - 'refused_removals',
  '{"status": "ok", "events_seen": 13, "inserted": 3, "updated": 0, "removed": 0, "skipped": 10, "clashes": 0}'::jsonb,
  'ten unusable events are skipped and counted, never raised');
select pg_temp.act_as('postgres');
select is(char_length((pg_temp.ib('s-title')).title), 200, 'a long title is cut to 200 characters');
select is((pg_temp.ib('s-empty')).title, 'Imported booking', 'an empty title becomes "Imported booking"');
select is(pg_temp.ocnt('bookings', $$import_uid in ('s-end', 's-long', 's-past', 's-space', 's-kind', 's-time')$$), 0::bigint, 'nothing skipped was written');

-- empty feed
select pg_temp.act_as('service_role');
select is(pg_temp.sync('src', '[]'::jsonb) ->> 'status', 'refused', 'a complete read with no events at all is refused');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('bookings', format($$import_source_id = %L and status = 'confirmed' and start_at > now()$$, pg_temp.gid('src'))), 7::bigint,
  'and nothing was removed');
select is((select row(r.status, r.refused_removals, r.inserted, r.removed)::text from public.schedule_import_runs r
           where r.source_id = pg_temp.gid('src') and r.status = 'refused'), '(refused,7,0,0)',
  'the run is refused, with how many it would have removed');
select matches((pg_temp.src('src')).last_error, '^The schedule came back empty, so its 7 upcoming bookings were kept', 'the source says why, in plain words');
select is((pg_temp.src('src')).last_status, 'refused', 'its last status is refused');
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', '[]'::jsonb, false)), 'ok 0/0/0/0/0', 'an empty incomplete read is fine and removes nothing');

-- more than 5,000 events
select is(pg_temp.sync('src', (select jsonb_agg(pg_temp.ev('', 40, 41, 'rink')) from generate_series(1, 5001))) - 'run_id' - 'error' - 'refused_removals',
  '{"status": "ok", "events_seen": 5001, "inserted": 0, "updated": 0, "removed": 0, "skipped": 5001, "clashes": 0}'::jsonb,
  'past 5,000 events the rest are skipped');
select pg_temp.act_as('postgres');
select is((select r.warnings from public.schedule_import_runs r where r.source_id = pg_temp.gid('src') and r.events_seen = 5001),
  array['Only the first 5,000 events were read.'], 'with a warning, and the read counts as incomplete (nothing removed)');
select is(pg_temp.ocnt('bookings', format($$import_source_id = %L and status = 'confirmed' and start_at > now()$$, pg_temp.gid('src'))), 7::bigint,
  'still seven upcoming');

-- a finished run answers again with what it stored, and writes nothing
select pg_temp.act_as('service_role');
select is(public.apply_import_run(pg_temp.gid('run1'), jsonb_build_array(pg_temp.ev('late', 50, 51, 'rink')), pg_temp.t(-168), pg_temp.t(4320), true) ->> 'inserted',
  '3', 'applying a finished run again returns its stored answer');
select is(pg_temp.ocnt('bookings', $$import_uid = 'late'$$), 0::bigint, 'and writes nothing');

-- fail_import_run: a plain error without the link
insert into ids values ('runf', (public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id')::uuid);
select is(pg_temp.v(format('public.fail_import_run(%L, %L)', pg_temp.gid('runf'), E'GET https://calendar.example.com/league/t0ken.ics failed:\n 404')), '',
  'the app fails a run');
select pg_temp.act_as('postgres');
select is((select r.error from public.schedule_import_runs r where r.id = pg_temp.gid('runf')), 'GET [secret] failed: 404', 'the error is stored without the link (20261224000200: the link is [secret])');
select is((select count(*) from public.schedule_import_runs r where r::text like '%t0ken%') + (select count(*) from public.schedule_import_sources s where s::text like '%t0ken%')
          + (select count(*) from public.audit_log a where a::text like '%t0ken%') + (select count(*) from public.outbox_events e where e::text like '%t0ken%'),
  0::bigint, 'the link is in no run, source, audit row or event');
select is(((pg_temp.src('src')).last_status, (pg_temp.src('src')).lock_run_id)::text, '(failed,)', 'the source failed and its lock is released');
select pg_temp.act_as('service_role');
select is(pg_temp.v(format('public.fail_import_run(%L, %L)', gen_random_uuid(), 'x')), 'ERR 22023 unknown import run', 'an unknown run is refused');
select is(pg_temp.v(format('public.apply_import_run(%L, %L::jsonb, %L, %L, true)', gen_random_uuid(), '[]', pg_temp.t(-168), pg_temp.t(4320))),
  'ERR 22023 unknown import run', 'by apply too');

-- organizations stay apart: org B's feed cannot write into org A's spaces
select is(pg_temp.sc(pg_temp.sync('src_b', jsonb_build_array(pg_temp.ev('b1', 24, 25, 'rink_b'), pg_temp.ev('b-into-a', 24, 25, 'rink')))), 'ok 1/0/0/1/0',
  'org B''s feed imports into B Rink and skips an org A space');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('bookings', format($$import_source_id = %L and organization_id <> %L$$, pg_temp.gid('src_b'), pg_temp.id('org_b'))), 0::bigint,
  'no booking of org B''s source is outside org B');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('bookings', format('import_source_id = %L', pg_temp.gid('src'))), 0::bigint, 'org admin B reads none of org A''s imported bookings');
select pg_temp.act_as('u_staff_a1');
select cmp_ok(pg_temp.cnt('bookings', format('import_source_id = %L', pg_temp.gid('src'))), '>', 0::bigint,
  'staff A1 (facility_schedule view) reads org A''s imported bookings like any booking');
select is(pg_temp.try('select contact_name from public.bookings'), '42501', 'and still not the contact columns');

select * from finish();
rollback;
