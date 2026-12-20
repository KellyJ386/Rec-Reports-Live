-- Phase 5c (20261213000100_time_clock): the flag_time_clock_exceptions sweep (no-shows and missed clock-outs, once each,
-- idempotent, capped per location per hour, the module switch, the 12-hour lookback), event payloads of ids and times only,
-- and the worker functions (the place of an event, its recipients from the current state). Server key only.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(48);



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
delete from public.work_order_updates;
delete from public.work_orders;
delete from public.maintenance_requests;
delete from public.maintenance_plans;
delete from public.assets;
delete from public.time_punch_edits;
delete from public.time_clock_no_shows;
delete from public.time_punches;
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

-- BEGIN P5C SETUP: byte-identical in every Phase 5c file (520-550). Helpers.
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
-- fill: use up a person's write limit for an action in the current window (owner only; the next call is refused).
create function pg_temp.fill(p_action text, p_user text) returns bigint language sql as $f$
  select count(public.consume_rate_limit('write.' || p_action, pg_temp.id(p_user)::text, w.max_hits, w.window_seconds))
  from private.write_limits() w cross join generate_series(1, w.max_hits) where w.action = p_action $f$;
-- ocnt: rows of public.<table> matching a where clause, with the owner's rights.
create function pg_temp.ocnt(p_table text, p_where text default 'true') returns bigint language plpgsql security definer
set search_path = '' as $f$
declare n bigint;
begin
  execute format('select count(*) from public.%I where %s', p_table, p_where) into n;
  return n;
