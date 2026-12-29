-- Phase 15 (20261227000600): a new customer and quick setup. Only a platform admin makes an organization; an organization admin sets
-- up a location in one press, a second press adds nothing, one bad entry changes nothing, and the starter checklists are all valid.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(30);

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
delete from public.facility_public_links;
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

create function pg_temp.v(p_sql text) returns text language plpgsql as $$
declare r text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.v(text) to public;
-- val: a value read with the owner's rights.
create function pg_temp.val(p_sql text) returns text language plpgsql security definer set search_path = '' as $$
declare r text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
end $$;
grant execute on function pg_temp.val(text) to public;
create temp table ids (k text primary key, id uuid);
grant all on ids to public;
create function pg_temp.g(p_k text) returns uuid language sql stable as $$ select id from ids where k = p_k $$;
grant execute on function pg_temp.g(text) to public;
-- keep: run a call that returns an id, remember it, and answer 'id' (or the error).
create function pg_temp.keep(p_k text, p_sql text) returns text language plpgsql as $$
declare r text := pg_temp.v(p_sql);
begin
  if r ~ '^[0-9a-f-]{36}$' then
    insert into ids values (p_k, r::uuid) on conflict (k) do update set id = excluded.id;
    return 'id';
  end if;
  return r;
end $$;
grant execute on function pg_temp.keep(text, text) to public;

select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.create_customer_organization('New Rec', 'Main', 'America/New_York', 'Ann', 'Admin', 'ann@test.invalid')$$), 'ERR 42501 not allowed', 'an organization admin cannot make a customer');
select pg_temp.act_as('u_platform', 'aal1');
select is(pg_temp.v($$public.create_customer_organization('New Rec', 'Main', 'America/New_York', 'Ann', 'Admin', 'ann@test.invalid')$$), 'ERR 42501 not allowed', 'nor a platform admin without the second step');
select pg_temp.act_as('u_platform');
select is(pg_temp.v($$public.create_customer_organization('New Rec', 'Main', 'Mars/Base', 'Ann', 'Admin', 'ann@test.invalid')$$), 'ERR 22023 choose a time zone from the list', 'a real time zone');
select is(pg_temp.v($$public.create_customer_organization('New Rec', 'Main', 'America/New_York', 'Ann', 'Admin', 'ann')$$), 'ERR 22023 the first admin needs an email address', 'a real email');
select is(pg_temp.v($$public.create_customer_organization('  ', 'Main', 'America/New_York', 'Ann', 'Admin', 'ann@test.invalid')$$), 'ERR 22023 the organization needs a name of 1 to 200 characters', 'a name');
create temp table made as select * from public.create_customer_organization('Town of Example: Recreation', 'Main Center', 'America/Chicago', 'Ann', 'Admin', 'Ann@Test.invalid');
select is((select o.name || '/' || o.slug || '/' || s.default_timezone || '/' || l.name || '/' || l.timezone from made m join public.organizations o on o.id = m.organization_id
           join public.organization_settings s on s.organization_id = o.id join public.locations l on l.id = m.location_id),
  'Town of Example: Recreation/town-of-example-recreation/America/Chicago/Main Center/America/Chicago', 'the organization and its first location');
select is(pg_temp.v($$public.create_customer_organization('town of example: recreation', 'Main', 'America/New_York', 'Ann', 'Admin', 'ann@test.invalid')$$), 'ERR 22023 an organization with that name already exists', 'not twice');
select pg_temp.act_as('postgres');
select is((select p.email || '/' || r.key || '/' || coalesce(a.location_id::text, 'everywhere') from made m join public.people p on p.id = m.person_id
           join public.role_assignments a on a.person_id = p.id join public.roles r on r.id = a.role_id), 'ann@test.invalid/admin/everywhere', 'its first admin, for every location');
select is((select count(*) from public.space_kinds k join made m on m.organization_id = k.organization_id), 8::bigint, 'with the default kinds of space');

-- ---------------------------------------------------------------------------
-- Quick setup
-- ---------------------------------------------------------------------------
create temp table plan as select '{"spaces": [{"kind": "pool", "name": "Lap pool", "count": true}, {"kind": "gym", "name": "Gym", "count": true}, {"kind": "room", "name": "Party room"}],
  "job_titles": ["Lifeguard", "Front desk"], "positions": ["Lifeguard", "Front desk"], "checklists": ["pool_opening", "front_desk_open"],
  "readings": ["pool_ph"], "modules_off": ["billing"]}'::jsonb p;
grant select on plan to public;
create function pg_temp.qs(p_loc text, p_plan jsonb) returns text language sql as $$
  select pg_temp.v(format('(select string_agg(item || %L || added || %L || kept, %L order by item) from public.apply_quick_setup(%L, %L))', '=', '+', ' ', pg_temp.id(p_loc), p_plan)) $$;
