-- Phase 5c (20261213000100_time_clock): admin_fix_punch and admin_add_punch (time_clock admin at the punch's location, never
-- your own punches, a required reason, the time rules, no overlap, an open punch stays open or is closed), the append-only fix
-- history (readable by the punch's person, the reason redacted in the audit log), and the time_clock_fix write limit.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(64);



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

-- Rows (owner): staff A1's closed punch tf1 for their shift sf1 at A1 (10 to 2 hours ago), manager A1's own punch tm1 at A1,
-- staff A2 clocked in at A2 for 20 hours (to2), staff B1's punch tb1 at B1, and a shift of staff A1 30 to 26 hours ago (sm).
select pg_temp.mkshift('sf1', 'loc_a1', 'p_staff_a1', now() - interval '10 hours', now() - interval '2 hours');
select pg_temp.mkshift('sm',  'loc_a1', 'p_staff_a1', now() - interval '30 hours', now() - interval '26 hours');
select pg_temp.punch('tf1', 'p_staff_a1', 'loc_a1', now() - interval '10 hours', now() - interval '2 hours', 30, 'sf1');
select pg_temp.punch('tm1', 'p_manager_a1', 'loc_a1', now() - interval '6 hours', now() - interval '5 hours');
select pg_temp.punch('to2', 'p_staff_a2', 'loc_a2', now() - interval '20 hours', null);
select pg_temp.punch('tb1', 'p_staff_b1', 'loc_b1', now() - interval '6 hours', now() - interval '5 hours');

-- ===========================================================================
-- admin_fix_punch: allow
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('e1', format($$public.admin_fix_punch(%L, now() - interval '9 hours 50 minutes', now() - interval '2 hours', 45,
  '  Clocked in on the wrong kiosk, Sam said  ')$$, pg_temp.id('tf1'))), '^[0-9a-f-]{36}$',
  'manager A1 (time_clock admin at A1) fixes staff A1''s punch with a reason');
select is(pg_temp.oval(format($$(select row(p.clock_in_at = now() - interval '9 hours 50 minutes', p.clock_out_at = now() - interval '2 hours',
                                         p.break_minutes, p.source, p.shift_id = pg_temp.id('sf1')) from public.time_punches p where p.id = %L)$$, pg_temp.id('tf1'))),
  '(t,t,45,app,t)', 'the punch has the new times and break; its source and shift link do not change');
select is(pg_temp.oval(format($$(select row(e.punch_id = pg_temp.id('tf1'), e.old_clock_in_at = now() - interval '10 hours', e.old_clock_out_at = now() - interval '2 hours',
                                         e.old_break_minutes, e.new_clock_in_at = now() - interval '9 hours 50 minutes', e.new_break_minutes, e.reason,
                                         e.edited_by_person_id = pg_temp.id('p_manager_a1'), e.edited_at = now())
                                  from public.time_punch_edits e where e.id = %L)$$, pg_temp.gid('e1'))),
  '(t,t,t,30,t,45,"Clocked in on the wrong kiosk, Sam said",t,t)', 'one history row: old and new times and break, the trimmed reason, who and when');
select is(pg_temp.cnt('time_punch_edits', format('punch_id = %L', pg_temp.id('tf1'))), 1::bigint, 'the manager reads it');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '9 hours 50 minutes', now() - interval '2 hours', 45, 'again')$$, pg_temp.id('tf1'))),
  'ERR 22023 the punch already has those times', 'the same values again: refused');

-- Reads of the history
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('time_punch_edits'), 1::bigint, 'staff A1 reads the fix of their own punch (they can see why it changed)');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('time_punch_edits'), 0::bigint, 'staff A2 reads no fix of someone else''s punch');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('time_punch_edits'), 0::bigint, 'org admin B reads nothing of org A');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.try($$insert into public.time_punch_edits (organization_id, location_id, punch_id, new_clock_in_at, new_break_minutes, reason, edited_by_person_id)
  values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('tf1'), now(), 0, 'x', pg_temp.id('p_staff_a1'))$$), '42501', 'staff cannot write history directly');

