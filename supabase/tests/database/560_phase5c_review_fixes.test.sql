-- Phase 5c review fixes (20261213000200_time_clock_review_fixes): a punch at another location no longer hides a shift (M1),
-- the tier rule on fixes (L1), "your own" through current_person_id and accounts (L2), overlaps elsewhere name no location (L3),
-- no-shows to time clock admins only (L4), the sweep's first visit and the module switch-on (L5), closing a punch while the
-- module is off and my_open_punch (L6), clock_out with the punch id (L8), and the indexable window (L9).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(57);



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

-- Extra people (owner): a second location admin at A1 (Lia), a second organization-scope admin of org A (Ora), and the
-- platform admin's own people: an active account in org A with no role (p_plat_a) and a disabled account in org B (p_plat_b).
insert into auth.users (id, email) values
  (pg_temp.id('u_locadmin2_a1'), 'locadmin2-a1@test.invalid'), (pg_temp.id('u_orgadmin2_a'), 'orgadmin2-a@test.invalid');
insert into public.people (id, organization_id, first_name, last_name) values
  (pg_temp.id('p_locadmin2_a1'), pg_temp.id('org_a'), 'Lia', 'LocAdmin2A1'),
  (pg_temp.id('p_orgadmin2_a'),  pg_temp.id('org_a'), 'Ora', 'OrgAdmin2A'),
  (pg_temp.id('p_plat_a'),       pg_temp.id('org_a'), 'Pat', 'PlatformA'),
  (pg_temp.id('p_plat_b'),       pg_temp.id('org_b'), 'Pip', 'PlatformB');
insert into public.accounts (id, organization_id, person_id, user_id, disabled_at) values
  (pg_temp.id('acct_locadmin2_a1'), pg_temp.id('org_a'), pg_temp.id('p_locadmin2_a1'), pg_temp.id('u_locadmin2_a1'), null),
  (pg_temp.id('acct_orgadmin2_a'),  pg_temp.id('org_a'), pg_temp.id('p_orgadmin2_a'),  pg_temp.id('u_orgadmin2_a'),  null),
  (pg_temp.id('acct_plat_a'),       pg_temp.id('org_a'), pg_temp.id('p_plat_a'),       pg_temp.id('u_platform'),     null),
  (pg_temp.id('acct_plat_b'),       pg_temp.id('org_b'), pg_temp.id('p_plat_b'),       pg_temp.id('u_platform'),     now());
insert into public.role_assignments (id, organization_id, person_id, role_id, location_id) values
  (pg_temp.id('ra_locadmin2_a1'), pg_temp.id('org_a'), pg_temp.id('p_locadmin2_a1'), pg_temp.sys_role('admin'), pg_temp.id('loc_a1')),
  (pg_temp.id('ra_orgadmin2_a'),  pg_temp.id('org_a'), pg_temp.id('p_orgadmin2_a'),  pg_temp.sys_role('admin'), null);

-- ===========================================================================
-- M1: a punch at another location no longer hides a shift here
-- ===========================================================================
-- The reviewer's scenario: staff A1 has a shift at A1 now (s_m1) and a punch at A2 over its first hour (x_else). A second
-- shift at A1 (s_here) is covered by an unlinked punch at A1 (x_here).
select pg_temp.mkshift('s_m1',   'loc_a1', 'p_staff_a1', now() - interval '2 hours',  now() + interval '2 hours');
select pg_temp.mkshift('s_here', 'loc_a1', 'p_staff_a1', now() - interval '10 hours', now() - interval '8 hours');
select pg_temp.punch('x_else', 'p_staff_a1', 'loc_a2', now() - interval '3 hours', now() - interval '1 hour');
select pg_temp.punch('x_here', 'p_staff_a1', 'loc_a1', now() - interval '10 hours 30 minutes', now() - interval '8 hours 30 minutes');
-- dayrow: the time_clock_day row of a shift on its own local day at A1, as text (punch, no_show, punched_elsewhere).
create function pg_temp.dayrow(p_shift text) returns text language sql as $f$
  select coalesce(string_agg(format('%s %s %s', d.punch_id is null, d.no_show, d.punched_elsewhere), ','), 'none')
  from public.shifts s, public.time_clock_day(pg_temp.id('loc_a1'), (s.starts_at at time zone 'America/New_York')::date) d
  where s.id = pg_temp.id(p_shift) and d.shift_id = s.id $f$;
