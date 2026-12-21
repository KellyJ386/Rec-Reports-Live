-- Lane 10 schedule imports (20261224000100_schedule_imports), part 3: the gates. A second apply of the same events
-- writes nothing (no booking or hold tuple changes, no event, no audit row, no task); one booking.confirmed of an
-- imported booking creates exactly one set of booking tasks (rule 6); a mass removal is refused, alerts once per
-- failure episode and is allowed once with a waiver; the worker lookups, the admin home count and the banner; the
-- sync lock (and an expired one), manual syncs and their 2-minute limit, a pause during a sync; import_sources_due;
-- archiving.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(73);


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

-- Spaces of this file at A1: Rink (the League feed's default space). Two task templates for games at A1.
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('rink'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'Rink'
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'pool';
insert into public.task_templates (id, organization_id, location_id, title, default_priority) values
  (pg_temp.id('tt_nets'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Set up nets', 'high'),
  (pg_temp.id('tt_sweep'), pg_temp.id('org_a'), null, 'Sweep the floor', 'normal');
select pg_temp.act_as('u_manager_a1');
insert into ids values
  ('btt_nets', public.save_booking_task_template(pg_temp.id('loc_a1'), 'game', pg_temp.id('tt_nets'), 'before_start', 45)),
  ('btt_sweep', public.save_booking_task_template(pg_temp.id('loc_a1'), 'game', pg_temp.id('tt_sweep'), 'after_end', 15)),
  ('src', public.save_import_source(null, pg_temp.id('loc_a1'), 'League', 'ical_feed', pg_temp.id('rink')));
select is(pg_temp.v(format('public.set_import_source_secret(%L, %L)', pg_temp.gid('src'), 'https://calendar.example.com/league.ics')), '',
  'manager A1 sets up the League feed into Rink, and two booking tasks for games');
insert into ids values ('kr', public.save_import_kind_rule(null, pg_temp.gid('src'), 'prefix', 'Game', 'game'));

select pg_temp.act_as('postgres');
-- the feed of this file: a game, a practice, a practice that clashes with it, and one last week
create function pg_temp.feed() returns jsonb language sql stable as $f$
  select jsonb_build_array(pg_temp.ev('g1', 24, 26, 'rink', 'Game: Hawks v Owls', 'game'),
                           pg_temp.ev('g2', 30, 31, 'rink', 'Practice'),
                           pg_temp.ev('c1', 30.5, 31.5, 'rink', 'Practice overlap'),
                           pg_temp.ev('p1', -48, -47, 'rink', 'Last week'))
$f$;
grant execute on function pg_temp.feed() to public;
-- the feed with 25 more games far ahead
create function pg_temp.big_feed() returns jsonb language sql stable as $f$
  select pg_temp.feed() || (select jsonb_agg(pg_temp.ev('m' || g, 100 + 3 * g, 101 + 3 * g, 'rink', 'Game ' || g) order by g)
                           from generate_series(1, 25) g)
$f$;
grant execute on function pg_temp.big_feed() to public;
-- the state a second apply must not touch: every imported booking's tuple (ctid changes on any write), its holds' tuples,
-- the events and the audit rows of bookings and holds.
create function pg_temp.state() returns text language sql stable security definer set search_path = '' as $f$
  select concat_ws(' | ',
    (select string_agg(b.id::text || '@' || b.ctid::text, ',' order by b.id) from public.bookings b where b.import_source_id = pg_temp.gid('src')),
    (select string_agg(h.id::text || '@' || h.ctid::text, ',' order by h.id) from public.booking_space_holds h
     join public.bookings b on b.id = h.booking_id where b.import_source_id = pg_temp.gid('src')),
    (select count(*)::text from public.outbox_events),
    (select count(*)::text from public.audit_log a where a.table_name in ('bookings', 'booking_space_holds')),
    (select count(*)::text from public.tasks))
$f$;
grant execute on function pg_temp.state() to public;

-- ===========================================================================
-- Gate 1: a second apply of the same events changes nothing
-- ===========================================================================
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.feed())), 'ok 4/0/0/0/1', 'the first sync imports four bookings, one flagged as a clash');
select pg_temp.act_as('postgres');
insert into ids values ('ev_g1', (pg_temp.ib('g1')).confirmed_event_id);
create temp table snap as select pg_temp.state() as s;
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.feed())), 'ok 0/0/0/0/1', 'gate: the same events again: nothing inserted, updated or removed');
select pg_temp.act_as('postgres');
select is(pg_temp.state(), (select s from snap), 'gate: no booking or hold was written, no event or audit row added, no task made');
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.feed())), 'ok 0/0/0/0/1', 'gate: and a third time');
select pg_temp.act_as('postgres');
select is(pg_temp.state(), (select s from snap), 'gate: still nothing written');
select is(pg_temp.evs('booking.confirmed', 'g1'), 1::bigint, 'gate: g1 still has exactly one booking.confirmed');
select is((select count(*) from public.booking_space_holds h join public.bookings b on b.id = h.booking_id where b.import_source_id = pg_temp.gid('src')),
  3::bigint, 'gate: three holds in all (g1, g2 and p1; c1 is flagged and holds nothing), no new ones');