end $f$;
grant execute on function pg_temp.ocnt(text, text) to public;
-- oval: the value of an expression with the owner's rights, as text ('' for null).
create function pg_temp.oval(p_sql text) returns text language plpgsql security definer set search_path = '' as $f$
declare r text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
end $f$;
grant execute on function pg_temp.oval(text) to public;
-- evs: outbox events of a type about an entity (owner's rights).
create function pg_temp.evs(p_type text, p_entity uuid) returns bigint language sql stable security definer set search_path = ''
as $f$ select count(*) from public.outbox_events e where e.type = p_type and e.entity_id = p_entity $f$;
grant execute on function pg_temp.evs(text, uuid) to public;
-- ev: the id of the latest event of a type about an entity (owner's rights).
create function pg_temp.ev(p_type text, p_entity uuid) returns uuid language sql stable security definer set search_path = ''
as $f$ select e.id from public.outbox_events e where e.type = p_type and e.entity_id = p_entity order by e.created_at desc, e.id limit 1 $f$;
grant execute on function pg_temp.ev(text, uuid) to public;
-- module: turn a module on or off at a location (owner).
create function pg_temp.module(p_loc text, p_module text, p_on boolean) returns void language sql as $f$
  insert into public.location_modules (organization_id, location_id, module_key, enabled)
  select l.organization_id, l.id, p_module, p_on from public.locations l where l.id = pg_temp.id(p_loc)
  on conflict (location_id, module_key) do update set enabled = excluded.enabled $f$;
create temp table ids (k text primary key, id uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $f$ select id from ids where k = p_k $f$;
grant execute on function pg_temp.gid(text) to public;
-- keep: remember the uuid an expression returns under a name, and return it as text (or the error).
create function pg_temp.keep(p_k text, p_sql text) returns text language plpgsql as $f$
declare r text;
begin
  r := pg_temp.v(p_sql);
  if r ~ '^[0-9a-f-]{36}$' then
    insert into ids values (p_k, r::uuid) on conflict (k) do update set id = excluded.id;
  end if;
  return r;
end $f$;
grant execute on function pg_temp.keep(text, text) to public;
-- One position per location: id('pos_<loc>').
insert into public.positions (id, organization_id, location_id, name)
select pg_temp.id('pos_' || v.k), l.organization_id, l.id, 'Guard ' || v.k
from (values ('loc_a1'), ('loc_a2'), ('loc_b1')) v (k) join public.locations l on l.id = pg_temp.id(v.k);
-- mkshift: a shift id(p_key) at a location for a person (null: open), in the published (or draft) schedule of the week
-- (Sunday to Saturday, local dates) that holds its start. Owner rights.
create function pg_temp.mkshift(p_key text, p_loc text, p_person text, p_start timestamptz, p_end timestamptz,
                                p_status text default 'published') returns uuid language plpgsql as $f$
declare v_l public.locations; v_week date; v_sched uuid;
begin
  select * into v_l from public.locations l where l.id = pg_temp.id(p_loc);
  v_week := (p_start at time zone v_l.timezone)::date;
  v_week := v_week - extract(dow from v_week)::int;
  select sc.id into v_sched from public.schedules sc where sc.location_id = v_l.id and sc.week_start = v_week;
  if v_sched is null then
    insert into public.schedules (organization_id, location_id, week_start, status, published_at)
    values (v_l.organization_id, v_l.id, v_week, p_status, case when p_status = 'published' then now() end)
    returning id into v_sched;
  end if;
  insert into public.shifts (id, organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id)
  values (pg_temp.id(p_key), v_l.organization_id, v_l.id, v_sched, pg_temp.id('pos_' || p_loc), p_start, p_end,
          case when p_person is not null then pg_temp.id(p_person) end);
  return pg_temp.id(p_key);
end $f$;
-- punch: a punch id(p_key) written with the owner's rights (source app, a fresh submission id), linked to shift id(p_shift).
create function pg_temp.punch(p_key text, p_person text, p_loc text, p_in timestamptz, p_out timestamptz,
                              p_break integer default 0, p_shift text default null) returns uuid language sql as $f$
  insert into public.time_punches (id, organization_id, location_id, person_id, shift_id, clock_in_at, clock_out_at, break_minutes,
                                   source, client_submission_id)
  select pg_temp.id(p_key), l.organization_id, l.id, pg_temp.id(p_person), case when p_shift is not null then pg_temp.id(p_shift) end,
         p_in, p_out, p_break, 'app', gen_random_uuid()
  from public.locations l where l.id = pg_temp.id(p_loc)
  returning id $f$;
-- back: move a person's open punch back in time (owner), as if it was made p_by earlier (now() is fixed in a transaction).
create function pg_temp.back(p_person text, p_by interval) returns void language sql as $f$
  update public.time_punches p set clock_in_at = p.clock_in_at - p_by where p.person_id = pg_temp.id(p_person) and p.clock_out_at is null $f$;
-- END P5C SETUP

-- Now-relative rows (owner). A1 (America/New_York), A2 (America/Chicago), B1 (America/Denver).
select pg_temp.mkshift('s_ns',      'loc_a1', 'p_staff_a1',   now() - interval '30 minutes', now() + interval '3 hours');
select pg_temp.mkshift('s_recent',  'loc_a1', 'p_manager_a1', now() - interval '10 minutes', now() + interval '3 hours');
select pg_temp.mkshift('s_nouser',  'loc_a1', 'p_staff_a2',   now() - interval '2 hours',    now() - interval '90 minutes');
select pg_temp.mkshift('s_old',     'loc_a2', 'p_staff_a2',   now() - interval '13 hours',   now() - interval '12 hours 30 minutes');
select pg_temp.mkshift('s_punched', 'loc_a2', 'p_staff_a2',   now() - interval '6 hours',    now() - interval '5 hours');
select pg_temp.mkshift('s_off',     'loc_a2', 'p_staff_a2',   now() - interval '40 minutes', now() + interval '1 hour');
select pg_temp.mkshift('s_open',    'loc_a1', null,           now() - interval '1 hour',     now() + interval '1 hour');
select pg_temp.mkshift('s_b',       'loc_b1', 'p_staff_b1',   now() - interval '1 hour',     now() + interval '1 hour');
select pg_temp.punch('u_punched', 'p_staff_a2', 'loc_a2', now() - interval '6 hours 5 minutes', now() - interval '5 hours', 0, 's_punched');
select pg_temp.punch('u_lou', 'p_locadmin_a1', 'loc_a1', now() - interval '17 hours', null);
select pg_temp.punch('u_mia', 'p_manager_a1', 'loc_a1', now() - interval '15 hours', null);
select pg_temp.module('loc_a2', 'time_clock', false);
-- The sweep has been running for two days at every location (20261213000200 L5: it reports nothing that started before
-- its first visit; 560 proves the first visit).
insert into private.time_clock_sweep_state (location_id, organization_id, started_at)
select l.id, l.organization_id, now() - interval '2 days' from public.locations l
where l.id in (pg_temp.id('loc_a1'), pg_temp.id('loc_a2'), pg_temp.id('loc_b1'));
-- B1's no-show cap for this hour is used up.
select count(public.consume_rate_limit('shift.no_show', pg_temp.id('org_b')::text || ':' || pg_temp.id('loc_b1')::text, 30, 3600))
from generate_series(1, 30);

-- ===========================================================================
-- Only the server key
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.flag_time_clock_exceptions()$$), 'ERR 42501 permission denied for function flag_time_clock_exceptions',
  'an org admin cannot run the sweep');
select is(pg_temp.v($$(select count(*) from public.worker_time_clock_for_event(gen_random_uuid()))$$),
  'ERR 42501 permission denied for function worker_time_clock_for_event', 'nor read an event''s place');
select is(pg_temp.v($$(select count(*) from public.worker_time_clock_recipients(gen_random_uuid()))$$),
  'ERR 42501 permission denied for function worker_time_clock_recipients', 'nor its recipients');
select pg_temp.act_as('anon');
select is(pg_temp.v($$public.flag_time_clock_exceptions()$$), 'ERR 42501 permission denied for function flag_time_clock_exceptions',
  'anon cannot run the sweep');
-- Test-only grant (rolled back with the test): since 20261221000100 service_role has no table privilege (580), but the
-- assertions below read rows while acting as the worker. Every function service_role can run is
-- SECURITY DEFINER (580), so this grant cannot make a worker call pass that would fail for real.
select pg_temp.act_as('postgres');
grant select on public.people to service_role;
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.flag_time_clock_exceptions(0)$$), 'ERR 22023 invalid limit', 'a limit of 0 is refused');
select is(pg_temp.v($$public.flag_time_clock_exceptions(5001)$$), 'ERR 22023 invalid limit', 'a limit over 5000 is refused');
select is(pg_temp.v($$public.flag_time_clock_exceptions(null)$$), 'ERR 22023 invalid limit', 'a null limit is refused');

