-- Phase 11 (20261225000300_readings_logs): record_reading (readings edit, server time or an earlier time at most 4 hours
-- back, the required submission id and replays, rounding, the "what was done" note when out of range), reading.out_of_range
-- once per reading (ids and times only; not for a late entry or the correction of an out-of-range reading; the per-person and
-- per-location hourly caps), corrections, append-only readings, who reads them, readings_day, the audit redaction, the
-- reading_record write limit and the worker functions for the alert.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(72);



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

-- Types at A1 (owner): T (1 to 3 ppm, 1 decimal), U (no range), a draft D; one at B1.
select pg_temp.mktype('t_t', 'loc_a1', 'Free chlorine', null, now(), 1, 3);
select pg_temp.mktype('t_u', 'loc_a1', 'Water clarity', null, now(), null, null);
select pg_temp.mktype('t_w', 'loc_a1', 'Combined chlorine', null, now(), null, 0.4);
select pg_temp.mktype('t_d', 'loc_a1', 'Draft one', null, now(), 1, 3, null, 'draft');
select pg_temp.mktype('t_b', 'loc_b1', 'B chlorine', null, now(), 1, 3);

-- ===========================================================================
-- Recording
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('r1', $$public.record_reading(pg_temp.id('t_t'), 2.04, pg_temp.id('csid_r1'))$$), '^[0-9a-f-]{36}$',
  'staff (readings edit) record a reading');
select is(pg_temp.oval(format($$(select row(r.value, r.out_of_range, r.taken_at = now(), r.taken_by_person_id = %L, r.min_value, r.max_value, r.unit, r.events_capped) from public.readings r where r.id = %L)$$,
                              pg_temp.id('p_staff_a1'), pg_temp.gid('r1'))),
  '(2.0,f,t,t,1,3,ppm,f)', 'rounded to the type''s decimals, server time, the taker, the range then copied');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 9, pg_temp.id('csid_r1'))$$), pg_temp.gid('r1')::text,
  'the same submission id again gets the first reading back');
select is(pg_temp.ocnt('readings', format('taken_by_person_id = %L', pg_temp.id('p_staff_a1'))), 1::bigint, 'and nothing new is written');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_u'), 9, pg_temp.id('csid_r1'))$$), 'ERR 22023 that submission id was already used',
  'a submission id used for another type is refused');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 2, null)$$), 'ERR 22023 a reading needs a submission id', 'a submission id is required');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_d'), 2, gen_random_uuid())$$), 'ERR 22023 this reading is not in use yet', 'a draft type takes no reading');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), null, gen_random_uuid())$$), 'ERR 22023 enter a number', 'a value is required');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 2, gen_random_uuid(), now() + interval '1 minute')$$),
  'ERR 22023 the reading time is in the future', 'a reading time cannot be later than now');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 2, gen_random_uuid(), now() - interval '4 hours 1 minute')$$),
  'ERR 22023 the reading time is more than 4 hours ago', 'nor more than 4 hours back');
select matches(pg_temp.keep('r2', $$public.record_reading(pg_temp.id('t_t'), 2.5, gen_random_uuid(), now() - interval '30 minutes', '  checked twice  ')$$),
  '^[0-9a-f-]{36}$', 'an earlier time within 4 hours, with an optional note');
select is(pg_temp.oval(format($$(select row(r.taken_at = now() - interval '30 minutes', r.action_note) from public.readings r where r.id = %L)$$, pg_temp.gid('r2'))),
  '(t,"checked twice")', 'the time and the trimmed note are kept');

-- Out of range
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 0.5, gen_random_uuid())$$), 'ERR 22023 say what was done (1 to 500 characters)',
  'out of range needs what was done');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 0.5, gen_random_uuid(), null, '   ')$$), 'ERR 22023 say what was done (1 to 500 characters)',
  'a blank note is no note');
select is(pg_temp.v(format($$public.record_reading(pg_temp.id('t_t'), 0.5, gen_random_uuid(), null, %L)$$, repeat('x', 501))),
  'ERR 22023 a note can have at most 500 characters', 'a note has at most 500 characters');
select matches(pg_temp.keep('r3', $$public.record_reading(pg_temp.id('t_t'), 0.5, pg_temp.id('csid_r3'), null, 'Added chlorine, closed lane 1')$$),
  '^[0-9a-f-]{36}$', 'an out-of-range reading with what was done');
