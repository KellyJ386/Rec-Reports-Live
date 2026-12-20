-- Phase 11 (20261225000300_readings_logs): the readings module and its defaults, reading types (save, status, archive,
-- starters as drafts), who sees them, refusals (other location, other organization, aal1, anon), the module switch and
-- the readings_config write limit.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(61);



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
delete from public.readings;
delete from public.reading_missed_slots;
delete from public.reading_types;
delete from public.checklist_missed_alerts;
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

-- BEGIN P11 SETUP: byte-identical in every Phase 11 file (920-922). Helpers.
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
-- mktype: a reading type id(p_key) at a location (owner), active, 'times' at p_times on every day, scheduled since p_since.
create function pg_temp.mktype(p_key text, p_loc text, p_name text, p_times time[], p_since timestamptz,
                               p_min numeric default 1, p_max numeric default 3, p_space text default null,
                               p_status text default 'active') returns uuid language sql as $f$
  insert into public.reading_types (id, organization_id, location_id, space_id, name, unit, min_value, max_value, decimals,
                                    schedule_kind, times, days_of_week, status, scheduled_since)
  select pg_temp.id(p_key), l.organization_id, l.id, case when p_space is not null then pg_temp.id(p_space) end, p_name, 'ppm',
         p_min, p_max, 1, case when p_times is null then 'none' else 'times' end, p_times,
         case when p_times is not null then '{1,2,3,4,5,6,7}'::integer[] end, p_status, p_since
  from public.locations l where l.id = pg_temp.id(p_loc)
  returning id $f$;
-- lt: the local time of day (to the minute) of an instant at a location.
create function pg_temp.lt(p_loc text, p_at timestamptz) returns time language sql stable as $f$
  select date_trunc('minute', (p_at at time zone l.timezone))::time from public.locations l where l.id = pg_temp.id(p_loc) $f$;
-- rd: a reading id(p_key) written with the owner's rights (a fresh submission id).
create function pg_temp.rd(p_key text, p_type text, p_person text, p_value numeric, p_at timestamptz, p_note text default null)
returns uuid language sql as $f$
  insert into public.readings (id, organization_id, location_id, reading_type_id, value, unit, min_value, max_value, out_of_range,
                               action_note, taken_at, taken_by_person_id, client_submission_id)
  select pg_temp.id(p_key), t.organization_id, t.location_id, t.id, p_value, t.unit, t.min_value, t.max_value,
         (t.min_value is not null and p_value < t.min_value) or (t.max_value is not null and p_value > t.max_value),
         p_note, p_at, pg_temp.id(p_person), gen_random_uuid()
  from public.reading_types t where t.id = pg_temp.id(p_type)
  returning id $f$;
-- END P11 SETUP

-- ===========================================================================
-- The module and its defaults
-- ===========================================================================
select is((select name from public.modules where key = 'readings'), 'Readings', 'the readings module exists');
select is((select string_agg(r.key || '=' || d.level, ',' order by r.key) from public.role_default_permissions d
           join public.roles r on r.id = d.role_id where r.organization_id is null and d.module_key = 'readings'),
  'admin=admin,manager=admin,staff=edit,super_admin=admin', 'system roles: staff edit, manager and admin admin');
select pg_temp.act_as('u_orgadmin_a');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'readings')::text, 'admin', 'org admin A: readings admin at A1');
select pg_temp.act_as('u_staff_a1');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'readings')::text, 'edit', 'staff A1: readings edit at A1');
select pg_temp.act_as('u_manager_a1');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'readings')::text, 'admin', 'manager A1: readings admin at A1');

-- ===========================================================================
-- save_reading_type
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('t1', $$public.save_reading_type(pg_temp.id('loc_a1'), '  Pool pH ', null, 7.0, 7.8, 1, 'times', array[time '08:00', time '14:00'], null, null, null, array[1,2,3,4,5], 30, pg_temp.id('space_a1'))$$),
  '^[0-9a-f-]{36}$', 'a readings admin at A1 adds a reading type with fixed times');