-- Append-only and redacted
select pg_temp.act_as('postgres');
select is(pg_temp.try($$update public.time_punch_edits set reason = 'changed'$$), '42501', 'history rows cannot be changed, even by the owner');
select is(pg_temp.try($$delete from public.time_punch_edits$$), '42501', 'nor deleted');
select cmp_ok((select count(*) from public.audit_log a where a.table_name = 'time_punch_edits' and a.row_id = pg_temp.gid('e1')::text), '>=', 1::bigint,
  'the fix is in the audit log');
select is((select count(*) from public.audit_log a where a.table_name = 'time_punch_edits' and a.row_id = pg_temp.gid('e1')::text
           and coalesce(a.new_row::text, '') ilike '%wrong kiosk%'), 0::bigint, 'but never the reason (time_punch_edits.reason is redacted)');

-- ===========================================================================
-- admin_fix_punch: deny
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '6 hours', now() - interval '4 hours', 0, 'my own')$$, pg_temp.id('tm1'))),
  'ERR 42501 you cannot fix your own punches', 'manager A1 cannot fix their own punch');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '21 hours', null, 0, 'not here')$$, pg_temp.id('to2'))),
  'ERR 42501 not allowed', 'nor a punch at A2 (not a time_clock admin there)');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '7 hours', now() - interval '5 hours', 0, 'other org')$$, pg_temp.id('tb1'))),
  'ERR 42501 not allowed', 'nor a punch of another organization');
select is(pg_temp.v($$public.admin_fix_punch(gen_random_uuid(), now() - interval '7 hours', now() - interval '5 hours', 0, 'unknown')$$),
  'ERR 42501 not allowed', 'an unknown punch gets the same answer');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '6 hours', now() - interval '4 hours', 0, 'staff')$$, pg_temp.id('tm1'))),
  'ERR 42501 not allowed', 'staff A1 (time_clock edit) cannot fix a punch');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '9 hours', now() - interval '2 hours', 0, 'my own')$$, pg_temp.id('tf1'))),
  'ERR 42501 not allowed', 'nor their own');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '6 hours', now() - interval '4 hours', 0, 'aal1')$$, pg_temp.id('tm1'))),
  'ERR 42501 not allowed', 'the org admin at aal1 cannot fix a punch');
select pg_temp.act_as('u_platform');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '6 hours', now() - interval '4 hours', 0, 'platform')$$, pg_temp.id('tm1'))),
  'ERR 42501 not allowed', 'a platform admin (no person here to sign the history) cannot fix a punch');
select pg_temp.act_as('anon');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '6 hours', now() - interval '4 hours', 0, 'anon')$$, pg_temp.id('tm1'))),
  'ERR 42501 permission denied for function admin_fix_punch', 'anon cannot call admin_fix_punch');
select pg_temp.act_as('service_role');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '6 hours', now() - interval '4 hours', 0, 'svc')$$, pg_temp.id('tm1'))),
  'ERR 42501 not signed in', 'the server key without a user is refused');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'time_clock', false);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '6 hours', now() - interval '4 hours', 0, 'module off')$$, pg_temp.id('tm1'))),
  'ERR 42501 not allowed', 'with time_clock off at A1, even the org admin cannot fix an A1 punch');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'time_clock', true);

