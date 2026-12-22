-- Phase 11 (20261225000300_readings_logs): the missed-log watch. Expected times on clock-change days, closures and opening
-- hours, flag_missed_readings (each missed slot once, with who was on duty; a covered slot, a draft, a type scheduled after
-- the slot, a location before the watch's first visit or before the module was switched back on: nothing; the hourly cap;
-- idempotent), missed checklist runs (the checklist sweep marks them missed and tells nobody, so the watch does, once),
-- event payloads of ids and times only, the worker functions, missed_logs_day (admin screen only: names of who was on duty),
-- and the two admin_attention counts with their null rules. Server key only for the sweep.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(60);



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
-- Expected times (owner): clock-change days in America/New_York
-- ===========================================================================
select is((select string_agg(to_char(s at time zone 'UTC', 'HH24:MI'), ',') from private.reading_type_slots(
             jsonb_populate_record(null::public.reading_types, '{"schedule_kind":"times","times":["01:30","02:30","03:30"],"days_of_week":[7]}'),
             'America/New_York', '2026-03-08 00:00-05', '2026-03-09 00:00-04') s),
  '06:30,07:30', 'spring forward: 02:30 does not exist and becomes 03:30, read once with 03:30');
select is((select string_agg(to_char(s at time zone 'UTC', 'HH24:MI'), ',') from private.reading_type_slots(
             jsonb_populate_record(null::public.reading_types, '{"schedule_kind":"every","every_minutes":60,"window_start":"00:00","window_end":"03:00","days_of_week":[7]}'),
             'America/New_York', '2026-11-01 00:00-04', '2026-11-02 00:00-05') s),
  '04:00,06:00,07:00,08:00', 'fall back: every hour from 00:00 to 03:00 is 4 times; 01:00 happens twice and is read once, as standard time');
select is((select count(*) from private.reading_type_slots(
             jsonb_populate_record(null::public.reading_types, '{"schedule_kind":"every","every_minutes":15,"window_start":"00:00","window_end":"23:45","days_of_week":[1,2,3,4,5,6,7]}'),
             'America/New_York', '2026-07-01 00:00-04', '2026-07-02 00:00-04')), 96::bigint, 'every 15 minutes all day: 96 times');
select is((select count(*) from private.reading_type_slots(
             jsonb_populate_record(null::public.reading_types, '{"schedule_kind":"times","times":["08:00"],"days_of_week":[1]}'),
             'America/New_York', '2026-07-01 00:00-04', '2026-07-08 00:00-04')), 1::bigint, 'only on its weekdays (one Monday in a week)');
select is((select count(*) from private.reading_type_slots(
             jsonb_populate_record(null::public.reading_types, '{"schedule_kind":"none"}'), 'America/New_York', '2026-07-01', '2026-07-08')),
  0::bigint, 'no schedule, no expected times');