-- ===========================================================================
-- The sweep
-- ===========================================================================
select is(public.flag_time_clock_exceptions(1), 1,
  'limit 1: the earliest no-show (B1, capped: recorded, no event) and the oldest open punch (one event)');
select is(pg_temp.oval($$(select row(n.event_id is null, n.person_id = pg_temp.id('p_staff_b1'), n.location_id = pg_temp.id('loc_b1'))
                         from public.time_clock_no_shows n where n.shift_id = pg_temp.id('s_b'))$$), '(t,t,t)',
  'a capped no-show is still recorded, without an event, so it is never sent later');
select is(pg_temp.evs('shift.no_show', pg_temp.id('s_b')), 0::bigint, 'no event for the capped no-show');
select is(pg_temp.evs('time_punch.missed_clock_out', pg_temp.id('u_lou')), 1::bigint, 'the punch open 17 hours: one event');
select is(pg_temp.evs('shift.no_show', pg_temp.id('s_ns')), 0::bigint, 'not yet the A1 no-show (the limit)');
select is(public.flag_time_clock_exceptions(), 1, 'the next run: the A1 no-show');
select is(pg_temp.evs('shift.no_show', pg_temp.id('s_ns')), 1::bigint, 'the shift 30 minutes in with no punch: one event');
select is(pg_temp.oval($$(select row(n.event_id = pg_temp.ev('shift.no_show', pg_temp.id('s_ns')), n.shift_starts_at = s.starts_at)
                         from public.time_clock_no_shows n join public.shifts s on s.id = n.shift_id where n.shift_id = pg_temp.id('s_ns'))$$),
  '(t,t)', 'the no-show row keeps the event id and the shift start');
