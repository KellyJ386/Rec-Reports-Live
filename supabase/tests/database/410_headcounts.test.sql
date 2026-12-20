-- Phase 4c (20261210000100): headcounts. Counting points (headcounts admins, at most 100 per location), counts
-- (append-only, entered by staff, time window, submission id replay), headcount.over_capacity (payload without
-- text, per-person and per-space caps), RLS and module switches, audit redaction, worker_over_capacity_recipients.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(109);

-- Independent of supabase/seed.sql: clear the mock Phase 2 business rows a seeded database may hold, so counts below see only this file's rows.
-- Triggers are skipped (replica role) so neither the audit log nor the append-only guards see the cleanup; children go first.
set session_replication_role = replica;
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

-- people_names: first names by person id, readable by every role (for readable recipient lists).
create temp table people_names as select id, first_name from public.people;
grant select on people_names to public;

-- ---------------------------------------------------------------------------
-- Helpers for this file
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
create function pg_temp.reset_limits() returns void language sql as $f$ delete from private.rate_limit_counters $f$;
-- rec: the SQL of a record_headcount call.
create function pg_temp.rec(p_loc text, p_space text, p_count integer, p_csid uuid, p_counted_at timestamptz default null,
                            p_point uuid default null, p_note text default null)
returns text language sql stable as $f$
  select format('public.record_headcount(%L::uuid, %L::uuid, %L::integer, %L::uuid, %L::timestamptz, %L::uuid, %L)',
                pg_temp.id(p_loc), pg_temp.id(p_space), p_count, p_csid, p_counted_at, p_point, p_note)
$f$;
grant execute on function pg_temp.rec(text, text, integer, uuid, timestamptz, uuid, text) to public;
create function pg_temp.mk_shift(p_loc text, p_person uuid, p_start timestamptz, p_end timestamptz, p_status text default 'published')
returns uuid language plpgsql as $f$
declare v_tz text; v_org uuid; v_wk date; v_sc uuid; v_id uuid;
begin
  select l.timezone, l.organization_id into v_tz, v_org from public.locations l where l.id = pg_temp.id(p_loc);
  v_wk := (p_start at time zone v_tz)::date;
  v_wk := v_wk - (extract(isodow from v_wk)::int - 1);
  select sc.id into v_sc from public.schedules sc where sc.location_id = pg_temp.id(p_loc) and sc.week_start = v_wk;
  if v_sc is null then
    insert into public.schedules (organization_id, location_id, week_start, status, published_at)
    values (v_org, pg_temp.id(p_loc), v_wk, p_status, case when p_status = 'published' then now() end) returning id into v_sc;
  end if;
  insert into public.positions (id, organization_id, name) values (pg_temp.id('pos_t_' || v_org::text), v_org, 'Test desk')
  on conflict do nothing;
  insert into public.shifts (organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id)
  values (v_org, pg_temp.id(p_loc), v_sc, pg_temp.id('pos_t_' || v_org::text), p_start, p_end, p_person) returning id into v_id;
  return v_id;
end $f$;
create temp table ids (k text primary key, id uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $f$ select id from ids where k = p_k $f$;
grant execute on function pg_temp.gid(text) to public;

update public.spaces set capacity = 50 where id = pg_temp.id('space_a1');
update public.spaces set capacity = 30 where id = pg_temp.id('space_a2');

select is((select string_agg(r.key || ' ' || d.level, ', ' order by r.rank) from public.role_default_permissions d
           join public.roles r on r.id = d.role_id where r.organization_id is null and d.module_key = 'headcounts' and r.key in ('staff', 'manager', 'admin')),
  'staff edit, manager admin, admin admin', 'headcounts defaults: staff edit, manager admin, admin admin');

-- ===========================================================================
-- Counting points: headcounts admin at the location
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
insert into ids values ('pt1', pg_temp.v(format('public.save_headcount_point(%L, %L, %L, %L::time[])', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), ' Deck ', '{10:00,14:00,18:00}'))::uuid);
select isnt(pg_temp.gid('pt1'), null, 'the manager (headcounts admin at A1) adds a counting point');
select pg_temp.act_as('postgres');
select is((select label || '|' || times::text || '|' || created_by_person_id::text from public.headcount_points where id = pg_temp.gid('pt1')),
  'Deck|{10:00:00,14:00:00,18:00:00}|' || pg_temp.id('p_manager_a1')::text, 'label trimmed, times of day kept, creator recorded');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'DECK')), 'ERR 22023 a counting point with that label already exists', 'labels are unique per location');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), '')), 'ERR 22023 a label needs 1 to 100 characters', 'a blank label is refused');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L, %L::time[])', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Twice', '{09:00,09:00}')),
  'ERR 22023 times are 1 to 24 different times of day', 'repeated times are refused');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L, %L::time[])', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Empty', '{}')),
  'ERR 22023 times are 1 to 24 different times of day', 'an empty list of times is refused (null means any time)');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a2'), 'Gym')), 'ERR 22023 unknown space at this location', 'a space of another location is refused');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a1'), null, 'No space')), 'ERR 22023 unknown space at this location', 'a space is required');