-- Closures and opening hours: space_a1 is open 06:00-22:00 on Mondays (shared fixture) and closed all of 2030-01-01.
select is(private.reading_slot_open(jsonb_populate_record(null::public.reading_types, format('{"organization_id":"%s","location_id":"%s","space_id":"%s"}', pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'))::jsonb),
                                    'America/New_York', '2030-01-07 10:00-05'), true, 'inside the space''s Monday hours: open');
select is(private.reading_slot_open(jsonb_populate_record(null::public.reading_types, format('{"organization_id":"%s","location_id":"%s","space_id":"%s"}', pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'))::jsonb),
                                    'America/New_York', '2030-01-07 05:00-05'), false, 'before opening: closed');
select is(private.reading_slot_open(jsonb_populate_record(null::public.reading_types, format('{"organization_id":"%s","location_id":"%s","space_id":"%s"}', pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'))::jsonb),
                                    'America/New_York', '2030-01-08 10:00-05'), false, 'a sub-space follows its parent''s hours (none on Tuesday)');
select is(private.reading_slot_open(jsonb_populate_record(null::public.reading_types, format('{"organization_id":"%s","location_id":"%s"}', pg_temp.id('org_a'), pg_temp.id('loc_a2'))::jsonb),
                                    'America/Chicago', '2030-01-01 10:00-06'), false, 'a whole-location closure closes a type with no space');
select is(private.reading_slot_open(jsonb_populate_record(null::public.reading_types, format('{"organization_id":"%s","location_id":"%s"}', pg_temp.id('org_a'), pg_temp.id('loc_a2'))::jsonb),
                                    'America/Chicago', '2030-01-03 03:00-06'), true, 'a type with no space and no closure is always open');

-- ===========================================================================
-- Now-relative setup (owner)
-- ===========================================================================
-- The watch has visited every location for two days.
insert into private.missed_log_sweep_state (location_id, module_key, organization_id, started_at)
select l.id, m.k, l.organization_id, now() - interval '2 days' from public.locations l cross join (values ('readings'), ('checklists')) m (k)
where l.id in (pg_temp.id('loc_a1'), pg_temp.id('loc_b1'));
-- A1: m (missed 2 hours ago), c (covered by a reading 10 minutes after its time), d (a draft), n (scheduled since an hour ago).
select pg_temp.mktype('t_m', 'loc_a1', 'Free chlorine', array[pg_temp.lt('loc_a1', now() - interval '2 hours')], now() - interval '3 hours');
select pg_temp.mktype('t_c', 'loc_a1', 'Pool pH', array[pg_temp.lt('loc_a1', now() - interval '2 hours')], now() - interval '3 hours', 7, 8);
select pg_temp.mktype('t_d', 'loc_a1', 'Draft', array[pg_temp.lt('loc_a1', now() - interval '2 hours')], now() - interval '3 hours', 1, 3, null, 'draft');
select pg_temp.mktype('t_n', 'loc_a1', 'New one', array[pg_temp.lt('loc_a1', now() - interval '2 hours')], now() - interval '1 hour');
select pg_temp.mktype('t_g', 'loc_a1', 'Grace', array[pg_temp.lt('loc_a1', now() - interval '10 minutes')], now() - interval '3 hours');
select pg_temp.rd('rd_c', 't_c', 'p_staff_a1', 7.4, date_trunc('minute', now() - interval '2 hours') + interval '10 minutes');
-- A2 (never visited yet) and B1 (cap used up this hour).
select pg_temp.mktype('t_a2', 'loc_a2', 'A2 chlorine', array[pg_temp.lt('loc_a2', now() - interval '2 hours')], now() - interval '3 hours');
select pg_temp.mktype('t_b', 'loc_b1', 'B chlorine', array[pg_temp.lt('loc_b1', now() - interval '2 hours')], now() - interval '3 hours');
select count(public.consume_rate_limit('reading.missed', pg_temp.id('org_b')::text || ':' || pg_temp.id('loc_b1')::text, 30, 3600))
from generate_series(1, 30);
-- Who was on duty at A1: staff A1 (published shift covering the slot); the location admin's shift ended before it.
select pg_temp.mkshift('s_on', 'loc_a1', 'p_staff_a1', now() - interval '4 hours', now() + interval '1 hour');
select pg_temp.mkshift('s_off', 'loc_a1', 'p_locadmin_a1', now() - interval '6 hours', now() - interval '3 hours');
-- Missed checklist runs at A1: one marked missed 30 minutes ago, one due before the watch's first visit there.
insert into public.form_templates (id, organization_id, location_id, kind, name)
values (pg_temp.id('ft_x'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Opening checklist');
insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at)
values (pg_temp.id('fv_x'), pg_temp.id('org_a'), pg_temp.id('ft_x'), 1,
        '[{"key":"deck_clear","label":"Deck clear","type":"pass_fail"}]'::jsonb, 'published', now());
insert into public.checklist_assignments (id, organization_id, location_id, template_id, days_of_week, due_time, window_minutes)
values (pg_temp.id('ca_x'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_x'), '{1,2,3,4,5,6,7}', time '09:00', 60);
insert into public.checklist_runs (id, organization_id, location_id, assignment_id, template_version_id, due_at, opens_at, status, missed_at)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ca_x'), pg_temp.id('fv_x'), v.due, v.due - interval '1 hour',
       'missed', now() - interval '30 minutes'
from (values ('cr_m', now() - interval '2 hours'), ('cr_old', now() - interval '3 days')) v (k, due);

-- ===========================================================================
-- Only the server key
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.flag_missed_readings()$$), 'ERR 42501 permission denied for function flag_missed_readings', 'an org admin cannot run the watch');
select is(pg_temp.v($$(select count(*) from public.worker_reading_for_event(gen_random_uuid()))$$),
  'ERR 42501 permission denied for function worker_reading_for_event', 'nor read an event''s place');
select pg_temp.act_as('anon');
select is(pg_temp.v($$public.flag_missed_readings()$$), 'ERR 42501 permission denied for function flag_missed_readings', 'nor can anon');
select pg_temp.act_as_service('u_manager_a1');
select is(pg_temp.v($$public.flag_missed_readings()$$) ~ '^ERR 42501', true, 'the server key carrying a user''s token is refused');
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.flag_missed_readings(0)$$), 'ERR 22023 invalid limit', 'a limit of 0 is refused');
select is(pg_temp.v($$public.flag_missed_readings(5001)$$), 'ERR 22023 invalid limit', 'a limit over 5000 is refused');

-- ===========================================================================
-- The watch
-- ===========================================================================
select is(public.flag_missed_readings(), 2, 'the first run: one reading.missed (A1) and one checklist.missed (A1); B1 is capped');
select is(pg_temp.ocnt('reading_missed_slots', format('reading_type_id = %L', pg_temp.id('t_m'))), 1::bigint, 'the missed slot is recorded once');
select is(pg_temp.oval(format($$(select row(m.slot_at = %L::timestamptz, m.on_duty_person_ids = array[%L::uuid], m.event_id is not null) from public.reading_missed_slots m where m.reading_type_id = %L)$$,
                              (date_trunc('minute', (now() - interval '2 hours') at time zone 'America/New_York') at time zone 'America/New_York'), pg_temp.id('p_staff_a1'), pg_temp.id('t_m'))),
  '(t,t,t)', 'at its expected time, with who was on duty (staff A1, not the admin whose shift had ended) and its event');
select is(pg_temp.evs('reading.missed', (select pg_temp.oval(format('(select m.id from public.reading_missed_slots m where m.reading_type_id = %L)', pg_temp.id('t_m'))))::uuid), 1::bigint,
  'one reading.missed event');
select is(pg_temp.oval($$(select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k where e.type = 'reading.missed')$$),
  'anchor_at,location_id,missed_slot_id,reading_type_id,slot_at', 'its payload holds ids and times only (never who was on duty)');
select is(pg_temp.ocnt('reading_missed_slots', format('reading_type_id in (%L, %L, %L, %L)', pg_temp.id('t_c'), pg_temp.id('t_d'), pg_temp.id('t_n'), pg_temp.id('t_g'))), 0::bigint,
  'nothing for a covered slot, a draft, a type scheduled after its slot, or a slot still within its grace time');
select is(pg_temp.ocnt('reading_missed_slots', format('reading_type_id = %L', pg_temp.id('t_a2'))), 0::bigint,
  'nothing at A2 on the watch''s first visit there (time before it is ignored)');
select is(pg_temp.oval($$(select count(*) from private.missed_log_sweep_state s where s.location_id = pg_temp.id('loc_a2') and s.started_at = now())$$), '2',
  'which it records, for readings and checklists');
select is(pg_temp.oval(format($$(select m.event_id is null from public.reading_missed_slots m where m.reading_type_id = %L)$$, pg_temp.id('t_b'))), 'true',
  'B1''s missed slot is recorded without an event (its hourly cap is used up), so it is never sent later');
select is(pg_temp.oval($$(select count(*) from public.outbox_events e where e.type = 'reading.missed' and e.location_id = pg_temp.id('loc_b1'))$$), '0', 'and B1 gets no event');
select is(pg_temp.oval($$(select row(a.on_duty_person_ids = array[pg_temp.id('p_staff_a1')], a.event_id is not null)::text from public.checklist_missed_alerts a where a.run_id = pg_temp.id('cr_m'))$$),
  '(t,t)', 'the missed checklist run is recorded with who was on duty and its event');
select is(pg_temp.evs('checklist.missed', pg_temp.id('cr_m')), 1::bigint, 'one checklist.missed event');
select is(pg_temp.oval($$(select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k where e.type = 'checklist.missed')$$),
  'anchor_at,due_at,location_id,run_id', 'ids and times only');
select is(pg_temp.ocnt('checklist_missed_alerts', format('run_id = %L', pg_temp.id('cr_old'))), 0::bigint, 'nothing for a run due before the watch''s first visit');
select is(public.flag_missed_readings(), 0, 'a second run finds nothing (idempotent)');
select is(pg_temp.oval($$(select count(*) from public.outbox_events e where e.type in ('reading.missed', 'checklist.missed'))$$), '2',
  'a missed log is flagged once: still two events');
select is(pg_temp.ocnt('reading_missed_slots'), 2::bigint, 'and two missed slots in all (A1 and B1)');

-- Switched back on just now: nothing due before is reported.
select pg_temp.act_as('postgres');
select pg_temp.module('loc_b1', 'readings', false);
select pg_temp.mktype('t_b2', 'loc_b1', 'B pH', array[pg_temp.lt('loc_b1', now() - interval '2 hours')], now() - interval '3 hours', 7, 8);
select pg_temp.act_as('service_role');
select is(public.flag_missed_readings(), 0, 'with readings off at B1 nothing is flagged there');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_b1', 'readings', true);
select pg_temp.act_as('service_role');
select is(public.flag_missed_readings(), 0, 'switched back on now, the slot before the switch is not reported');
select pg_temp.act_as('postgres');
set local session_replication_role = replica;
update public.location_modules set updated_at = now() - interval '150 minutes' where location_id = pg_temp.id('loc_b1') and module_key = 'readings';
set local session_replication_role = origin;
select pg_temp.act_as('service_role');
select is(public.flag_missed_readings(), 0, 'switched on before the slot: found, recorded, but B1''s cap still holds the event back');
select is(pg_temp.ocnt('reading_missed_slots', format('reading_type_id = %L', pg_temp.id('t_b2'))), 1::bigint, 'the slot is recorded');

-- ===========================================================================
-- Worker functions
-- ===========================================================================
select pg_temp.act_as('postgres');
create temp table evm as select e.id from public.outbox_events e where e.type = 'reading.missed' and e.location_id = pg_temp.id('loc_a1');
grant select on evm to public;
create temp table evc as select e.id from public.outbox_events e where e.type = 'checklist.missed';
grant select on evc to public;
select pg_temp.act_as('service_role');
select is((select string_agg(r.reason, ',' order by r.person_id) from public.worker_reading_recipients((select id from evm)) r),
  'readings_admin,readings_admin,readings_admin', 'a missed reading tells the three readings admins at A1, once each');
select is((select count(*) from public.worker_reading_recipients((select id from evm)) r where r.person_id = pg_temp.id('p_staff_a1')), 0::bigint,
  'not staff (who was on duty is never told by the alert)');
select is((select row(f.kind, f.location_name, f.subject_name)::text from public.worker_reading_for_event((select id from evm)) f),
  '(missed,"A1 Arena","Free chlorine")', 'it names the type and the location (and the expected time)');
select is((select string_agg(r.reason, ',') from public.worker_reading_recipients((select id from evc)) r),
  'checklists_admin,checklists_admin,checklists_admin', 'a missed checklist tells the checklists admins at A1');
select is((select row(f.kind, f.subject_name)::text from public.worker_reading_for_event((select id from evc)) f),
  '(checklist_missed,"Opening checklist")', 'named by its checklist');
select pg_temp.act_as('postgres');
select pg_temp.rd('rd_late', 't_m', 'p_staff_a1', 2, date_trunc('minute', now() - interval '2 hours') + interval '20 minutes');
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_reading_recipients((select id from evm))), 0::bigint,
  'once a late reading covers the slot, nobody is told (the worker reads the current state)');

-- ===========================================================================
-- missed_logs_day and admin_attention
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.rd('rd_out', 't_c', 'p_staff_a1', 9, now() - interval '5 minutes', 'Added acid');
select pg_temp.mktype('t_m2', 'loc_a1', 'Cooler', array[pg_temp.lt('loc_a1', now() - interval '2 hours')], now() - interval '3 hours', null, 41);
select pg_temp.act_as('service_role');
select is(public.flag_missed_readings(), 1, 'another missed type at A1');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select string_agg(d.kind || ':' || d.subject_name || ':' || d.covered || ':' || d.flagged || ':' || array_to_string(d.on_duty_names, '/'), ',' order by d.kind, d.subject_name)
                     from public.missed_logs_day(pg_temp.id('loc_a1'), ((now() - interval '2 hours') at time zone 'America/New_York')::date) d where d.due_at > now() - interval '1 day')$$),
  'checklist:Opening checklist:false:true:Sam StaffA1,reading:Cooler:false:true:Sam StaffA1,reading:Free chlorine:true:true:Sam StaffA1',
  'the admin sees the day''s missed logs with who was on duty by name, and that a late reading covers one');