select is((select count(*) from public.schedule_import_runs r where r.source_id = pg_temp.gid('src') and r.status = 'ok'), 3::bigint,
  'each sync is recorded as a run');

-- ===========================================================================
-- Gate 2: one booking.confirmed creates exactly one set of booking tasks (rule 6)
-- ===========================================================================
select pg_temp.act_as('service_role');
select is(public.create_booking_tasks(pg_temp.gid('ev_g1')), 2, 'gate: the handler makes the two game tasks for the imported game');
select is(public.create_booking_tasks(pg_temp.gid('ev_g1')), 2, 'gate: run again, still the same two');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('tasks', format('source_event_id = %L', pg_temp.gid('ev_g1'))), 2::bigint, 'gate: exactly two tasks exist for that event');
select is((select count(*) from public.tasks t join public.bookings b on b.confirmed_event_id = t.source_event_id
           where b.import_source_id = pg_temp.gid('src')), 2::bigint, 'and no other imported booking made any (practices have none)');
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.feed())), 'ok 0/0/0/0/1', 'another sync of the same feed');
select pg_temp.act_as('postgres');
select is((select count(*) from public.tasks t join public.bookings b on b.confirmed_event_id = t.source_event_id
           where b.import_source_id = pg_temp.gid('src')), 2::bigint, 'gate: makes no event and so no task');

-- ===========================================================================
-- Gate 3: a mass removal is refused, alerts once, and is allowed once with a waiver
-- ===========================================================================
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.big_feed())), 'ok 25/0/0/0/1', '25 more games are imported');
select pg_temp.act_as('postgres');
create temp table evn as select count(*) as n from public.outbox_events;
select pg_temp.act_as('service_role');
select is(pg_temp.sync('src', pg_temp.feed()) - 'run_id' - 'error',
  '{"status": "refused", "events_seen": 4, "inserted": 0, "updated": 0, "removed": 0, "skipped": 0, "clashes": 0, "refused_removals": 25}'::jsonb,
  'gate: a sync that would remove 25 of 28 upcoming bookings is refused');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('bookings', format($$import_source_id = %L and status = 'confirmed' and start_at > now()$$, pg_temp.gid('src'))), 28::bigint,
  'gate: nothing was removed');
select is((select count(*) from public.outbox_events) - (select n from evn), 1::bigint, 'gate: the refusal wrote one event and nothing else');
select is((select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k where e.type = 'schedule_import.failed'),
  'location_id,run_id,source_id,status', 'schedule_import.failed carries ids and a status only');
select is((select e.payload ->> 'status' from public.outbox_events e where e.type = 'schedule_import.failed'), 'refused', 'its status is refused');
select matches((pg_temp.src('src')).last_error, '^This sync would remove 25 of 28 upcoming bookings, so nothing was changed\.', 'the source says why');
select pg_temp.act_as('service_role');
select is(pg_temp.sync('src', pg_temp.feed()) ->> 'status', 'refused', 'refused again');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('outbox_events', $$type = 'schedule_import.failed'$$), 1::bigint, 'gate: a failure episode alerts once');
select is((pg_temp.src('src')).consecutive_failures, 2, 'two failures in a row');

-- who is told, and the admin home
select pg_temp.act_as('service_role');
select is((select row(x.source_name, x.location_name, x.last_status)::text from public.worker_import_alert_for_event(
             pg_temp.evid('schedule_import.failed')) x), '(League,"A1 Arena",refused)',
  'the worker reads the source and location names for the title');
select is((select string_agg(r.person_id::text || ':' || r.reason, ',' order by r.person_id) from public.worker_import_alert_recipients(
             pg_temp.evid('schedule_import.failed')) r),
  (select string_agg(x::text || ':facility_admin', ',' order by x) from unnest(array[pg_temp.id('p_orgadmin_a'), pg_temp.id('p_locadmin_a1'), pg_temp.id('p_manager_a1')]) x),
  'the facility_schedule admins of A1 are told (org admin A, location admin A1, manager A1), not staff');
select pg_temp.act_as('u_manager_a1');
select is((select a.import_sources_failing from public.admin_attention(pg_temp.id('loc_a1')) a), 1::bigint, 'the admin home counts one failing source at A1');
select pg_temp.act_as('u_staff_a1');
select is((select a.import_sources_failing from public.admin_attention(pg_temp.id('loc_a1')) a), null, 'staff A1 (view) gets no count');
select is((select row(x.name, x.last_status, x.stale)::text from public.import_schedule_status(pg_temp.id('loc_a1')) x), '(League,refused,f)',
  'staff A1 sees the source''s last status on the banner (synced within 6 hours, so not stale)');