insert into ids values ('pt_lane', pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), 'Lane 1'))::uuid);
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L, null, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Deck north', pg_temp.gid('pt1'))), pg_temp.gid('pt1')::text, 'renaming keeps the id');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L, null, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), 'Deck north', pg_temp.gid('pt1'))),
  'ERR 22023 the space of a counting point cannot change', 'the space of a point never changes');
select pg_temp.act_as('u_orgadmin_a');
insert into ids values ('pt_a2', pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a2'), pg_temp.id('space_a2'), 'Gym door'))::uuid);
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L, null, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a2'), 'Moved', pg_temp.gid('pt_a2'))), 'ERR 42501 not allowed',
  'a point of A2 cannot be changed through A1 (refused like an unknown id)');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L, null, %L)', pg_temp.id('loc_a2'), pg_temp.id('space_a2'), 'Moved', pg_temp.gid('pt_a2'))), 'ERR 42501 not allowed', 'the A1 manager cannot change an A2 point');
select is(pg_temp.v(format('public.archive_headcount_point(%L)', pg_temp.gid('pt_a2'))), 'ERR 42501 not allowed', 'nor archive it');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Staff point')), 'ERR 42501 not allowed', 'staff (headcounts edit) cannot add points');
select is(pg_temp.v(format('public.archive_headcount_point(%L)', pg_temp.gid('pt1'))), 'ERR 42501 not allowed', 'nor archive them');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'B point')), 'ERR 42501 not allowed', 'org admin B cannot add points at A1');
select pg_temp.act_as('anon');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Anon')), 'ERR 42501 permission denied for function save_headcount_point', 'anon cannot call it');
-- Test-only grant (rolled back with the test): since 20261221000100 service_role has no table privilege (580), but the
-- assertions below read rows while acting as the worker. Every function service_role can run is
-- SECURITY DEFINER (580), so this grant cannot make a worker call pass that would fail for real.
select pg_temp.act_as('postgres');
grant select on public.outbox_events to service_role;
select pg_temp.act_as('service_role');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Server')), 'ERR 42501 not signed in', 'the server key without a user cannot');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.archive_headcount_point(%L)', pg_temp.gid('pt_lane'))), '', 'the manager archives a point');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L, null, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), 'Lane one', pg_temp.gid('pt_lane'))),
  'ERR 22023 this counting point is archived', 'an archived point cannot be changed');
-- at most 100 active points per location
select pg_temp.act_as('postgres');
insert into public.headcount_points (organization_id, location_id, space_id, label)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Filler ' || n from generate_series(1, 99) n;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Point 101')), 'ERR 23514 a location holds at most 100 counting points', 'the 101st active point is refused');
select is(pg_temp.v(format('public.archive_headcount_point(%L, false)', pg_temp.gid('pt_lane'))), 'ERR 23514 a location holds at most 100 counting points', 'so is restoring one over the limit');
select is(pg_temp.v(format('public.archive_headcount_point(%L)', (select id from public.headcount_points where label = 'Filler 1'))), '', 'archive one');
select is(pg_temp.v(format('public.archive_headcount_point(%L, false)', pg_temp.gid('pt_lane'))), '', 'twin: then the restore fits');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a2'), pg_temp.id('space_a2'), 'Gym corner')), '^[0-9a-f-]{36}$', 'twin: A2 has its own limit');
select pg_temp.act_as('postgres');
delete from public.headcount_points where label like 'Filler %';