select is(pg_temp.v($$(select a.out_of_range_readings_today::text || ',' || a.missed_readings_today::text from public.admin_attention(pg_temp.id('loc_a1')) a)$$),
  -- (the missed slots were 2 hours ago: just after local midnight they are yesterday's)
  case when ((now() - interval '2 hours') at time zone 'America/New_York')::date = (now() at time zone 'America/New_York')::date then '1,1' else '1,0' end,
  'admin home: 1 out-of-range reading today and 1 missed reading not yet covered');
-- Review fix L6: who was on duty only for a caller who can also see the staff schedule at the location.
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'staff_schedule', false);
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select string_agg(d.kind || ':' || d.subject_name || ':' || d.covered || ':' || d.flagged || ':' || coalesce(array_to_string(d.on_duty_names, '/'), 'null'), ',' order by d.kind, d.subject_name)
                     from public.missed_logs_day(pg_temp.id('loc_a1'), ((now() - interval '2 hours') at time zone 'America/New_York')::date) d where d.due_at > now() - interval '1 day')$$),
  'checklist:Opening checklist:false:true:null,reading:Cooler:false:true:null,reading:Free chlorine:true:true:null',
  'without staff_schedule view the same rows come back, with no names');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'staff_schedule', true);
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select count(*) from public.missed_logs_day(pg_temp.id('loc_a1'), ((now() - interval '2 hours') at time zone 'America/New_York')::date) d
                     where d.due_at > now() - interval '1 day' and d.on_duty_names = array['Sam StaffA1'])$$),
  '3', 'twin: with staff_schedule view back, the names are back');