-- ===========================================================================
-- admin_fix_punch: the time rules (the org admin, on manager A1's punch)
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
create function pg_temp.fixm(p_in text, p_out text, p_break integer, p_reason text default 'Fix') returns text language sql as $f$
  select pg_temp.v(format('public.admin_fix_punch(%L, %s, %s, %s, %L)', pg_temp.id('tm1'), p_in, p_out, coalesce(p_break::text, 'null'), p_reason)) $f$;
grant execute on function pg_temp.fixm(text, text, integer, text) to public;
select is(pg_temp.fixm($$now() - interval '6 hours'$$, $$now() - interval '4 hours'$$, 0, ''), 'ERR 22023 say why (1 to 500 characters)', 'a reason is required');
select is(pg_temp.fixm($$now() - interval '6 hours'$$, $$now() - interval '4 hours'$$, 0, repeat('x', 501)), 'ERR 22023 say why (1 to 500 characters)',
  'a reason has at most 500 characters');
select is(pg_temp.fixm('null', $$now() - interval '4 hours'$$, 0), 'ERR 22023 enter the clock-in time', 'a clock-in time is required');
select is(pg_temp.fixm($$now() - interval '6 hours'$$, 'null', 0), 'ERR 22023 enter the clock-out time', 'a closed punch keeps a clock-out time');
select is(pg_temp.fixm($$now() - interval '6 hours'$$, $$now() + interval '1 minute'$$, 0), 'ERR 22023 a punch cannot be in the future',
  'a clock-out in the future is refused');
select is(pg_temp.fixm($$now() + interval '1 minute'$$, $$now() + interval '2 hours'$$, 0), 'ERR 22023 a punch cannot be in the future',
  'a clock-in in the future is refused');
select is(pg_temp.fixm($$now() - interval '367 days'$$, $$now() - interval '367 days' + interval '1 hour'$$, 0), 'ERR 22023 a punch is at most a year back',
  'more than a year back is refused');
select is(pg_temp.fixm($$now() - interval '4 hours'$$, $$now() - interval '4 hours'$$, 0), 'ERR 22023 clock-out must be after clock-in',
  'clock-out at clock-in is refused');
select is(pg_temp.fixm($$now() - interval '30 hours'$$, $$now() - interval '5 hours'$$, 0), 'ERR 22023 a punch is at most 24 hours long',
  'a punch longer than 24 hours is refused');
select is(pg_temp.fixm($$now() - interval '6 hours'$$, $$now() - interval '5 hours'$$, 481), 'ERR 22023 a break is 0 to 480 minutes', 'a break over 480 is refused');
select is(pg_temp.fixm($$now() - interval '6 hours'$$, $$now() - interval '5 hours'$$, 60), 'ERR 22023 the break must be shorter than the time worked',
  'a break as long as the punch is refused');
select is(pg_temp.fixm($$now() - interval '6 hours'$$, $$now() - interval '5 hours'$$, null), 'ERR 22023 a break is 0 to 480 minutes', 'a break is required');
select is(pg_temp.fixm($$'infinity'::timestamptz$$, $$now()$$, 0), 'ERR 22023 enter the clock-in time', 'no infinite time');
select pg_temp.act_as('postgres');
select pg_temp.punch('tm2', 'p_manager_a1', 'loc_a1', now() - interval '4 hours', now() - interval '3 hours');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fixm($$now() - interval '6 hours'$$, $$now() - interval '3 hours 30 minutes'$$, 0), 'ERR 22023 that overlaps another punch',
  'a fix that overlaps another punch of the person is refused');
select matches(pg_temp.fixm($$now() - interval '6 hours'$$, $$now() - interval '4 hours'$$, 10), '^[0-9a-f-]{36}$',
  'twin: ending right where the next punch starts is allowed');
select is(pg_temp.ocnt('time_punch_edits', format('punch_id = %L', pg_temp.id('tm1'))), 1::bigint, 'none of the refused fixes wrote history');

-- Fix an open punch (staff A2 at A2, by the org admin): it may stay open; no break while open
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '8 hours', null, 15, 'started later')$$, pg_temp.id('to2'))),
  'ERR 22023 a break is entered at clock-out', 'an open punch has no break');
select matches(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '8 hours', null, 0, 'started later')$$, pg_temp.id('to2'))),
  '^[0-9a-f-]{36}$', 'an open punch''s start can be fixed and it stays open');
select is(pg_temp.oval(format('(select row(clock_out_at is null, clock_in_at = now() - interval %L) from public.time_punches where id = %L)', '8 hours', pg_temp.id('to2'))),
  '(t,t)', 'still open, from the new start');
select matches(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '8 hours', now() - interval '1 hour', 30, 'forgot to clock out')$$, pg_temp.id('to2'))),
  '^[0-9a-f-]{36}$', 'and closed by a fix (forgot to clock out)');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '8 hours', null, 0, 'reopen')$$, pg_temp.id('to2'))),
  'ERR 22023 enter the clock-out time', 'a closed punch cannot be opened again by a fix');

-- ===========================================================================
-- admin_add_punch
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('ta', $$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), now() - interval '29 hours 50 minutes',
  now() - interval '26 hours', 15, 'Missed punch: kiosk was down')$$), '^[0-9a-f-]{36}$', 'manager A1 adds a missed punch for staff A1');