grant execute on function pg_temp.dayrow(text) to public;

select pg_temp.act_as('u_manager_a1');
select is(pg_temp.dayrow('s_m1'), 't t t',
  'the shift is listed with no punch, as a no-show, and punched_elsewhere (the A2 punch no longer hides it)');
select is(pg_temp.dayrow('s_here'), 'none', 'a shift covered by an overlapping punch at the same location is still covered');
select is((select string_agg(format('%s %s', d.unscheduled, d.punched_elsewhere), ',') from public.time_clock_day(pg_temp.id('loc_a1'),
           ((now() - interval '10 hours 30 minutes') at time zone 'America/New_York')::date) d where d.punch_id = pg_temp.id('x_here')),
  't f', 'that punch is listed as unscheduled; a punch row is never punched_elsewhere');
select is((select count(*) from public.time_clock_day(pg_temp.id('loc_a1'), ((now() - interval '3 hours') at time zone 'America/New_York')::date) d
           where d.punch_id = pg_temp.id('x_else')), 0::bigint, 'the A2 punch itself is not shown at A1 (no time, no location)');
select pg_temp.act_as('u_orgadmin_a');
select is((select string_agg(d.punched_elsewhere::text, ',') from public.time_clock_day(pg_temp.id('loc_a2'),
           ((now() - interval '3 hours') at time zone 'America/Chicago')::date) d where d.punch_id = pg_temp.id('x_else')), 'false',
  'at A2 the punch is an ordinary row');

-- ===========================================================================
-- L5 (first visit) and M1 in the sweep
-- ===========================================================================
-- A1 has been swept for two days; A2 and B1 never. Time clock is off at A2 for the first run.
select pg_temp.act_as('postgres');
insert into private.time_clock_sweep_state (location_id, organization_id, started_at)
values (pg_temp.id('loc_a1'), pg_temp.id('org_a'), now() - interval '2 days');
select pg_temp.module('loc_a2', 'time_clock', false);
select pg_temp.mkshift('s_flood', 'loc_b1', 'p_staff_b1', now() - interval '1 hour', now() + interval '2 hours');
select pg_temp.punch('x_flood', 'p_orgadmin_b', 'loc_b1', now() - interval '20 hours', null);
-- Test-only grant (rolled back with the test): since 20261221000100 service_role has no table privilege (580), but the
-- assertions below read rows while acting as the worker. Every function service_role can run is
-- SECURITY DEFINER (580), so this grant cannot make a worker call pass that would fail for real.
select pg_temp.act_as('postgres');
grant select on public.people to service_role;
select pg_temp.act_as('service_role');
select is(public.flag_time_clock_exceptions(), 1, 'the first run: one event, the A1 no-show');
select is(pg_temp.evs('shift.no_show', pg_temp.id('s_m1')), 1::bigint, 'the shift whose person punched in at A2 is a no-show at A1');
select is(pg_temp.ocnt('time_clock_no_shows', format('shift_id = %L', pg_temp.id('s_here'))), 0::bigint,
  'the shift covered by a punch at A1 is not');
select is((select string_agg(p.first_name, ',' order by p.first_name)
           from public.worker_time_clock_recipients(pg_temp.ev('shift.no_show', pg_temp.id('s_m1'))) r join public.people p on p.id = r.person_id),
  'Lia,Lou,Mia,Olive,Ora', 'its recipients: the time clock admins at A1 (the punch elsewhere does not stop it)');
select is(pg_temp.ocnt('time_clock_no_shows', format('shift_id = %L', pg_temp.id('s_flood'))), 0::bigint,
  'B1, first visited now: a shift that started an hour ago is not reported (no flood)');