-- Review fix L5: a corrected reading and a slot of a draft or archived type are not counted.
select pg_temp.act_as('postgres');
insert into public.readings (id, organization_id, location_id, reading_type_id, value, unit, min_value, max_value, out_of_range,
                             taken_at, taken_by_person_id, client_submission_id, corrects_reading_id)
select pg_temp.id('rd_fix'), r.organization_id, r.location_id, r.reading_type_id, 7.5, r.unit, r.min_value, r.max_value, false,
       now() - interval '4 minutes', r.taken_by_person_id, gen_random_uuid(), r.id
from public.readings r where r.id = pg_temp.id('rd_out');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select a.out_of_range_readings_today::text from public.admin_attention(pg_temp.id('loc_a1')) a)$$),
  '0', 'admin home: an out-of-range reading corrected by a later one is not counted');
select pg_temp.act_as('postgres');
update public.reading_types set status = 'draft' where id = pg_temp.id('t_m2');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select a.missed_readings_today::text from public.admin_attention(pg_temp.id('loc_a1')) a)$$),
  '0', 'admin home: a missed slot of a type turned back to draft is not counted');
select pg_temp.act_as('postgres');
update public.reading_types set status = 'active', archived_at = now() where id = pg_temp.id('t_m2');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select a.missed_readings_today::text from public.admin_attention(pg_temp.id('loc_a1')) a)$$),
  '0', 'nor one of an archived type');