select is(pg_temp.oval(format($$(select row(t.name, t.status, t.space_id = %L, t.scheduled_since = now(), t.created_by_person_id = %L) from public.reading_types t where t.id = %L)$$,
                              pg_temp.id('space_a1'), pg_temp.id('p_manager_a1'), pg_temp.gid('t1'))),
  '("Pool pH",active,t,t,t)', 'it is in use at once, the name trimmed, the space and the creator kept, watched from now');
select matches(pg_temp.keep('t2', $$public.save_reading_type(pg_temp.id('loc_a1'), 'Free chlorine', 'ppm', 1, 10, 1, 'every', null, 120, time '06:00', time '22:00', array[1,2,3,4,5,6,7], 20)$$),
  '^[0-9a-f-]{36}$', 'and one every 2 hours between two times');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'pool ph', null, 7, 8, 1, 'none', null, null, null, null, null, 30)$$),
  'ERR 22023 a reading with that name already exists', 'a name is unique at a location (any case)');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'Bad range', null, 8, 7, 1, 'none', null, null, null, null, null, 30)$$),
  'ERR 22023 the lowest safe value is above the highest', 'the lowest safe value cannot be above the highest');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'No days', null, 1, 2, 1, 'times', array[time '08:00'], null, null, null, null, 30)$$),
  'ERR 22023 choose 1 to 7 different days', 'a schedule needs days');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'Bad window', null, 1, 2, 1, 'every', null, 60, time '22:00', time '06:00', array[1], 30)$$),
  'ERR 22023 the first time must be before the last', 'a repeat needs its first time before its last');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'Too often', null, 1, 2, 1, 'every', null, 5, time '06:00', time '22:00', array[1], 30)$$),
  'ERR 22023 repeat every 15 to 720 minutes', 'at most every 15 minutes');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'Bad decimals', null, 1, 2, 4, 'none', null, null, null, null, null, 30)$$),
  'ERR 22023 decimals are 0 to 3', 'decimals are 0 to 3');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'Elsewhere', null, 1, 2, 1, 'none', null, null, null, null, null, 30, pg_temp.id('space_a2'))$$),
  'ERR 22023 unknown space at this location', 'a space of another location is refused');
select is(pg_temp.v(format($$public.save_reading_type(pg_temp.id('loc_a1'), 'Pool pH', null, 7.2, 7.8, 1, 'times', array[time '08:00', time '14:00'], null, null, null, array[1,2,3,4,5], 30, null, %L)$$, pg_temp.gid('t1'))),
  'ERR 22023 the space of a reading cannot change', 'the space of a reading type never changes');
select is(pg_temp.v(format($$public.save_reading_type(pg_temp.id('loc_a1'), 'Pool pH', null, 7.2, 7.8, 1, 'times', array[time '08:00', time '14:00'], null, null, null, array[1,2,3,4,5], 30, pg_temp.id('space_a1'), %L)$$, pg_temp.gid('t1'))),
  pg_temp.gid('t1')::text, 'a range change is saved');
select pg_temp.act_as('postgres');
update public.reading_types set scheduled_since = now() - interval '1 day' where id = pg_temp.gid('t1');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format($$public.save_reading_type(pg_temp.id('loc_a1'), 'Pool pH', null, 7.2, 7.6, 1, 'times', array[time '08:00', time '14:00'], null, null, null, array[1,2,3,4,5], 30, pg_temp.id('space_a1'), %L)$$, pg_temp.gid('t1'))),
  pg_temp.gid('t1')::text, 'another range change');
select is(pg_temp.oval(format($$(select t.scheduled_since < now() from public.reading_types t where t.id = %L)$$, pg_temp.gid('t1'))), 'true',
  'a range change keeps when the watch started');
select is(pg_temp.v(format($$public.save_reading_type(pg_temp.id('loc_a1'), 'Pool pH', null, 7.2, 7.6, 1, 'times', array[time '09:00'], null, null, null, array[1,2,3,4,5], 30, pg_temp.id('space_a1'), %L)$$, pg_temp.gid('t1'))),
  pg_temp.gid('t1')::text, 'a schedule change is saved');
select is(pg_temp.oval(format($$(select t.scheduled_since = now() from public.reading_types t where t.id = %L)$$, pg_temp.gid('t1'))), 'true',
  'and the watch starts again from now (nothing before the change is reported)');