select is(pg_temp.oval($$(select row(p.missed_clock_out_flagged_at = now(), p.missed_clock_out_event_id = pg_temp.ev('time_punch.missed_clock_out', p.id))
                         from public.time_punches p where p.id = pg_temp.id('u_lou'))$$), '(t,t)', 'the punch is marked flagged with its event');
select is(public.flag_time_clock_exceptions(), 0, 'a third run finds nothing (idempotent)');
select is(pg_temp.oval($$(select count(*) from public.outbox_events e where e.type in ('shift.no_show', 'time_punch.missed_clock_out'))$$), '2',
  'two time clock events in all');
select is(pg_temp.ocnt('time_clock_no_shows', format('shift_id in (%L, %L, %L, %L, %L)', pg_temp.id('s_recent'), pg_temp.id('s_nouser'),
                       pg_temp.id('s_old'), pg_temp.id('s_punched'), pg_temp.id('s_open'))), 0::bigint,
  'none for a shift 10 minutes in, a shift of someone who cannot use the time clock there, a shift over 12 hours ago, a punched shift or an open shift');
select is(pg_temp.evs('time_punch.missed_clock_out', pg_temp.id('u_mia')), 0::bigint, 'none for a punch open 15 hours');
select is(pg_temp.oval($$(select count(*) from public.time_clock_no_shows n where n.shift_id = pg_temp.id('s_recent'))$$), '0',
  'and the shift whose assignee clocked in before it began (Mia''s open punch) is no no-show');
select is(pg_temp.ocnt('time_clock_no_shows', format('shift_id = %L', pg_temp.id('s_off'))), 0::bigint, 'none at A2 while time_clock is off there');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a2', 'time_clock', true);
select pg_temp.act_as('service_role');
select is(public.flag_time_clock_exceptions(), 0, 'turned back on now, A2''s no-show is not reported: it started before the switch (L5)');
select is(pg_temp.ocnt('time_clock_no_shows', format('shift_id = %L', pg_temp.id('s_off'))), 0::bigint, 'and is not recorded either');
select pg_temp.act_as('postgres');
-- The switch was an hour ago (owner; the timestamps trigger is skipped so updated_at keeps the value).
set local session_replication_role = replica;
update public.location_modules set updated_at = now() - interval '1 hour' where location_id = pg_temp.id('loc_a2') and module_key = 'time_clock';
set local session_replication_role = origin;
select pg_temp.act_as('service_role');
select is(public.flag_time_clock_exceptions(), 1, 'switched on before the shift began, A2''s no-show is found');
select is(pg_temp.evs('shift.no_show', pg_temp.id('s_off')), 1::bigint, 'one event for it');

-- Payloads: ids and times only.
select pg_temp.act_as('postgres');
select is((select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k
           where e.id = pg_temp.ev('shift.no_show', pg_temp.id('s_ns'))), 'anchor_at,ends_at,location_id,person_id,shift_id,starts_at',
  'a no-show event carries ids and times only');
select is((select row(e.entity_table, e.location_id = pg_temp.id('loc_a1'), e.payload ->> 'person_id' = pg_temp.id('p_staff_a1')::text)::text
           from public.outbox_events e where e.id = pg_temp.ev('shift.no_show', pg_temp.id('s_ns'))), '(shifts,t,t)',
  'about the shift, at its location, naming the absent person by id');
select is((select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k
           where e.id = pg_temp.ev('time_punch.missed_clock_out', pg_temp.id('u_lou'))), 'anchor_at,clock_in_at,location_id,person_id,punch_id',
  'a missed clock-out event carries ids and times only');