select is(pg_temp.oval(format($$(select row(r.out_of_range, r.events_capped) from public.readings r where r.id = %L)$$, pg_temp.gid('r3'))), '(t,f)',
  'it is marked out of range');
select is(pg_temp.evs('reading.out_of_range', pg_temp.gid('r3')), 1::bigint, 'one reading.out_of_range event');
select is(pg_temp.oval(format($$(select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k where e.id = %L)$$,
                              pg_temp.ev('reading.out_of_range', pg_temp.gid('r3')))),
  'anchor_at,location_id,reading_id,reading_type_id', 'its payload holds ids and the time only (no value, no note, no person)');
select is(pg_temp.oval(format($$(select row(e.entity_table, e.location_id = %L, e.payload->>'reading_id' = %L) from public.outbox_events e where e.id = %L)$$,
                              pg_temp.id('loc_a1'), pg_temp.gid('r3'), pg_temp.ev('reading.out_of_range', pg_temp.gid('r3')))),
  '(readings,t,t)', 'about the reading, at its location');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 0.5, pg_temp.id('csid_r3'), null, 'Added chlorine, closed lane 1')$$), pg_temp.gid('r3')::text,
  'sent again (a phone retry): the same reading');
select is(pg_temp.evs('reading.out_of_range', pg_temp.gid('r3')), 1::bigint, 'and still one event: an out-of-range reading alerts once');
select is(pg_temp.oval($$(select count(*) from public.outbox_events e where e.type = 'reading.out_of_range')$$), '1', 'in range readings alerted nothing');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_u'), -55.5, gen_random_uuid())$$) ~ '^[0-9a-f-]{36}$', true, 'a type with no range is never out of range');
select matches(pg_temp.keep('r_late', $$public.record_reading(pg_temp.id('t_w'), 0.9, gen_random_uuid(), now() - interval '3 hours', 'Shocked the pool')$$),
  '^[0-9a-f-]{36}$', 'an out-of-range reading taken 3 hours ago (entered late)');
select is(pg_temp.oval(format($$(select row(r.out_of_range, r.events_capped) from public.readings r where r.id = %L)$$, pg_temp.gid('r_late'))), '(t,f)',
  'is out of range but not held back');
select is(pg_temp.evs('reading.out_of_range', pg_temp.gid('r_late')), 0::bigint, 'and is no alert (taken more than 2 hours ago)');

-- Corrections
select matches(pg_temp.keep('r4', format($$public.record_reading(pg_temp.id('t_t'), 0.6, gen_random_uuid(), null, 'Retested, same', %L)$$, pg_temp.gid('r3'))),
  '^[0-9a-f-]{36}$', 'the taker corrects their out-of-range reading');
select is(pg_temp.evs('reading.out_of_range', pg_temp.gid('r4')), 0::bigint, 'a correction of an out-of-range reading does not alert again');
select is(pg_temp.ocnt('readings', format('id = %L', pg_temp.gid('r3'))), 1::bigint, 'the original stays');
select is(pg_temp.v(format($$public.record_reading(pg_temp.id('t_u'), 1, gen_random_uuid(), null, null, %L)$$, pg_temp.gid('r1'))),
  'ERR 22023 that is not an earlier reading of this kind', 'a correction is of the same type');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('rm', $$public.record_reading(pg_temp.id('t_u'), 4, gen_random_uuid())$$), '^[0-9a-f-]{36}$', 'the manager records one');
select matches(pg_temp.keep('r5', format($$public.record_reading(pg_temp.id('t_t'), 0.4, gen_random_uuid(), null, 'Was wrong, retested', %L)$$, pg_temp.gid('r1'))),
  '^[0-9a-f-]{36}$', 'a readings admin corrects staff''s in-range reading with an out-of-range one');
select is(pg_temp.evs('reading.out_of_range', pg_temp.gid('r5')), 1::bigint, 'which alerts (the first was in range)');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format($$public.record_reading(pg_temp.id('t_u'), 5, gen_random_uuid(), null, null, %L)$$, pg_temp.gid('rm'))),
  'ERR 42501 only the person who took it or a readings admin can correct a reading', 'staff cannot correct someone else''s reading');