-- a waiver too small is not enough; one big enough is used once
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.confirm_import_removal(%L, 10)', pg_temp.gid('src'))), '', 'manager A1 confirms a removal of up to 10');
select pg_temp.act_as('service_role');
select is(pg_temp.sync('src', pg_temp.feed()) ->> 'status', 'refused', 'gate: 25 removals are more than the waiver allows: refused');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.confirm_import_removal(%L, 25)', pg_temp.gid('src'))), '', 'manager A1 confirms a removal of up to 25');
select pg_temp.act_as('service_role');
select is(pg_temp.sc(pg_temp.sync('src', pg_temp.feed())), 'ok 0/0/25/0/1', 'gate: with the waiver the 25 are removed');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('bookings', format($$import_source_id = %L and status = 'cancelled' and import_uid like 'm%%'$$, pg_temp.gid('src'))), 25::bigint,
  'all 25 games are cancelled');
select is(((pg_temp.src('src')).removal_waiver_max, (pg_temp.src('src')).consecutive_failures, (pg_temp.src('src')).alerted_at,
           (pg_temp.src('src')).last_status, (pg_temp.src('src')).last_error)::text, '(,0,,ok,)',
  'the waiver is used up and the failure episode is over');
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_import_alert_recipients(pg_temp.evid('schedule_import.failed'))),
  0::bigint, 'a late delivery of the old alert tells nobody (the source is fine now)');
select pg_temp.act_as('u_manager_a1');
select is((select a.import_sources_failing from public.admin_attention(pg_temp.id('loc_a1')) a), 0::bigint, 'the admin home count is back to 0');