-- RLS on points
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('headcount_points', format('location_id = %L', pg_temp.id('loc_a1'))), 2::bigint, 'staff A1 reads the A1 points');
select is(pg_temp.cnt('headcount_points', format('location_id = %L', pg_temp.id('loc_a2'))), 0::bigint, 'and none of A2');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.cnt('headcount_points', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint, 'staff B1 reads none of org A');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('headcount_points'), -1::bigint, 'service_role has no SELECT on headcount_points');

-- ===========================================================================
-- Recording counts
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
insert into ids values ('c1', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 10, pg_temp.id('cs_c1'), null, pg_temp.gid('pt1'), '  quiet morning  '))::uuid);
select isnt(pg_temp.gid('c1'), null, 'staff A1 enters a count at A1');
select pg_temp.act_as('postgres');
select is((select count || '|' || capacity || '|' || over_capacity || '|' || entered_by_person_id::text || '|' || note || '|' || (counted_at = now()) from public.headcounts where id = pg_temp.gid('c1')),
  '10|50|false|' || pg_temp.id('p_staff_a1')::text || '|quiet morning|true', 'count, capacity at the time, not over, entered by staff A1, trimmed note, counted now');
select is((select count(*) from public.outbox_events where type = 'headcount.over_capacity'), 0::bigint, 'a count within capacity emits nothing');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 11, pg_temp.id('cs_c1'))), pg_temp.gid('c1')::text, 'a retry with the same submission id returns the first count');
select is(pg_temp.cnt('headcounts', format('client_submission_id = %L', pg_temp.id('cs_c1'))), 1::bigint, 'and writes nothing more');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 10, null)), 'ERR 22023 a count needs a submission id', 'a submission id is required');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', -1, gen_random_uuid())), 'ERR 22023 a count is a whole number from 0 to 100000', 'a negative count is refused');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 100001, gen_random_uuid())), 'ERR 22023 a count is a whole number from 0 to 100000', 'a count over 100000 is refused');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', null, gen_random_uuid())), 'ERR 22023 a count is a whole number from 0 to 100000', 'a count is required');
select matches(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 0, gen_random_uuid())), '^[0-9a-f-]{36}$', 'twin: zero is a count');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid(), now() + interval '10 minutes')), 'ERR 22023 the count time is in the future', 'a count time more than 5 minutes ahead is refused');
select matches(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid(), now() + interval '4 minutes')), '^[0-9a-f-]{36}$', 'twin: 4 minutes ahead (a clock a little fast) is fine');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid(), now() - interval '8 days')), 'ERR 22023 the count time is more than 7 days ago', 'a count older than 7 days is refused');
select matches(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid(), now() - interval '6 days')), '^[0-9a-f-]{36}$', 'twin: 6 days ago is fine');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid(), 'infinity')), 'ERR 22023 invalid time', 'infinity is refused');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a2', 5, gen_random_uuid())), 'ERR 22023 unknown space at this location', 'a space of another location is refused');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1_lane', 5, gen_random_uuid(), null, pg_temp.gid('pt1'))), 'ERR 22023 that counting point belongs to another space', 'a point of another space is refused');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a2', 5, gen_random_uuid(), null, pg_temp.gid('pt_a2'))), 'ERR 22023 unknown space at this location', 'a point of another location is refused');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid(), null, pg_temp.gid('pt1'), repeat('n', 501))), 'ERR 22023 a note can have at most 500 characters', 'a note over 500 characters is refused');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.archive_headcount_point(%L)', pg_temp.gid('pt_lane'))), '', 'the lane point is archived again');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1_lane', 5, gen_random_uuid(), null, pg_temp.gid('pt_lane'))), 'ERR 22023 unknown counting point at this location', 'an archived point is refused');
insert into ids values ('c_lane', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1_lane', 500, gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select is((select capacity is null and not over_capacity from public.headcounts where id = pg_temp.gid('c_lane')), true, 'a space without a capacity is never over capacity');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 3, pg_temp.id('cs_oa'))), '^[0-9a-f-]{36}$', 'org admin A enters a count at A1');
select is(pg_temp.v(pg_temp.rec('loc_a2', 'space_a2', 3, pg_temp.id('cs_oa'))), 'ERR 22023 that submission id was already used', 'the same submission id for another location is refused');

-- who may enter counts
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid())), 'ERR 42501 not allowed', 'staff A2 cannot enter counts at A1');
select matches(pg_temp.v(pg_temp.rec('loc_a2', 'space_a2', 5, gen_random_uuid())), '^[0-9a-f-]{36}$', 'twin: staff A2 enters counts at A2');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid())), 'ERR 42501 not allowed', 'staff B1 cannot enter counts at A1');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid())), 'ERR 42501 not allowed', 'a user without an account cannot');
select pg_temp.act_as('u_disabled_a');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid())), 'ERR 42501 not allowed', 'a disabled account cannot');
select pg_temp.act_as('u_platform');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid())), 'ERR 42501 not allowed', 'a platform admin without a person here cannot (nobody to record as entered by)');
select pg_temp.act_as('anon');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid())), 'ERR 42501 permission denied for function record_headcount', 'anon cannot call it');
select pg_temp.act_as('service_role');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid())), 'ERR 42501 not signed in', 'the server key without a user cannot');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'headcounts', 'view');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid())), 'ERR 42501 not allowed', 'headcounts = view cannot enter counts');
select cmp_ok(pg_temp.cnt('headcounts', format('location_id = %L', pg_temp.id('loc_a1'))), '>', 0::bigint, 'but reads them');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_staff_a1') and module_key = 'headcounts';
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'headcounts', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid())), 'ERR 42501 not allowed', 'with headcounts turned off at A1, staff cannot enter counts there');
select is(pg_temp.cnt('headcounts', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint, 'and read none there');
select is(pg_temp.cnt('headcount_points', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint, 'nor the points');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.save_headcount_point(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Off')), 'ERR 42501 not allowed', 'nor can the manager add points there');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1') and module_key = 'headcounts';

-- RLS
select pg_temp.act_as('u_staff_a1');
select cmp_ok(pg_temp.cnt('headcounts', format('location_id = %L', pg_temp.id('loc_a1'))), '>', 0::bigint, 'twin: back on, staff A1 reads the A1 counts');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('headcounts', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint, 'staff A2 reads no A1 counts');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.cnt('headcounts', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint, 'staff B1 reads no org A counts');
select pg_temp.act_as('anon');
select is(pg_temp.cnt('headcounts'), -1::bigint, 'anon has no SELECT on headcounts');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('headcounts'), -1::bigint, 'service_role has no SELECT on headcounts');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try(format($q$insert into public.headcounts (organization_id, location_id, space_id, counted_at, count, entered_by_person_id, client_submission_id) values (%L, %L, %L, now(), 1, %L, gen_random_uuid())$q$,
                             pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.id('p_orgadmin_a'))), '42501', 'no tenant inserts counts directly');