-- Refusals
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_b'), 2, gen_random_uuid())$$), 'ERR 42501 not allowed', 'staff A1 cannot record at B1');
select is(pg_temp.v($$public.record_reading(gen_random_uuid(), 2, gen_random_uuid())$$), 'ERR 42501 not allowed', 'an unknown type gets the same answer');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 2, gen_random_uuid())$$), 'ERR 42501 not allowed', 'staff at A2 cannot record at A1');
select pg_temp.act_as('u_platform');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 2, gen_random_uuid())$$), 'ERR 42501 not allowed', 'a platform admin (no person here) cannot record');
select pg_temp.act_as('u_disabled_a');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 2, gen_random_uuid())$$), 'ERR 42501 not allowed', 'a disabled account cannot record');
select pg_temp.act_as('anon');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 2, gen_random_uuid())$$), 'ERR 42501 permission denied for function record_reading', 'anon cannot');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'readings', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 2, gen_random_uuid())$$), 'ERR 42501 not allowed', 'with readings off at A1 nobody records there');
select is(pg_temp.cnt('readings'), 0::bigint, 'and the readings there are not shown');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'readings', true);

-- ===========================================================================
-- Caps: 2 per person per hour (the first of a type each hour exempt), 20 per location per hour
-- ===========================================================================
select pg_temp.mktype('t_c1', 'loc_a1', 'Cooler', null, now(), null, 41);
select pg_temp.mktype('t_c2', 'loc_a1', 'Freezer', null, now(), null, 0);
select pg_temp.act_as('u_staff_a1');
-- staff A1 has used 1 of their 2 (r3, the first of t_t this hour, counted anyway).
select pg_temp.keep('c1', $$public.record_reading(pg_temp.id('t_c1'), 50, gen_random_uuid(), null, 'Moved food')$$);
select pg_temp.keep('c2', $$public.record_reading(pg_temp.id('t_c1'), 51, gen_random_uuid(), null, 'Moved food')$$);
select pg_temp.keep('c3', $$public.record_reading(pg_temp.id('t_c2'), 9, gen_random_uuid(), null, 'Called repair')$$);
select is(pg_temp.oval(format($$(select string_agg(r.events_capped::text, ',' order by x.n) from unnest(array[%L, %L, %L]::uuid[]) with ordinality x (id, n) join public.readings r on r.id = x.id)$$,
                              pg_temp.gid('c1'), pg_temp.gid('c2'), pg_temp.gid('c3'))),
  'false,true,false', 'the first of a type each hour alerts, the person''s third alert of the hour is held back, the first of another type still alerts');
select is(pg_temp.evs('reading.out_of_range', pg_temp.gid('c2')), 0::bigint, 'no event for the held-back one');
select is(pg_temp.evs('reading.out_of_range', pg_temp.gid('c3')), 1::bigint, 'one for the first freezer alert');
select pg_temp.act_as('postgres');
select count(public.consume_rate_limit('readings.out_of_range', pg_temp.id('org_a')::text || ':' || pg_temp.id('loc_a1')::text, 20, 3600))
from generate_series(1, 20);
select pg_temp.mktype('t_c3', 'loc_a1', 'Hot holding', null, now(), 135, null);
select pg_temp.act_as('u_manager_a1');
select pg_temp.keep('c4', $$public.record_reading(pg_temp.id('t_c3'), 120, gen_random_uuid(), null, 'Reheated')$$);
select is(pg_temp.oval(format($$(select r.events_capped from public.readings r where r.id = %L)$$, pg_temp.gid('c4'))), 'true',
  'with A1''s 20 alerts this hour used, even the first of a type is held back');
select is(pg_temp.evs('reading.out_of_range', pg_temp.gid('c4')), 0::bigint, 'and sends nothing');

-- ===========================================================================
-- Append-only; who reads readings
-- ===========================================================================
select pg_temp.act_as('postgres');
select throws_ok(format($$update public.readings set value = 1 where id = %L$$, pg_temp.gid('r1')), null, null, 'a reading cannot be updated, even by the owner');
select throws_ok(format($$delete from public.readings where id = %L$$, pg_temp.gid('r1')), null, null, 'nor deleted');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.affected(format($$update public.readings set value = 1 where id = %L$$, pg_temp.gid('r1'))), -1::bigint, 'staff have no update');
select is(pg_temp.affected($$insert into public.readings (organization_id, location_id, reading_type_id, value, out_of_range, taken_at, taken_by_person_id, client_submission_id) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('t_u'), 1, false, now(), pg_temp.id('p_staff_a1'), gen_random_uuid())$$),
  -1::bigint, 'nor insert');
select is(pg_temp.cnt('readings', format('id = %L', pg_temp.gid('rm'))), 1::bigint, 'staff at A1 read the readings there');
select is(pg_temp.v(format($$(select r.value from public.readings r where r.id = %L)$$, pg_temp.gid('r1'))), '2.0',
  'staff read a reading''s value');