select is((select e.entity_table from public.outbox_events e where e.id = pg_temp.ev('time_punch.missed_clock_out', pg_temp.id('u_lou'))),
  'time_punches', 'about the punch');

-- The per-location cap: 30 an hour.
select pg_temp.reset_limits();
select count(public.consume_rate_limit('time_punch.missed_clock_out', pg_temp.id('org_a')::text || ':' || pg_temp.id('loc_a1')::text, 30, 3600))
from generate_series(1, 29);
update public.time_punches set clock_in_at = now() - interval '20 hours' where id = pg_temp.id('u_mia');
select pg_temp.punch('u_sam', 'p_staff_a1', 'loc_a1', now() - interval '17 hours', null);
select pg_temp.act_as('service_role');
select is(public.flag_time_clock_exceptions(), 1, 'one hit of the hour left at A1: one event for two punches');
select is(pg_temp.oval($$(select string_agg(format('%s %s', p.person_id = pg_temp.id('p_manager_a1'), p.missed_clock_out_event_id is null), ',' order by p.clock_in_at)
                         from public.time_punches p where p.id in (pg_temp.id('u_mia'), pg_temp.id('u_sam')))$$), 't f,f t',
  'the older punch got the event; the other is marked flagged without one and never sent');
select is(public.flag_time_clock_exceptions(), 0, 'and is not tried again');
select pg_temp.act_as('postgres');
update public.time_punches set clock_out_at = now() - interval '16 hours 30 minutes' where id = pg_temp.id('u_sam');

-- ===========================================================================
-- worker_time_clock_for_event
-- ===========================================================================
select is((select row(w.kind, w.organization_id = pg_temp.id('org_a'), w.location_id = pg_temp.id('loc_a1'), w.location_name, w.location_timezone,
                      w.shift_id = pg_temp.id('s_ns'), w.punch_id, w.starts_at = s.starts_at)::text
           from public.worker_time_clock_for_event(pg_temp.ev('shift.no_show', pg_temp.id('s_ns'))) w
           join public.shifts s on s.id = pg_temp.id('s_ns')),
  '(no_show,t,t,"A1 Arena",America/New_York,t,,t)', 'a no-show: the place and the shift start');
select is((select row(w.kind, w.location_name, w.location_timezone, w.shift_id, w.punch_id = pg_temp.id('u_lou'), w.starts_at = now() - interval '17 hours')::text
           from public.worker_time_clock_for_event(pg_temp.ev('time_punch.missed_clock_out', pg_temp.id('u_lou'))) w),
  '(missed_clock_out,"A1 Arena",America/New_York,,t,t)', 'a missed clock-out: the place and the clock-in time');
select is((select count(*) from public.worker_time_clock_for_event(gen_random_uuid())), 0::bigint, 'an unknown event: no row');
select is((select count(*) from public.outbox_events e, public.worker_time_clock_for_event(e.id) w
           where e.type not in ('shift.no_show', 'time_punch.missed_clock_out')), 0::bigint, 'no row for any other event type');

-- ===========================================================================
-- worker_time_clock_recipients (the current state)
-- ===========================================================================
select pg_temp.act_as('service_role');
select is((select string_agg(format('%s %s', p.first_name, r.reason), ',' order by r.reason, p.first_name)
           from public.worker_time_clock_recipients(pg_temp.ev('shift.no_show', pg_temp.id('s_ns'))) r join public.people p on p.id = r.person_id),
  'Lou no_show,Mia no_show,Olive no_show', 'a no-show at A1: the time clock admins there, once each, never the absent person');
select is((select string_agg(format('%s %s', p.first_name, r.reason), ',' order by r.reason, p.first_name)
           from public.worker_time_clock_recipients(pg_temp.ev('time_punch.missed_clock_out', pg_temp.id('u_lou'))) r join public.people p on p.id = r.person_id),
  'Lou own_punch,Mia time_clock_admin,Olive time_clock_admin', 'a missed clock-out: the person, then the time clock admins (not the person again)');