select pg_temp.act_as('postgres');
update public.reading_types set archived_at = null where id = pg_temp.id('t_m2');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select a.missed_readings_today::text from public.admin_attention(pg_temp.id('loc_a1')) a)$$),
  case when ((now() - interval '2 hours') at time zone 'America/New_York')::date = (now() at time zone 'America/New_York')::date then '1' else '0' end,
  'twin: active again, it counts');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select count(*) from public.missed_logs_day(pg_temp.id('loc_a1'), current_date))$$), 'ERR 42501 not allowed', 'staff cannot read who was on duty');
select is(pg_temp.cnt('reading_missed_slots'), 0::bigint, 'nor the watch''s memory');
select is(pg_temp.cnt('checklist_missed_alerts'), 0::bigint, 'of either kind');
select is(pg_temp.v($$(select coalesce(a.out_of_range_readings_today::text, 'null') || ',' || coalesce(a.missed_readings_today::text, 'null') from public.admin_attention(pg_temp.id('loc_a1')) a)$$),
  'null,null', 'staff (readings edit) get null for both counts');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$(select count(*) from public.missed_logs_day(pg_temp.id('loc_a1'), current_date))$$), 'ERR 42501 not allowed', 'nor another organization');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('reading_missed_slots'), 2::bigint, 'the readings admin reads A1''s missed slots');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'readings', false);
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select coalesce(a.out_of_range_readings_today::text, 'null') || ',' || coalesce(a.missed_readings_today::text, 'null') || ',' || a.missed_checklists_today from public.admin_attention(pg_temp.id('loc_a1')) a)$$),
  case when ((now() - interval '2 hours') at time zone 'America/New_York')::date = (now() at time zone 'America/New_York')::date then 'null,null,1' else 'null,null,0' end,
  'with readings off at A1 both counts are null (checklists unchanged)');
select is(pg_temp.v($$(select string_agg(d.kind, ',') from public.missed_logs_day(pg_temp.id('loc_a1'), ((now() - interval '2 hours') at time zone 'America/New_York')::date) d where d.due_at > now() - interval '1 day')$$),
  'checklist', 'and missed_logs_day shows the checklists only');

select * from finish();
rollback;