select is(pg_temp.evs('time_punch.missed_clock_out', pg_temp.id('x_flood')), 0::bigint, 'nor a punch open 20 hours');
select is(pg_temp.oval($$(select p.missed_clock_out_flagged_at is null from public.time_punches p where p.id = pg_temp.id('x_flood'))$$), 'true',
  'and the punch is not marked flagged either');
select is(pg_temp.oval($$(select string_agg(format('%s %s', l.code, st.started_at = now()), ',' order by l.code)
                         from private.time_clock_sweep_state st join public.locations l on l.id = st.location_id
                         where l.code in ('A1', 'A2', 'B1'))$$),
  'A1 f,B1 t', 'B1 got its start now; A1 kept its own; A2 (time clock off) got none');
select is(public.flag_time_clock_exceptions(), 0, 'a second run finds nothing');

-- Switched back on: shifts that started before the switch are not reported.
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a2', 'time_clock', true);
select pg_temp.mkshift('s_a2', 'loc_a2', 'p_staff_a2', now() - interval '30 minutes', now() + interval '2 hours');
insert into private.time_clock_sweep_state (location_id, organization_id, started_at)
values (pg_temp.id('loc_a2'), pg_temp.id('org_a'), now() - interval '2 days');
select pg_temp.act_as('service_role');
select is(public.flag_time_clock_exceptions(), 0, 'A2 swept for days but switched on now: the shift 30 minutes in is not reported');
select pg_temp.act_as('postgres');
set local session_replication_role = replica;
update public.location_modules set updated_at = now() - interval '1 hour' where location_id = pg_temp.id('loc_a2') and module_key = 'time_clock';
set local session_replication_role = origin;
select pg_temp.act_as('service_role');
select is(public.flag_time_clock_exceptions(), 1, 'switched on an hour ago: it is reported');
select is(pg_temp.evs('shift.no_show', pg_temp.id('s_a2')), 1::bigint, 'one event for it');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v($$(select count(*) from private.time_clock_sweep_state)$$), '^ERR 42501 permission denied for (schema private|table time_clock_sweep_state)$',
  'nobody signed in can read the sweep''s starts');

-- ===========================================================================
-- L1: the tier rule
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.punch('x_lou', 'p_locadmin_a1', 'loc_a1', now() - interval '30 hours', now() - interval '29 hours');
select pg_temp.punch('x_mia', 'p_manager_a1', 'loc_a1', now() - interval '30 hours', now() - interval '29 hours');
select pg_temp.punch('x_ora', 'p_orgadmin2_a', 'loc_a1', now() - interval '30 hours', now() - interval '29 hours');
select pg_temp.punch('x_pat', 'p_plat_a', 'loc_a1', now() - interval '30 hours', now() - interval '29 hours');
select pg_temp.punch('x_pip', 'p_plat_b', 'loc_b1', now() - interval '30 hours', now() - interval '29 hours');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_lou'), now() - interval '30 hours', now() - interval '28 hours', 0, 'pad')$$),
  'ERR 42501 you can only fix the punches of people below you', 'manager A1 cannot fix the location admin''s punch');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_locadmin_a1'), pg_temp.id('loc_a1'), now() - interval '40 hours', now() - interval '38 hours', 0, 'pad')$$),
  'ERR 42501 you can only fix the punches of people below you', 'nor add one for them');
select pg_temp.act_as('u_locadmin2_a1');
select is(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_lou'), now() - interval '30 hours', now() - interval '28 hours', 0, 'pad')$$),
  'ERR 42501 you can only fix the punches of people below you', 'two location admins of the same rank cannot pad each other''s hours');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_locadmin_a1'), pg_temp.id('loc_a1'), now() - interval '40 hours', now() - interval '38 hours', 0, 'pad')$$),
  'ERR 42501 you can only fix the punches of people below you', 'nor add punches for each other');
select is(pg_temp.ocnt('time_punch_edits', format('punch_id = %L', pg_temp.id('x_lou'))), 0::bigint, 'nothing was written');
select matches(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_mia'), now() - interval '30 hours', now() - interval '28 hours', 0, 'Kiosk')$$),
  '^[0-9a-f-]{36}$', 'twin: a location admin fixes the manager''s punch (ranks below)');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_lou'), now() - interval '30 hours', now() - interval '28 hours', 0, 'Kiosk')$$),
  '^[0-9a-f-]{36}$', 'an organization-scope time clock admin is exempt: fixes the location admin''s punch');
