-- Phase 5c (20261213000100_time_clock): the flags of time_clock_day (late, early out, no-show, missed clock-out, unscheduled),
-- local days across the clock changes, who may read a day, my_punches (own punches only, at most 31 days, local dates), and the
-- two admin_attention counts (time_clock admins only).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(42);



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

-- A1 is America/New_York. Wednesday 2026-06-10 (EDT, UTC-4), owner rows. Sam = staff A1, Mia = manager A1, Lou = location
-- admin A1, Sue = staff A2 (not at A1: cannot use the time clock there).
select pg_temp.mkshift('j_nouser', 'loc_a1', 'p_staff_a2',   '2026-06-10 06:00-04', '2026-06-10 07:00-04');
select pg_temp.mkshift('j_late',   'loc_a1', 'p_staff_a1',   '2026-06-10 09:00-04', '2026-06-10 13:00-04');
select pg_temp.mkshift('j_ontime', 'loc_a1', 'p_manager_a1', '2026-06-10 09:00-04', '2026-06-10 17:00-04');
select pg_temp.mkshift('j_early',  'loc_a1', 'p_staff_a1',   '2026-06-10 14:00-04', '2026-06-10 18:00-04');
select pg_temp.mkshift('j_split',  'loc_a1', 'p_manager_a1', '2026-06-10 18:00-04', '2026-06-10 23:00-04');
select pg_temp.mkshift('j_noshow', 'loc_a1', 'p_staff_a1',   '2026-06-10 19:00-04', '2026-06-10 20:00-04');
select pg_temp.mkshift('j_ov',     'loc_a1', 'p_staff_a1',   '2026-06-10 21:00-04', '2026-06-10 22:00-04');
select pg_temp.mkshift('j_open',   'loc_a1', null,           '2026-06-10 12:00-04', '2026-06-10 13:00-04');
select pg_temp.mkshift('j_cancel', 'loc_a1', 'p_staff_a1',   '2026-06-10 07:00-04', '2026-06-10 08:00-04');
update public.shifts set status = 'cancelled', cancelled_at = now() where id = pg_temp.id('j_cancel');
select pg_temp.punch('k_late',   'p_staff_a1',   'loc_a1', '2026-06-10 09:06-04', '2026-06-10 13:00-04', 0, 'j_late');
select pg_temp.punch('k_ontime', 'p_manager_a1', 'loc_a1', '2026-06-10 09:05-04', '2026-06-10 16:55-04', 30, 'j_ontime');
select pg_temp.punch('k_early',  'p_staff_a1',   'loc_a1', '2026-06-10 13:55-04', '2026-06-10 17:54-04', 0, 'j_early');
select pg_temp.punch('k_split1', 'p_manager_a1', 'loc_a1', '2026-06-10 18:10-04', '2026-06-10 20:00-04', 0, 'j_split');
select pg_temp.punch('k_split2', 'p_manager_a1', 'loc_a1', '2026-06-10 20:30-04', '2026-06-10 22:00-04', 0, 'j_split');
select pg_temp.punch('k_ov',     'p_staff_a1',   'loc_a1', '2026-06-10 20:50-04', '2026-06-10 22:05-04');
select pg_temp.punch('k_open',   'p_locadmin_a1','loc_a1', '2026-06-10 23:30-04', null);
insert into public.time_punch_edits (organization_id, location_id, punch_id, old_clock_in_at, old_clock_out_at, old_break_minutes,
                                     new_clock_in_at, new_clock_out_at, new_break_minutes, reason, edited_by_person_id)
select p.organization_id, p.location_id, p.id, p.clock_in_at, p.clock_out_at, 0, p.clock_in_at, p.clock_out_at, 30, 'Lunch', pg_temp.id('p_orgadmin_a')
from public.time_punches p where p.id = pg_temp.id('k_ontime');

-- day: the flags of time_clock_day as text, one row per line: name, local time (punch, else shift), late, early out, no show,
-- missed clock-out, unscheduled.
create function pg_temp.day(p_loc text, p_date date, p_tz text default 'America/New_York') returns text language sql as $f$
  select coalesce(string_agg(format('%s %s %s%s%s%s%s', d.person_name, to_char(coalesce(d.clock_in_at, d.shift_starts_at) at time zone p_tz, 'MM-DD HH24:MI'),
                                    d.late::int, d.early_out::int, d.no_show::int, d.missed_clock_out::int, d.unscheduled::int), E'\n'), '')
  from public.time_clock_day(pg_temp.id(p_loc), p_date) d $f$;
grant execute on function pg_temp.day(text, date, text) to public;