select is(pg_temp.oval(format($$(select row(p.person_id = pg_temp.id('p_staff_a1'), p.source, p.created_by_person_id = pg_temp.id('p_manager_a1'),
                                         p.client_submission_id is null, p.shift_id = pg_temp.id('sm'), p.break_minutes)
                                  from public.time_punches p where p.id = %L)$$, pg_temp.gid('ta'))),
  '(t,admin_fix,t,t,t,15)', 'source admin_fix, added by the manager, linked to the shift it overlaps');
select is(pg_temp.oval(format($$(select row(e.old_clock_in_at is null, e.old_clock_out_at is null, e.old_break_minutes is null, e.new_break_minutes, e.reason)
                                  from public.time_punch_edits e where e.punch_id = %L)$$, pg_temp.gid('ta'))),
  '(t,t,t,15,"Missed punch: kiosk was down")', 'with a history row that has no old values');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), now() - interval '28 hours', now() - interval '27 hours', 0, 'again')$$),
  'ERR 22023 that overlaps another punch', 'a second missed punch over the same time is refused (a double submit adds nothing)');
select matches(pg_temp.keep('tu', $$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), now() - interval '50 hours', now() - interval '48 hours', 0, 'unscheduled')$$),
  '^[0-9a-f-]{36}$', 'a missed punch with no shift then');
select is(pg_temp.oval(format('(select shift_id is null from public.time_punches where id = %L)', pg_temp.gid('tu'))), 'true', 'is unscheduled');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), now() - interval '50 hours', now() - interval '48 hours', 0, 'me')$$),
  'ERR 42501 you cannot fix your own punches', 'never for yourself');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a2'), pg_temp.id('loc_a1'), now() - interval '50 hours', now() - interval '48 hours', 0, 'x')$$),
  'ERR 22023 that person cannot use the time clock here', 'not for someone who cannot use the time clock at A1');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_b1'), pg_temp.id('loc_a1'), now() - interval '50 hours', now() - interval '48 hours', 0, 'x')$$),
  'ERR 22023 that person cannot use the time clock here', 'nor for a person of another organization');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_disabled_a'), pg_temp.id('loc_a1'), now() - interval '50 hours', now() - interval '48 hours', 0, 'x')$$),
  'ERR 22023 that person cannot use the time clock here', 'nor for a disabled account');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), now() - interval '50 hours', null, 0, 'x')$$),
  'ERR 22023 enter the clock-out time', 'a missed punch has a clock-out time');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), now() - interval '50 hours', now() - interval '48 hours', 0, ' ')$$),
  'ERR 22023 say why (1 to 500 characters)', 'and a reason');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a2'), pg_temp.id('loc_a2'), now() - interval '50 hours', now() - interval '48 hours', 0, 'x')$$),
  'ERR 42501 not allowed', 'manager A1 cannot add a punch at A2');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), now() - interval '50 hours', now() - interval '48 hours', 0, 'x')$$),
  'ERR 42501 not allowed', 'staff cannot add a punch');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), now() - interval '50 hours', now() - interval '48 hours', 0, 'x')$$),
  'ERR 42501 not allowed', 'org admin B cannot add a punch in org A');
select pg_temp.act_as('anon');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), now() - interval '50 hours', now() - interval '48 hours', 0, 'x')$$),
  'ERR 42501 permission denied for function admin_add_punch', 'anon cannot call admin_add_punch');
select pg_temp.act_as('postgres');
update public.locations set archived_at = now() where id = pg_temp.id('loc_a2');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a2'), pg_temp.id('loc_a2'), now() - interval '50 hours', now() - interval '48 hours', 0, 'x')$$),
  'ERR 22023 this location is archived', 'an archived location takes no new punch');
select pg_temp.act_as('postgres');
update public.locations set archived_at = null where id = pg_temp.id('loc_a2');

-- ===========================================================================
-- Write limit (time_clock_fix 120 per 10 minutes)
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.fill('time_clock_fix', 'u_manager_a1');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format($$public.admin_fix_punch(%L, now() - interval '9 hours', now() - interval '2 hours', 0, 'limit')$$, pg_temp.id('tf1'))),
  'ERR PT429 slow down', 'over the limit, admin_fix_punch is refused with PT429');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), now() - interval '80 hours', now() - interval '79 hours', 0, 'limit')$$),
  'ERR PT429 slow down', 'and admin_add_punch');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

select pg_temp.act_as('postgres');
select * from finish();
rollback;