grant execute on function pg_temp.qs(text, jsonb) to public;
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.qs('loc_a1', (select p from plan)), 'ERR 42501 not allowed', 'an admin of one location cannot (job titles are the organization''s)');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.qs('loc_a1', (select p from plan)), 'ERR 42501 not allowed', 'nor another organization''s admin');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.qs('loc_a1', '{"spaces": [{"kind": "pool", "name": "Lap pool"}], "checklists": ["nope"]}'), 'ERR 22023 choose starter checklists from the list', 'an unknown checklist is refused');
select is((select count(*) from public.spaces s where s.name = 'Lap pool'), 0::bigint, 'and nothing of that press stays');
select is(pg_temp.qs('loc_a1', '{"people": ["x"]}'), 'ERR 22023 that setup list is not valid', 'an unknown part is refused');
select is(pg_temp.qs('loc_a1', '{"spaces": ["x"]}'), 'ERR 22023 that setup list is not valid', 'so is a wrong shape');
select is(pg_temp.qs('loc_a1', '{"spaces": [{"kind": "moon", "name": "x"}]}'), 'ERR 22023 unknown kind of space', 'and an unknown kind');
select is(pg_temp.qs('loc_a1', '{"modules_off": ["people_roles"]}'), 'ERR 22023 this module cannot be turned off', 'and switching off a core module');
select is(pg_temp.qs('loc_a1', (select p from plan)), 'checklists=2+0 headcount_points=2+0 job_titles=1+1 modules_off=1+0 positions=2+0 readings=1+0 spaces=3+0',
  'one press adds it all; Lifeguard was already a job title');
select is(pg_temp.qs('loc_a1', (select p from plan)), 'checklists=0+2 headcount_points=0+2 job_titles=0+2 modules_off=0+1 positions=0+2 readings=0+1 spaces=0+3', 'a second press adds nothing');
select is((select string_agg(s.name, ',' order by s.sort_order) from public.spaces s where s.location_id = pg_temp.id('loc_a1') and s.sort_order > 0), 'Lap pool,Gym,Party room', 'in the order given');
select is((select string_agg(t.name || ':' || v.status, ',' order by t.name) from public.form_templates t join public.form_template_versions v on v.template_id = t.id where t.location_id = pg_temp.id('loc_a1')),
  'Front desk opening:draft,Pool opening:draft', 'the checklists wait as drafts');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'billing')::text, 'none', 'billing is off there');
select is((select count(*) from public.spaces s where s.location_id = pg_temp.id('loc_a2') and s.name = 'Gym'), 0::bigint, 'the other location is untouched');

-- A press that also switches off a module it just used can be repeated.
select is(pg_temp.qs('loc_a2', '{"readings": ["pool_ph"], "checklists": ["gym_opening"], "modules_off": ["forms", "readings"]}'),
  'checklists=1+0 headcount_points=0+0 job_titles=0+0 modules_off=2+0 positions=0+0 readings=1+0 spaces=0+0', 'starters, and then their modules off');
select is(pg_temp.qs('loc_a2', '{"readings": ["pool_ph"], "checklists": ["gym_opening"], "modules_off": ["forms", "readings"]}'),
  'checklists=0+1 headcount_points=0+0 job_titles=0+0 modules_off=0+2 positions=0+0 readings=0+1 spaces=0+0', 'the same press again is not refused');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a2');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level)
values (pg_temp.id('org_a'), pg_temp.id('p_orgadmin_a'), pg_temp.id('loc_a2'), 'locations_spaces', 'view');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.qs('loc_a2', '{"spaces": [{"kind": "room", "name": "Room 9"}]}'), 'ERR 42501 not allowed', 'an admin whose level for spaces was lowered adds none here either');
select is(pg_temp.qs('loc_a2', '{"job_titles": ["Lifeguard"]}'), 'checklists=0+0 headcount_points=0+0 job_titles=0+1 modules_off=0+0 positions=0+0 readings=0+0 spaces=0+0', 'the rest still works');

-- The whole library is valid and every one can be applied.
select pg_temp.act_as('postgres');
select is((select count(*) from unnest(private.starter_checklist_keys()) k where private.validate_form_fields(private.starter_checklist_fields(k)) and private.starter_checklist_name(k) is not null), 18::bigint,
  'all 18 starter checklists have a name and valid questions');
select is((select count(distinct private.starter_checklist_name(k)) from unnest(private.starter_checklist_keys()) k), 18::bigint, 'and different names');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.qs('loc_a2', jsonb_build_object('checklists', (select jsonb_agg(k) from unnest(array['pool_opening', 'pool_closing', 'gym_opening', 'gym_closing', 'fitness_floor_walk', 'building_close', 'restroom_check',
  'locker_room_check', 'front_desk_open', 'front_desk_close', 'weight_room_check', 'studio_check', 'court_changeover', 'field_inspection', 'playground_inspection', 'room_turnover', 'aed_first_aid_check', 'fire_safety_walk']) k))),
  'checklists=17+1 headcount_points=0+0 job_titles=0+0 modules_off=0+0 positions=0+0 readings=0+0 spaces=0+0', 'all of them at once (one was there)');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