-- ===========================================================================
-- time_clock_day: the flags of an ordinary day
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.day('loc_a1', date '2026-06-10'),
  E'Sue StaffA2 06-10 06:00 00000\nMia ManagerA1 06-10 09:05 00000\nSam StaffA1 06-10 09:06 10000\nSam StaffA1 06-10 13:55 01000\n'
  'Mia ManagerA1 06-10 18:10 10000\nMia ManagerA1 06-10 20:30 01000\nSam StaffA1 06-10 19:00 00100\nSam StaffA1 06-10 20:50 00001\nLou LocAdminA1 06-10 23:30 00011',
  'the day at A1: late after 5 minutes (not at 5), early out more than 5 minutes before the end (not at 5), late only on the first and early out only on the last punch of a split shift, a no-show, an unlinked punch over a shift (unscheduled; that shift is no no-show), an open punch over 16 hours; a shift of someone who cannot use the time clock here is no no-show; open and cancelled shifts are left out');
select is(pg_temp.oval($$(select count(*) from public.time_clock_day(pg_temp.id('loc_a1'), date '2026-06-10') d where d.shift_id = pg_temp.id('j_ov'))$$), '0',
  'the shift covered by an unlinked punch has no row of its own');
select is((select row(d.person_id = pg_temp.id('p_manager_a1'), d.position_name, d.shift_starts_at = timestamptz '2026-06-10 09:00-04',
                      d.shift_ends_at = timestamptz '2026-06-10 17:00-04', d.break_minutes, d.source, d.edited)::text
           from public.time_clock_day(pg_temp.id('loc_a1'), date '2026-06-10') d where d.punch_id = pg_temp.id('k_ontime')),
  '(t,"Guard loc_a1",t,t,30,app,t)', 'a punch row carries the shift, the position, the break, the source and edited (it has a fix)');
select is((select string_agg(d.edited::text, ',') from public.time_clock_day(pg_temp.id('loc_a1'), date '2026-06-10') d where d.punch_id is not null and d.punch_id <> pg_temp.id('k_ontime')),
  'false,false,false,false,false,false', 'the other punches are not edited');
select is(pg_temp.day('loc_a1', date '2026-06-11'), '', 'the next day at A1 is empty (an open punch belongs to the day it began)');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.day('loc_a2', date '2026-06-10', 'America/Chicago'), '', 'A2 shows nothing of A1');

-- ===========================================================================
-- Clock-change days (A1, America/New_York)
-- ===========================================================================
select pg_temp.act_as('postgres');
-- Spring forward, Sunday 2026-03-08 (23 hours: 05:00Z to 04:00Z). Sam's shift 01:00 EST to 05:00 EDT is 3 real hours.
select pg_temp.mkshift('d_spring', 'loc_a1', 'p_staff_a1', '2026-03-08 06:00+00', '2026-03-08 09:00+00');
select pg_temp.punch('q_spring', 'p_staff_a1', 'loc_a1', '2026-03-08 06:04+00', '2026-03-08 08:50+00', 0, 'd_spring');
select pg_temp.punch('q_late_s', 'p_staff_a1', 'loc_a1', '2026-03-09 03:50+00', '2026-03-09 04:00+00');   -- 23:50 EDT on Mar 8
select pg_temp.punch('q_next_s', 'p_manager_a1', 'loc_a1', '2026-03-09 04:30+00', '2026-03-09 05:30+00'); -- 00:30 EDT on Mar 9
select pg_temp.mkshift('d_eve', 'loc_a1', 'p_manager_a1', '2026-03-08 04:30+00', '2026-03-08 05:00+00');  -- 23:30 EST on Mar 7
-- Fall back, Sunday 2026-11-01 (25 hours: 04:00Z to 05:00Z). Sam's shift 00:30 EDT to 05:00 EST is 5.5 real hours.
select pg_temp.mkshift('d_fall', 'loc_a1', 'p_staff_a1', '2026-11-01 04:30+00', '2026-11-01 10:00+00');
select pg_temp.punch('q_fall', 'p_staff_a1', 'loc_a1', '2026-11-01 06:30+00', '2026-11-01 10:00+00', 0, 'd_fall');  -- in at 01:30 EST
select pg_temp.punch('q_late_f', 'p_staff_a1', 'loc_a1', '2026-11-02 04:30+00', '2026-11-02 04:45+00');  -- 23:30 EST on Nov 1
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.day('loc_a1', date '2026-03-08'), E'Sam StaffA1 03-08 01:04 01000\nSam StaffA1 03-08 23:50 00001',
  'spring forward: the 23-hour day holds the 01:00 EST shift (10 minutes early out, by real time) and the 23:50 EDT punch');