select is(pg_temp.affected(format('update public.headcounts set count = 1 where id = %L', pg_temp.gid('c1'))), -1::bigint, 'no tenant updates counts');

-- append-only and table checks, for every role
select pg_temp.act_as('postgres');
select throws_ok(format('update public.headcounts set count = 11 where id = %L', pg_temp.gid('c1')), '42501', null, 'the owner cannot change a count (append-only: enter a new one)');
select throws_ok(format('delete from public.headcounts where id = %L', pg_temp.gid('c1')), '42501', null, 'the owner cannot delete a count');
select throws_ok('truncate public.headcounts', '42501', null, 'the owner cannot truncate counts');
select throws_ok(format($q$insert into public.headcounts (organization_id, location_id, space_id, counted_at, count, entered_by_person_id, client_submission_id) values (%L, %L, %L, now() - interval '8 days', 1, %L, gen_random_uuid())$q$,
                        pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.id('p_staff_a1')), '23514', null, 'the table refuses a count older than 7 days');
select throws_ok(format($q$insert into public.headcounts (organization_id, location_id, space_id, counted_at, count, capacity, over_capacity, entered_by_person_id, client_submission_id) values (%L, %L, %L, now(), 60, 50, false, %L, gen_random_uuid())$q$,
                        pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.id('p_staff_a1')), '23514', null, 'the table keeps over_capacity consistent with count and capacity');