-- a new failure is a new episode: one more alert
select pg_temp.act_as('service_role');
select is(pg_temp.v(format('public.fail_import_run(%L, %L)', public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id', 'The feed answered 500')), '',
  'the app fails a sync');
select is(pg_temp.v(format('public.fail_import_run(%L, %L)', public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id', 'The feed answered 500')), '',
  'and the next one');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('outbox_events', $$type = 'schedule_import.failed'$$), 2::bigint, 'gate: the new episode alerted once more, not twice');
select is((pg_temp.src('src')).last_error, 'The feed answered 500', 'the source keeps the plain error');

-- ===========================================================================
-- The sync lock, manual syncs, a pause during a sync
-- ===========================================================================
select pg_temp.act_as('service_role');
insert into ids values ('stuck', (public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id')::uuid);
select is(public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'status', 'locked', 'while a sync runs, another is locked out');
select pg_temp.act_as('postgres');
update public.schedule_import_sources set lock_expires_at = now() - interval '1 second' where id = pg_temp.gid('src');
select pg_temp.act_as('service_role');
insert into ids values ('next', (public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id')::uuid);
select ok(pg_temp.gid('next') is not null, 'once the lock expired a new sync starts');
select pg_temp.act_as('postgres');
select is((select row(r.status, r.error)::text from public.schedule_import_runs r where r.id = pg_temp.gid('stuck')),
  '(failed,"The last sync stopped before it finished.")', 'and the stuck run is failed');
select pg_temp.act_as('service_role');
select is(public.apply_import_run(pg_temp.gid('stuck'), pg_temp.feed(), pg_temp.t(-168), pg_temp.t(4320), true) ->> 'status', 'failed',
  'a late apply of the stuck run writes nothing and returns its stored answer');
select is(pg_temp.v(format('public.import_run_secret(%L)', pg_temp.gid('stuck'))), 'ERR 55000 this import run is not running',
  'and gets no link');
select is(public.apply_import_run(pg_temp.gid('next'), pg_temp.feed(), pg_temp.t(-168), pg_temp.t(4320), true) ->> 'status', 'ok', 'the new run applies');

select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.start_import_run(%L, %L)', pg_temp.gid('src'), 'cron')), 'ERR 42501 not allowed', 'a person cannot start a cron sync');
select is(pg_temp.v(format('public.start_import_run(%L, %L)', pg_temp.gid('src'), 'file')), 'ERR 22023 this source reads a link, not a file',
  'nor a file sync of a feed');
insert into ids values ('manual', (public.start_import_run(pg_temp.gid('src'), 'manual') ->> 'run_id')::uuid);
select ok(pg_temp.gid('manual') is not null, 'manager A1 starts a sync now');
select is((select r.started_by_person_id from public.schedule_import_runs r where r.id = pg_temp.gid('manual')), pg_temp.id('p_manager_a1'),
  'the run records who started it');
select is((public.start_import_run(pg_temp.gid('src'), 'manual') ->> 'status'), 'locked', 'a second press while it runs is locked');
select pg_temp.act_as('service_role');
select is(public.apply_import_run(pg_temp.gid('manual'), pg_temp.feed(), pg_temp.t(-168), pg_temp.t(4320), true) ->> 'status', 'ok', 'the app applies it');
select pg_temp.act_as('u_manager_a1');
select is((public.start_import_run(pg_temp.gid('src'), 'manual') - 'retry_after_seconds'), '{"status": "rate_limited"}'::jsonb,
  'another manual sync within 2 minutes is rate limited');

select pg_temp.act_as('service_role');
insert into ids values ('paused_run', (public.start_import_run(pg_temp.gid('src'), 'cron') ->> 'run_id')::uuid);
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'paused')), '', 'manager A1 pauses the feed during a sync');
select pg_temp.act_as('postgres');
create temp table snap2 as select pg_temp.state() as s, (pg_temp.src('src')).consecutive_failures as f;
select pg_temp.act_as('service_role');
select is(public.apply_import_run(pg_temp.gid('paused_run'), '[]'::jsonb, pg_temp.t(-168), pg_temp.t(4320), true) ->> 'status', 'failed',
  'the paused source''s apply fails');
select pg_temp.act_as('postgres');
select is(pg_temp.state(), (select s from snap2), 'and writes no booking, hold, event or task');
select is((pg_temp.src('src')).consecutive_failures, (select f from snap2), 'and is not counted as a failure of the source');

-- ===========================================================================
-- import_sources_due: what the hourly job syncs
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'active')), '', 'manager A1 resumes the feed');
insert into ids values ('file', public.save_import_source(null, pg_temp.id('loc_a1'), 'Uploads', 'file'));
select pg_temp.act_as('service_role');
select is((select count(*) from public.import_sources_due(100) x where x = pg_temp.gid('src')), 0::bigint, 'a source tried in the last hour is not due');
select pg_temp.act_as('postgres');
update public.schedule_import_sources set last_attempt_at = now() - interval '56 minutes', consecutive_failures = 0 where id = pg_temp.gid('src');
select pg_temp.act_as('service_role');
select is((select count(*) from public.import_sources_due(100) x where x = pg_temp.gid('src')), 1::bigint, 'after 55 minutes it is due');
select is((select count(*) from public.import_sources_due(100) x where x = pg_temp.gid('file')), 0::bigint, 'a file source never is');
select is(pg_temp.v('(select count(*) from public.import_sources_due(0))'), 'ERR 22023 invalid limit', 'the limit is 1 to 100');
select pg_temp.act_as('postgres');
update public.schedule_import_sources set consecutive_failures = 5 where id = pg_temp.gid('src');
select pg_temp.act_as('service_role');
select is((select count(*) from public.import_sources_due(100) x where x = pg_temp.gid('src')), 0::bigint, 'after 5 failures in a row it waits 6 hours');
select pg_temp.act_as('postgres');
update public.schedule_import_sources set consecutive_failures = 0 where id = pg_temp.gid('src');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'facility_schedule', false);
select pg_temp.act_as('service_role');
select is((select count(*) from public.import_sources_due(100) x where x = pg_temp.gid('src')), 0::bigint, 'with facility_schedule off at A1 it is not due');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1');

-- stale: no success in 6 hours
update public.schedule_import_sources set last_synced_at = now() - interval '7 hours' where id = pg_temp.gid('src');
select pg_temp.act_as('u_staff_a1');
select is((select x.stale from public.import_schedule_status(pg_temp.id('loc_a1')) x where x.source_id = pg_temp.gid('src')), true,
  'a feed with no success for 7 hours is stale on the banner');
select pg_temp.act_as('u_manager_a1');
select is((select a.import_sources_failing from public.admin_attention(pg_temp.id('loc_a1')) a), 1::bigint, 'and counts on the admin home');

-- ===========================================================================
-- Archiving: the future goes, the past stays
-- ===========================================================================
select is(pg_temp.v(format('public.set_import_source_status(%L, %L)', pg_temp.gid('src'), 'archived')), '', 'manager A1 archives the feed');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('bookings', format($$import_source_id = %L and status = 'confirmed' and end_at > now()$$, pg_temp.gid('src'))), 0::bigint,
  'no future imported booking is left');
select is((pg_temp.ib('p1')).status, 'confirmed', 'last week''s stays as it was');
select is(pg_temp.evs('booking.cancelled', 'p1'), 0::bigint, 'and gets no event');
select is(pg_temp.evs('booking.cancelled', 'g1'), 1::bigint, 'g1 got one booking.cancelled (so its tasks are cancelled by the handler)');

select * from finish();
rollback;