select is(pg_temp.day('loc_a1', date '2026-03-09'), 'Mia ManagerA1 03-09 00:30 00001',
  'the 00:30 EDT punch is on March 9 (a 24-hour day from midnight EST would have put it on March 8)');
select is(pg_temp.day('loc_a1', date '2026-03-07'), 'Mia ManagerA1 03-07 23:30 00100',
  'the 23:30 EST shift is a no-show of March 7 (its UTC date is March 8)');
select is(pg_temp.day('loc_a1', date '2026-11-01'), E'Sam StaffA1 11-01 01:30 10000\nSam StaffA1 11-01 23:30 00001',
  'fall back: the 25-hour day holds the shift (in 2 real hours late at 01:30 EST, out on time) and the 23:30 EST punch');
select is(pg_temp.day('loc_a1', date '2026-11-02'), '', 'the 23:30 EST punch is not on November 2 (a 24-hour day would have moved it)');
select is(pg_temp.oval($$(select row(p.clock_out_at - p.clock_in_at)::text from public.time_punches p where p.id = pg_temp.id('q_spring'))$$), '(02:46:00)',
  'durations are real time: the spring punch is 2 h 46 min, not the 3 h 46 min the wall clock shows');

-- ===========================================================================
-- time_clock_day: who may call it
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select cmp_ok(length(pg_temp.day('loc_a1', date '2026-06-10')), '>', 0, 'the org admin reads the day at A1');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select count(*) from public.time_clock_day(pg_temp.id('loc_a1'), date '2026-06-10'))$$), 'ERR 42501 not allowed',
  'staff A1 (time_clock edit) cannot read the day');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select count(*) from public.time_clock_day(pg_temp.id('loc_a2'), date '2026-06-10'))$$), 'ERR 42501 not allowed',
  'manager A1 cannot read A2');
select is(pg_temp.v($$(select count(*) from public.time_clock_day(pg_temp.id('loc_a1'), null))$$), 'ERR 22023 invalid date', 'a date is required');
select is(pg_temp.v($$(select count(*) from public.time_clock_day(pg_temp.id('loc_a1'), 'infinity'))$$), 'ERR 22023 invalid date', 'a finite one');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$(select count(*) from public.time_clock_day(pg_temp.id('loc_a1'), date '2026-06-10'))$$), 'ERR 42501 not allowed',
  'org admin B cannot read org A');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.v($$(select count(*) from public.time_clock_day(pg_temp.id('loc_a1'), date '2026-06-10'))$$), 'ERR 42501 not allowed',
  'the org admin at aal1 cannot');
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select count(*) from public.time_clock_day(pg_temp.id('loc_a1'), date '2026-06-10'))$$),
  'ERR 42501 permission denied for function time_clock_day', 'anon cannot');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'time_clock', false);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$(select count(*) from public.time_clock_day(pg_temp.id('loc_a1'), date '2026-06-10'))$$), 'ERR 42501 not allowed',
  'with time_clock off at A1, not even the org admin');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'time_clock', true);

-- ===========================================================================
-- my_punches
-- ===========================================================================
create function pg_temp.mine(p_from date, p_to date) returns text language sql as $f$
  select coalesce(string_agg(format('%s %s%s%s%s %s', to_char(m.clock_in_at at time zone m.location_timezone, 'MM-DD HH24:MI'),
                                    m.late::int, m.early_out::int, m.missed_clock_out::int, m.unscheduled::int, m.location_name), E'\n'), '')
  from public.my_punches(p_from, p_to) m $f$;
grant execute on function pg_temp.mine(date, date) to public;
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.mine(date '2026-06-10', date '2026-06-10'), E'06-10 20:50 0001 A1 Arena\n06-10 13:55 0100 A1 Arena\n06-10 09:06 1000 A1 Arena',
  'staff A1''s punches of June 10, newest first, with their flags and the location');
select is(pg_temp.mine(date '2026-03-08', date '2026-03-08'), E'03-08 23:50 0001 A1 Arena\n03-08 01:04 0100 A1 Arena',
  'by the location''s local date (the 23-hour spring day)');
select is(pg_temp.mine(date '2026-06-01', date '2026-07-01'), E'06-10 20:50 0001 A1 Arena\n06-10 13:55 0100 A1 Arena\n06-10 09:06 1000 A1 Arena',
  '31 days is allowed');