select throws_ok(format($q$insert into public.headcounts (organization_id, location_id, space_id, point_id, counted_at, count, entered_by_person_id, client_submission_id) values (%L, %L, %L, %L, now(), 1, %L, gen_random_uuid())$q$,
                        pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), pg_temp.gid('pt1'), pg_temp.id('p_staff_a1')), '23503', null, 'the table refuses a point of another space (composite foreign key)');

-- audit: the note is redacted
select is((select new_row ->> 'note' from public.audit_log where table_name = 'headcounts' and row_id = pg_temp.gid('c1')::text and action = 'insert'), '[redacted]', 'the audit row of a count has its note redacted');
select is((select new_row ->> 'count' from public.audit_log where table_name = 'headcounts' and row_id = pg_temp.gid('c1')::text and action = 'insert'), '10', 'the count itself stays readable');
select is((select count(*) from public.audit_log where new_row::text like '%quiet morning%'), 0::bigint, 'the note text appears nowhere in the audit log');

-- ===========================================================================
-- Over capacity: headcount.over_capacity, caps
-- ===========================================================================
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
insert into ids values ('o1', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 60, pg_temp.id('cs_o1'), null, null, 'packed'))::uuid);
select pg_temp.act_as('postgres');
select is((select over_capacity and not events_capped from public.headcounts where id = pg_temp.gid('o1')), true, 'a count over the space''s capacity is marked over capacity');
select is((select count(*) from public.outbox_events where type = 'headcount.over_capacity'), 1::bigint, 'and emits one headcount.over_capacity');
select is((select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k where e.type = 'headcount.over_capacity'),
  'anchor_at,capacity,count,headcount_id,location_id,space_id', 'payload keys: headcount_id, location_id, space_id, count, capacity, anchor_at');
select is((select (payload ->> 'headcount_id') || '|' || (payload ->> 'space_id') || '|' || (payload ->> 'count') || '|' || (payload ->> 'capacity') || '|' || entity_table
           from public.outbox_events where type = 'headcount.over_capacity'),
  pg_temp.gid('o1')::text || '|' || pg_temp.id('space_a1')::text || '|60|50|headcounts', 'the payload names the count, the space, the count and the capacity');
select is((select count(*) from public.outbox_events where payload::text like '%packed%'), 0::bigint, 'the payload carries no note');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 61, pg_temp.id('cs_o1'))), pg_temp.gid('o1')::text, 'a retry returns the first count');
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events where type = 'headcount.over_capacity'), 1::bigint, 'and emits nothing more');
-- per person: 1 per hour (20261210000200 L1; o1 was the space's first alert this hour, which also used staff A1's one)
select pg_temp.act_as('u_staff_a1');
insert into ids values ('o2', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 55, gen_random_uuid()))::uuid);
insert into ids values ('o3', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 56, gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select is((select string_agg(events_capped::text, ',' order by count) from public.headcounts where id in (pg_temp.gid('o2'), pg_temp.gid('o3'))), 'true,true',
  'staff A1''s second and third over-capacity counts save with events_capped (1 per person per hour)');
select is((select count(*) from public.outbox_events where type = 'headcount.over_capacity'), 1::bigint, 'one event so far');
-- per space: 4 per hour
select pg_temp.act_as('u_manager_a1');
insert into ids values ('o4', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 70, gen_random_uuid()))::uuid);
insert into ids values ('o5', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 71, gen_random_uuid()))::uuid);
select pg_temp.act_as('u_locadmin_a1');
insert into ids values ('o6', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 72, gen_random_uuid()))::uuid);
select pg_temp.act_as('u_orgadmin_a');
insert into ids values ('o7', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 73, gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select is((select string_agg(events_capped::text, ',' order by count) from public.headcounts where id in (pg_temp.gid('o4'), pg_temp.gid('o5'), pg_temp.gid('o6'), pg_temp.gid('o7'))), 'false,true,false,false',
  'the manager''s first alerts and second is held back; the location admin and the org admin each alert');
select is((select count(*) from public.outbox_events where type = 'headcount.over_capacity'), 4::bigint, 'four events for the space this hour');
-- a fresh allowance (the person counters cleared) still meets the space cap
delete from private.rate_limit_counters where bucket = 'headcounts.over_capacity_person';
select pg_temp.act_as('u_staff_a1');
insert into ids values ('o8', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 74, gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select is((select events_capped from public.headcounts where id = pg_temp.gid('o8')), true, 'the 5th alert for the space this hour saves with events_capped (4 per space per hour)');
select is((select count(*) from public.outbox_events where type = 'headcount.over_capacity'), 4::bigint, 'still four events');
select pg_temp.act_as('u_staff_a2');
select matches(pg_temp.v(pg_temp.rec('loc_a2', 'space_a2', 31, gen_random_uuid())), '^[0-9a-f-]{36}$', 'twin: another space has its own cap');
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events where type = 'headcount.over_capacity' and payload ->> 'space_id' = pg_temp.id('space_a2')::text), 1::bigint, 'and alerts');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 12, gen_random_uuid())) ~ '^[0-9a-f-]{36}$', true, 'counts within capacity are never limited by the alert caps');