select is((select string_agg(format('%s %s', p.first_name, r.reason), ',' order by r.reason, p.first_name)
           from public.worker_time_clock_recipients(pg_temp.ev('shift.no_show', pg_temp.id('s_off'))) r join public.people p on p.id = r.person_id),
  'Olive no_show', 'a no-show at A2: the org admin (manager and location admin A1 are not at A2)');
select is((select count(*) from public.worker_time_clock_recipients(gen_random_uuid())), 0::bigint, 'an unknown event: nobody');
select pg_temp.act_as('postgres');
-- Mia loses time_clock admin at A1 (staff_schedule admin stays): she still hears of no-shows, not of open punches.
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level)
values (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), 'time_clock', 'view');
select pg_temp.act_as('service_role');
select is((select string_agg(p.first_name, ',' order by p.first_name)
           from public.worker_time_clock_recipients(pg_temp.ev('shift.no_show', pg_temp.id('s_ns'))) r join public.people p on p.id = r.person_id),
  'Lou,Olive', 'a staff_schedule admin without time_clock admin no longer hears of a no-show (20261213000200 L4)');
select is((select string_agg(p.first_name, ',' order by p.first_name)
           from public.worker_time_clock_recipients(pg_temp.ev('time_punch.missed_clock_out', pg_temp.id('u_lou'))) r join public.people p on p.id = r.person_id),
  'Lou,Olive', 'but not of an open punch');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_manager_a1') and module_key = 'time_clock';
-- Sam clocks in late for the shift: the no-show is no longer sent. Lou's punch is closed: neither is the missed clock-out.
insert into public.time_punches (organization_id, location_id, person_id, shift_id, clock_in_at, clock_out_at, source, client_submission_id)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), pg_temp.id('s_ns'), now() - interval '5 minutes', null, 'app', gen_random_uuid());
update public.time_punches set clock_out_at = now() - interval '1 hour' where id = pg_temp.id('u_lou');
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_time_clock_recipients(pg_temp.ev('shift.no_show', pg_temp.id('s_ns')))), 0::bigint,
  'a no-show whose person has since clocked in for it: nobody');
select is((select count(*) from public.worker_time_clock_recipients(pg_temp.ev('time_punch.missed_clock_out', pg_temp.id('u_lou')))), 0::bigint,
  'a missed clock-out since closed: nobody');
select pg_temp.act_as('postgres');
update public.shifts set status = 'cancelled', cancelled_at = now() where id = pg_temp.id('s_off');
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_time_clock_recipients(pg_temp.ev('shift.no_show', pg_temp.id('s_off')))), 0::bigint,
  'a no-show whose shift was since cancelled: nobody');
select pg_temp.act_as('postgres');
update public.shifts set status = 'scheduled', cancelled_at = null, assigned_person_id = null where id = pg_temp.id('s_off');
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_time_clock_recipients(pg_temp.ev('shift.no_show', pg_temp.id('s_off')))), 0::bigint,
  'a no-show whose shift was since given up: nobody');
select pg_temp.act_as('postgres');
update public.time_punches set clock_out_at = null, clock_in_at = now() - interval '3 hours' where id = pg_temp.id('u_lou');
update public.role_assignments set location_id = pg_temp.id('loc_a2') where id = pg_temp.id('ra_locadmin_a1');
select pg_temp.act_as('service_role');
select is((select string_agg(format('%s %s', p.first_name, r.reason), ',' order by r.reason, p.first_name)
           from public.worker_time_clock_recipients(pg_temp.ev('time_punch.missed_clock_out', pg_temp.id('u_lou'))) r join public.people p on p.id = r.person_id),
  'Mia time_clock_admin,Olive time_clock_admin', 'a person who can no longer use the time clock there is not told of their own punch');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