select is(pg_temp.v(format($$public.save_reading_type(pg_temp.id('loc_a2'), 'Moved', null, 1, 2, 1, 'none', null, null, null, null, null, 30, null, %L)$$, pg_temp.gid('t2'))),
  'ERR 42501 not allowed', 'a type of another location cannot be changed through a location the caller does not admin');

-- Refusals
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'Staff type', null, 1, 2, 1, 'none', null, null, null, null, null, 30)$$),
  'ERR 42501 not allowed', 'staff (readings edit) cannot add a reading type');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'Other org', null, 1, 2, 1, 'none', null, null, null, null, null, 30)$$),
  'ERR 42501 not allowed', 'an admin of another organization is refused');
select is(pg_temp.v(format($$public.save_reading_type(pg_temp.id('loc_b1'), 'Steal', null, 1, 2, 1, 'none', null, null, null, null, null, 30, null, %L)$$, pg_temp.gid('t2'))),
  'ERR 42501 not allowed', 'and cannot change org A''s type through their own location');
select is(pg_temp.v($$public.save_reading_type(gen_random_uuid(), 'Nowhere', null, 1, 2, 1, 'none', null, null, null, null, null, 30)$$),
  'ERR 42501 not allowed', 'an unknown location gets the same answer');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'aal1', null, 1, 2, 1, 'none', null, null, null, null, null, 30)$$),
  'ERR 42501 not allowed', 'the org admin without a second factor is refused');
select pg_temp.act_as('anon');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'anon', null, 1, 2, 1, 'none', null, null, null, null, null, 30)$$),
  'ERR 42501 permission denied for function save_reading_type', 'anon cannot call it');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('reading_types'), 2::bigint, 'the manager sees the two types at A1');
select is(pg_temp.v($$public.archive_reading_type(null)$$), 'ERR 42501 not allowed', 'archive of nothing: not allowed');

-- ===========================================================================
-- Status, archive, drafts and who sees them
-- ===========================================================================
select is(pg_temp.v(format($$public.set_reading_type_status(%L, 'draft')$$, pg_temp.gid('t2'))), '', 'the admin turns a type back into a draft');
select is(pg_temp.v(format($$public.set_reading_type_status(%L, 'paused')$$, pg_temp.gid('t2'))), 'ERR 22023 choose in use or draft', 'only in use or draft');
select is(pg_temp.cnt('reading_types', format('id = %L', pg_temp.gid('t2'))), 1::bigint, 'a readings admin sees a draft');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('reading_types', format('id = %L', pg_temp.gid('t2'))), 0::bigint, 'staff do not see a draft');
select is(pg_temp.cnt('reading_types', format('id = %L', pg_temp.gid('t1'))), 1::bigint, 'staff at A1 see a type in use there');
select is(pg_temp.v(format($$public.set_reading_type_status(%L, 'active')$$, pg_temp.gid('t2'))), 'ERR 42501 not allowed', 'staff cannot turn a type on');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('reading_types'), 0::bigint, 'staff at A2 see no type of A1');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.cnt('reading_types'), 0::bigint, 'staff of org B see none of org A');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format($$public.set_reading_type_status(%L, 'active')$$, pg_temp.gid('t2'))), '', 'turned on again');
select is(pg_temp.oval(format($$(select t.scheduled_since = now() from public.reading_types t where t.id = %L)$$, pg_temp.gid('t2'))), 'true',
  'turning a type on starts its watch from now');
select is(pg_temp.v(format($$public.archive_reading_type(%L)$$, pg_temp.gid('t2'))), '', 'the admin archives a type');
select is(pg_temp.v(format($$public.save_reading_type(pg_temp.id('loc_a1'), 'Free chlorine', 'ppm', 1, 5, 1, 'none', null, null, null, null, null, 30, null, %L)$$, pg_temp.gid('t2'))),
  'ERR 22023 this reading is archived', 'an archived type cannot be changed');
select is(pg_temp.v(format($$public.set_reading_type_status(%L, 'draft')$$, pg_temp.gid('t2'))), 'ERR 22023 this reading is archived', 'nor turned into a draft');
select matches(pg_temp.keep('t3', $$public.save_reading_type(pg_temp.id('loc_a1'), 'Free chlorine', 'ppm', 1, 10, 1, 'none', null, null, null, null, null, 30)$$),
  '^[0-9a-f-]{36}$', 'its name is free again');