-- ===========================================================================
-- worker_over_capacity_recipients
-- ===========================================================================
select pg_temp.act_as('postgres');
insert into ids select 'ev_staff', id from public.outbox_events where type = 'headcount.over_capacity' and entity_id = pg_temp.gid('o1');
insert into ids select 'ev_mgr', id from public.outbox_events where type = 'headcount.over_capacity' and entity_id = pg_temp.gid('o4');
select pg_temp.act_as('service_role');
select is((select string_agg(p.first_name || ':' || r.reason, ', ' order by p.first_name) from public.worker_over_capacity_recipients(pg_temp.gid('ev_staff')) r
           join pg_temp.people_names p on p.id = r.person_id),
  'Lou:headcounts_admin, Mia:headcounts_admin, Olive:headcounts_admin', 'nobody on shift: every headcounts admin at A1');
select is((select string_agg(p.first_name || ':' || r.reason, ', ' order by p.first_name) from public.worker_over_capacity_recipients(pg_temp.gid('ev_mgr')) r
           join pg_temp.people_names p on p.id = r.person_id),
  'Lou:headcounts_admin, Olive:headcounts_admin', 'the person who entered the count is left out');
select pg_temp.act_as('postgres');
select pg_temp.mk_shift('loc_a1', pg_temp.id('p_manager_a1'), now() - interval '1 hour', now() + interval '3 hours');
select pg_temp.mk_shift('loc_a1', pg_temp.id('p_staff_a1'), now() - interval '1 hour', now() + interval '3 hours');
select pg_temp.mk_shift('loc_a1', pg_temp.id('p_locadmin_a1'), now() + interval '1 hour', now() + interval '3 hours');
select pg_temp.act_as('service_role');
select is((select string_agg(p.first_name || ':' || r.reason, ', ' order by p.first_name) from public.worker_over_capacity_recipients(pg_temp.gid('ev_staff')) r
           join pg_temp.people_names p on p.id = r.person_id),
  'Mia:manager_on_shift', 'a manager on shift now (headcounts admin) is told; staff on shift and an admin whose shift starts later are not');
select is((select string_agg(p.first_name || ':' || r.reason, ', ' order by p.first_name) from public.worker_over_capacity_recipients(pg_temp.gid('ev_mgr')) r
           join pg_temp.people_names p on p.id = r.person_id),
  'Lou:headcounts_admin, Olive:headcounts_admin', 'when the only manager on shift entered the count, the admins are told instead');
select is((select count(*) from public.worker_over_capacity_recipients((select id from public.outbox_events where type = 'handoff.posted' limit 1))), 0::bigint, 'another event type: nobody');
select is((select count(*) from public.worker_over_capacity_recipients(gen_random_uuid())), 0::bigint, 'an unknown event: nobody');
select pg_temp.act_as_service('u_orgadmin_a');
select is(pg_temp.try(format('select * from public.worker_over_capacity_recipients(%L)', pg_temp.gid('ev_staff'))), '42501', 'service_role carrying a user JWT is refused');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try(format('select * from public.worker_over_capacity_recipients(%L)', pg_temp.gid('ev_staff'))), '42501', 'a signed-in user cannot call the worker function');
select pg_temp.act_as('postgres');
select is(private.workflow_trigger_types() && array['headcount.over_capacity', 'handoff.posted'], false, 'neither headcount.over_capacity nor handoff.posted is a workflow trigger');

select * from finish();
rollback;