select matches(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_ora'), now() - interval '30 hours', now() - interval '28 hours', 0, 'Kiosk')$$),
  '^[0-9a-f-]{36}$', 'and another organization admin''s (same rank)');
select pg_temp.act_as('u_platform');
select matches(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_lou'), now() - interval '30 hours', now() - interval '27 hours', 0, 'Kiosk')$$),
  '^[0-9a-f-]{36}$', 'a platform admin with a person in the organization is exempt too');

-- ===========================================================================
-- L2: never yourself, also through current_person_id and accounts
-- ===========================================================================
select is(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_pat'), now() - interval '30 hours', now() - interval '28 hours', 0, 'mine')$$),
  'ERR 42501 you cannot fix your own punches', 'the platform admin cannot fix the punch of their own person (no role: not in my_person_ids)');
select is(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_pip'), now() - interval '30 hours', now() - interval '28 hours', 0, 'mine')$$),
  'ERR 42501 you cannot fix your own punches', 'nor of their person behind a disabled account in another organization');
select is(pg_temp.ocnt('time_punch_edits', format('punch_id in (%L, %L)', pg_temp.id('x_pat'), pg_temp.id('x_pip'))), 0::bigint,
  'nothing was written');

-- ===========================================================================
-- L3: an overlap elsewhere names no location
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), now() - interval '3 hours 30 minutes', now() - interval '2 hours 30 minutes', 0, 'x')$$),
  'ERR 22023 that person already has a punch at that time', 'a missed punch over the A2 punch: no location named');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), now() - interval '9 hours', now() - interval '7 hours', 0, 'x')$$),
  'ERR 22023 that overlaps another punch', 'over an A1 punch: the old words');
select is(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_here'), now() - interval '10 hours 30 minutes', now() - interval '2 hours 30 minutes', 0, 'x')$$),
  'ERR 22023 that person already has a punch at that time', 'a fix that runs into the A2 punch: no location named');

-- ===========================================================================
-- L6, L8: closing a punch while time_clock is off; clock_out takes the punch id
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.punch('x_b_open', 'p_staff_b1', 'loc_b1', now() - interval '2 hours', null);
select pg_temp.module('loc_b1', 'time_clock', false);
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_b_open'), now() - interval '2 hours', null, 0, 'x')$$), 'ERR 42501 not allowed',
  'time clock off at B1: an organization admin cannot fix an open punch without closing it');
select is(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_b_open'), now() - interval '3 hours', now() - interval '1 hour', 0, 'x')$$), 'ERR 42501 not allowed',
  'nor move its clock-in');
select matches(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_b_open'), now() - interval '2 hours', now() - interval '30 minutes', 10, 'Closed after the switch-off')$$),
  '^[0-9a-f-]{36}$', 'but may close it (same clock-in, a clock-out)');
select is(pg_temp.oval($$(select row(p.clock_out_at = now() - interval '30 minutes', p.break_minutes) from public.time_punches p where p.id = pg_temp.id('x_b_open'))$$),
  '(t,10)', 'closed with the break');
select is(pg_temp.v($$public.admin_fix_punch(pg_temp.id('x_b_open'), now() - interval '2 hours', now() - interval '20 minutes', 10, 'x')$$), 'ERR 42501 not allowed',
  'a closed punch cannot be changed while the module is off');
select pg_temp.act_as('postgres');
select pg_temp.punch('x_b_open2', 'p_staff_b1', 'loc_b1', now() - interval '25 minutes', null);
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.cnt('time_punches'), 0::bigint, 'staff B1 reads none of their B1 punches while the module is off');
select is((select string_agg(format('%s %s %s', o.punch_id = pg_temp.id('x_b_open2'), o.location_name, o.clock_in_at = now() - interval '25 minutes'), ',')
           from public.my_open_punch() o), 't B1 Pool t', 'my_open_punch still shows their open punch, its place and start');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_b1'), null, gen_random_uuid())$$), 'ERR 42501 not allowed', 'clocking in there is refused');