select is(pg_temp.v($$(select count(*) from public.my_punches(date '2026-06-01', date '2026-07-02'))$$), 'ERR 22023 choose at most 31 days', '32 days is refused');
select is(pg_temp.v($$(select count(*) from public.my_punches(date '2026-06-10', date '2026-06-09'))$$), 'ERR 22023 choose at most 31 days', 'a range backwards is refused');
select is(pg_temp.v($$(select count(*) from public.my_punches(null, date '2026-06-09'))$$), 'ERR 22023 choose at most 31 days', 'dates are required');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.mine(date '2026-06-10', date '2026-06-10'), E'06-10 20:30 0100 A1 Arena\n06-10 18:10 1000 A1 Arena\n06-10 09:05 0000 A1 Arena',
  'manager A1 gets only their own punches (an admin too)');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.mine(date '2026-06-10', date '2026-06-10'), '06-10 23:30 0011 A1 Arena', 'location admin A1: the open punch, missed clock-out');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.mine(date '2026-06-01', date '2026-06-30'), '', 'staff B1 gets nothing of org A');
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select count(*) from public.my_punches(date '2026-06-10', date '2026-06-10'))$$),
  'ERR 42501 permission denied for function my_punches', 'anon cannot call my_punches');
select pg_temp.act_as('service_role');
select is(pg_temp.v($$(select count(*) from public.my_punches(date '2026-06-10', date '2026-06-10'))$$), 'ERR 42501 not signed in', 'nor the server key');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'time_clock', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.mine(date '2026-06-10', date '2026-06-10'), '', 'with time_clock off at A1, staff A1 gets none of their A1 punches');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'time_clock', true);

-- ===========================================================================
-- admin_attention: no_shows_today and open_punches_over_16h (A2, America/Chicago)
-- ===========================================================================
-- Today at A2: staff A2's shift started 20 minutes ago with no punch, an open shift and a future shift; staff A2 is not clocked in.
-- (Right after local midnight the 20-minutes-ago start is yesterday, so the expected count follows the same rule.)
select pg_temp.mkshift('t_noshow', 'loc_a2', 'p_staff_a2', now() - interval '20 minutes', now() + interval '2 hours');
select pg_temp.mkshift('t_future', 'loc_a2', 'p_staff_a2', now() + interval '3 hours', now() + interval '4 hours');
select pg_temp.punch('t_open', 'p_staff_a2', 'loc_a2', now() - interval '40 hours', null);
create function pg_temp.att(p_loc text) returns text language plpgsql as $f$
declare r text;
begin
  select row(a.no_shows_today, a.open_punches_over_16h)::text into r from public.admin_attention(pg_temp.id(p_loc)) a;
  return r;
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.att(text) to public;
create function pg_temp.started_today() returns int language sql stable as $f$
  select (((now() - interval '20 minutes') at time zone 'America/Chicago')::date = (now() at time zone 'America/Chicago')::date)::int $f$;
grant execute on function pg_temp.started_today() to public;
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.att('loc_a2'), '(0,1)', 'A2: the shift with an overlapping open punch (40 hours) is no no-show; one punch open over 16 hours');
select is(pg_temp.att('loc_a1'), '(0,1)', 'A1: no no-show today; Lou''s open punch from June counts as open over 16 hours');
select pg_temp.act_as('postgres');
update public.time_punches set clock_out_at = now() - interval '30 hours' where id = pg_temp.id('t_open');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.att('loc_a2'), format('(%s,0)', pg_temp.started_today()), 'closed 30 hours ago: the shift that started 20 minutes ago is a no-show today');
select is(pg_temp.att('loc_a2'), format('(%s,0)', (select count(*) from public.time_clock_day(pg_temp.id('loc_a2'), (now() at time zone 'America/Chicago')::date) d where d.no_show)),
  'the same count as the no-show flags of time_clock_day for today');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.att('loc_a2'), '(,)', 'staff A2 (time_clock edit): both null');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.att('loc_a1'), '(0,1)', 'manager A1 (time_clock admin at A1) sees them at A1');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level)
values (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), 'time_clock', 'edit');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.att('loc_a1'), '(,)', 'lowered to time_clock edit: both null');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_manager_a1') and module_key = 'time_clock';
select pg_temp.module('loc_a2', 'time_clock', false);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.att('loc_a2'), '(,)', 'with time_clock off at A2: both null, also for the org admin');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a2', 'time_clock', true);
update public.time_punches set clock_out_at = null where id = pg_temp.id('t_open');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v($$public.clock_out(pg_temp.id('t_open'), 0, gen_random_uuid())$$), 'ERR 22023 this punch is over 24 hours long; ask a manager to fix it',
  'staff A2 cannot clock out of a 40-hour punch themself');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