select is(pg_temp.v(format($$public.archive_reading_type(%L, false)$$, pg_temp.gid('t2'))), 'ERR 22023 a reading with that name already exists',
  'restoring needs a free name');

-- ===========================================================================
-- Starters
-- ===========================================================================
select is(pg_temp.v($$cardinality(public.apply_starter_reading_types(pg_temp.id('loc_a1'), array['pool_free_chlorine', 'pool_combined_chlorine', 'pool_ph', 'pool_total_alkalinity', 'pool_water_temperature', 'food_cooler', 'food_freezer', 'food_hot_holding']))$$),
  '8', 'the admin adds the eight starters');
select is(pg_temp.oval($$(select string_agg(t.starter_key || ':' || t.status || ':' || coalesce(t.min_value::text, '-') || '-' || coalesce(t.max_value::text, '-'), ',' order by t.starter_key)
                         from public.reading_types t where t.location_id = pg_temp.id('loc_a1') and t.starter_key is not null)$$),
  'food_cooler:draft:--41,food_freezer:draft:--0,food_hot_holding:draft:135--,pool_combined_chlorine:draft:--0.4,pool_free_chlorine:draft:1.0-10.0,pool_ph:draft:7.0-7.8,pool_total_alkalinity:draft:60-180,pool_water_temperature:draft:--104',
  'all drafts, with their typical safe ranges');
select is(pg_temp.oval($$(select string_agg(t.name, ',' order by t.name) from public.reading_types t where t.location_id = pg_temp.id('loc_a1') and t.starter_key in ('pool_ph', 'pool_free_chlorine'))$$),
  'Pool free chlorine,Pool pH (starter)', 'a starter whose name is in use gets " (starter)"');
select is(pg_temp.v($$public.apply_starter_reading_types(pg_temp.id('loc_a1'), array['food_cooler'])$$), '{}', 'a starter already added is skipped');
select is(pg_temp.v($$public.apply_starter_reading_types(pg_temp.id('loc_a1'), array['ice_depth'])$$), 'ERR 22023 choose starter readings from the list', 'only known starters');
select is(pg_temp.v($$public.apply_starter_reading_types(pg_temp.id('loc_a1'), array['food_cooler', 'food_cooler'])$$), 'ERR 22023 choose starter readings from the list', 'each once');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.apply_starter_reading_types(pg_temp.id('loc_a1'), array['food_cooler'])$$), 'ERR 42501 not allowed', 'staff cannot add starters');
select is(pg_temp.cnt('reading_types', 'starter_key is not null'), 0::bigint, 'and do not see them (drafts)');

-- ===========================================================================
-- No direct writes; the module switch; the write limit
-- ===========================================================================
select is(pg_temp.affected($$insert into public.reading_types (organization_id, location_id, name) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Direct')$$),
  -1::bigint, 'no direct insert');
select is(pg_temp.affected(format($$update public.reading_types set name = 'X' where id = %L$$, pg_temp.gid('t1'))), -1::bigint, 'no direct update');
select is(pg_temp.affected('delete from public.reading_types'), -1::bigint, 'no direct delete');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'readings', false);
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'Off', null, 1, 2, 1, 'none', null, null, null, null, null, 30)$$),
  'ERR 42501 not allowed', 'with readings off at A1 the admin cannot add a type there');
select is(pg_temp.cnt('reading_types'), 0::bigint, 'and sees none there');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a2'), 'At A2', null, 1, 2, 1, 'none', null, null, null, null, null, 30)$$) ~ '^[0-9a-f-]{36}$', true,
  'twin: A2 is not affected');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'readings', true);
select pg_temp.fill('readings_config', 'u_manager_a1');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.save_reading_type(pg_temp.id('loc_a1'), 'Limited', null, 1, 2, 1, 'none', null, null, null, null, null, 30)$$),
  'ERR PT429 slow down', 'the readings_config write limit applies');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log a where a.table_name = 'reading_types' and a.row_id = pg_temp.gid('t1')::text) >= 1, true,
  'reading type changes are in the audit log');

select * from finish();
rollback;