select is(pg_temp.v($$public.clock_out(null, 0, gen_random_uuid())$$), 'ERR 22023 you are not clocked in', 'clock_out needs the punch id');
select is(pg_temp.v($$public.clock_out(pg_temp.id('x_b_open'), 0, gen_random_uuid())$$), 'ERR 22023 you are not clocked in',
  'a punch of theirs that is already closed is refused');
select is(pg_temp.v($$public.clock_out(pg_temp.id('x_b_open2'), 5, pg_temp.id('csid_b_out'))$$), pg_temp.id('x_b_open2')::text,
  'clocking out of the open punch works while the module is off');
select is(pg_temp.oval($$(select row(p.clock_out_at = now(), p.break_minutes) from public.time_punches p where p.id = pg_temp.id('x_b_open2'))$$),
  '(t,5)', 'closed now with the break');
select is(pg_temp.v($$public.clock_out(pg_temp.id('x_b_open2'), 9, pg_temp.id('csid_b_out'))$$), pg_temp.id('x_b_open2')::text,
  'a replay gives the same punch back');
select is(pg_temp.v($$public.clock_out(pg_temp.id('x_b_open'), 0, pg_temp.id('csid_b_out'))$$), 'ERR 22023 that submission id was already used',
  'the same submission id for another punch is refused');
select is((select count(*) from public.my_open_punch()), 0::bigint, 'no open punch left');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_b1', 'time_clock', true);

-- clock_out only closes the caller's own punch
select pg_temp.punch('x_a2_open', 'p_staff_a2', 'loc_a2', now() - interval '1 hour', null);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.clock_out(pg_temp.id('x_a2_open'), 0, gen_random_uuid())$$), 'ERR 22023 you are not clocked in',
  'someone else''s open punch id is refused as if there were none');
select is((select count(*) from public.my_open_punch()), 0::bigint, 'my_open_punch shows nothing of anyone else');
select pg_temp.act_as('u_staff_a2');
select is((select count(*) from public.my_open_punch()), 1::bigint, 'staff A2 sees their own');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a2'), null, gen_random_uuid())$$), 'ERR 22023 you are already clocked in at A2 Centre',
  'clock_in names where the open punch is');
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select count(*) from public.my_open_punch())$$), 'ERR 42501 permission denied for function my_open_punch', 'anon cannot call my_open_punch');
select pg_temp.act_as('service_role');
select is(pg_temp.v($$(select count(*) from public.my_open_punch())$$), 'ERR 42501 not signed in', 'the server key without a user is refused');

-- ===========================================================================
-- L9: the indexable window and the punches found through their shift
-- ===========================================================================
select pg_temp.act_as('postgres');
select is((select count(*) from pg_indexes where schemaname = 'public' and tablename = 'time_punches'
           and indexdef like '%(location_id, organization_id, clock_in_at)%'), 1::bigint,
  'time_punches has the (location_id, organization_id, clock_in_at) index the window uses');
-- A punch linked to a shift whose clock-in a fix moved days earlier is still found through the shift.
select pg_temp.mkshift('s_far', 'loc_a1', 'p_staff_a2', '2026-05-10 14:00-04', '2026-05-10 18:00-04');
select pg_temp.punch('x_far', 'p_staff_a2', 'loc_a1', '2026-05-06 10:00-04', '2026-05-06 12:00-04', 0, 's_far');
select pg_temp.act_as('u_manager_a1');
select is((select string_agg(format('%s %s', d.shift_id = pg_temp.id('s_far'), d.unscheduled), ',')
           from public.time_clock_day(pg_temp.id('loc_a1'), date '2026-05-10') d where d.punch_id = pg_temp.id('x_far')), 't f',
  'on the shift''s day, with its shift');
select is((select count(*) from public.time_clock_day(pg_temp.id('loc_a1'), date '2026-05-06') d where d.punch_id = pg_temp.id('x_far')), 0::bigint,
  'and not on the day of its clock-in');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