select is(pg_temp.v(format($$(select r.action_note from public.readings r where r.id = %L)$$, pg_temp.gid('r2'))),
  'ERR 42501 permission denied for table readings', 'but never what was done (no column grant)');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format($$(select r.action_note from public.readings r where r.id = %L)$$, pg_temp.gid('r2'))),
  'ERR 42501 permission denied for table readings', 'nor a readings admin: the note comes through readings_day only');
select pg_temp.act_as('u_staff_a1');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('readings'), 0::bigint, 'staff at A2 read none of A1');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('readings'), 0::bigint, 'org B reads none of org A');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log a where a.table_name = 'readings' and a.row_id = pg_temp.gid('r3')::text) >= 1, true,
  'a reading is in the audit log');
select is((select count(*) from public.audit_log a where a.table_name = 'readings' and coalesce(a.new_row::text, '') ilike '%closed lane 1%'), 0::bigint,
  'but never what was done (action_note is redacted)');

-- ===========================================================================
-- readings_day (readings admin)
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select count(*) from public.readings_day(pg_temp.id('loc_a1'), (now() at time zone 'America/New_York')::date) d where d.reading_id = pg_temp.gid('r3') and d.taken_by_name = 'Sam StaffA1' and d.corrected and d.action_note = 'Added chlorine, closed lane 1')$$),
  '1', 'the admin reads the day''s readings with who took them, the note and whether it was corrected');
select is(pg_temp.v($$(select count(*) from public.readings_day(pg_temp.id('loc_a1'), (now() at time zone 'America/New_York')::date - 2))$$), '0',
  'another day has none');
select is(pg_temp.v($$(select count(*) from public.readings_day(pg_temp.id('loc_a1'), 'infinity'::date))$$), 'ERR 22023 invalid date', 'a date is required');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select count(*) from public.readings_day(pg_temp.id('loc_a1'), current_date))$$), 'ERR 42501 not allowed', 'staff cannot read it');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$(select count(*) from public.readings_day(pg_temp.id('loc_a1'), current_date))$$), 'ERR 42501 not allowed', 'nor another organization');

-- ===========================================================================
-- The write limit (a replay is free)
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.fill('reading_record', 'u_staff_a1');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_u'), 1, gen_random_uuid())$$), 'ERR PT429 slow down', 'the reading_record write limit applies');
select is(pg_temp.v($$public.record_reading(pg_temp.id('t_t'), 9, pg_temp.id('csid_r1'))$$), pg_temp.gid('r1')::text, 'a replay still answers');

-- ===========================================================================
-- Worker functions for reading.out_of_range
-- ===========================================================================
select pg_temp.act_as('service_role');
select is((select string_agg(r.person_id::text || ':' || r.reason, ',' order by r.person_id) from public.worker_reading_recipients(pg_temp.ev('reading.out_of_range', pg_temp.gid('r3'))) r),
  (select string_agg(x::text || ':readings_admin', ',' order by x) from unnest(array[pg_temp.id('p_orgadmin_a'), pg_temp.id('p_locadmin_a1'), pg_temp.id('p_manager_a1')]) x),
  'the readings admins at A1 are told, once each (not the staff who took it)');
select is((select count(*) from public.worker_reading_recipients(pg_temp.ev('reading.out_of_range', pg_temp.gid('r5'))) r where r.person_id = pg_temp.id('p_manager_a1')),
  0::bigint, 'the admin who took a reading is not told about it');
select is((select row(f.kind, f.location_name, f.subject_name, f.at::text = pg_temp.oval(format('(select r.taken_at from public.readings r where r.id = %L)', pg_temp.gid('r3'))))::text
           from public.worker_reading_for_event(pg_temp.ev('reading.out_of_range', pg_temp.gid('r3'))) f),
  '(out_of_range,"A1 Arena","Free chlorine",t)', 'the event names the type, the location and the time (nothing else)');
select is((select count(*) from public.worker_reading_recipients(gen_random_uuid())), 0::bigint, 'an unknown event has no recipients');
select pg_temp.act_as_service('u_manager_a1');
select is(pg_temp.v($$(select count(*) from public.worker_reading_recipients(gen_random_uuid()))$$) ~ '^ERR 42501', true,
  'the server key carrying a user''s token is refused');

select * from finish();
rollback;
