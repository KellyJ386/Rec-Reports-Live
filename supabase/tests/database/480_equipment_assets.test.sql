-- Phase 5b equipment (20261212000100_equipment_and_maintenance): asset categories (seeded for every organization,
-- equipment admin at organization scope), assets (equipment admin at the location writes, equipment view reads; tags
-- unique per organization among active assets, case-insensitive), out of service with a reason and its events, archive
-- and restore, booking_space_warnings (the space, its parent and its children; facility_schedule view), module switches.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(67);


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

-- BEGIN P5B SETUP: byte-identical in every Phase 5b file (480-500). Helpers.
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
-- cat: the id of an asset category by organization and key.
create function pg_temp.cat(p_org text, p_key text) returns uuid language sql stable security definer set search_path = ''
as $f$ select c.id from public.asset_categories c where c.organization_id = pg_temp.id(p_org) and c.key = p_key $f$;
grant execute on function pg_temp.cat(text, text) to public;
-- today_a1: today's date at A1 (America/New_York).
create function pg_temp.today_a1() returns date language sql stable
as $f$ select (now() at time zone 'America/New_York')::date $f$;
grant execute on function pg_temp.today_a1() to public;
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
-- END P5B SETUP

-- ===========================================================================
-- 1. Asset categories: defaults for every organization, equipment admin at organization scope
-- ===========================================================================
select is(pg_temp.ocnt('asset_categories', format('organization_id = %L', pg_temp.id('org_a'))), 7::bigint,
  'org A has the 7 default asset categories (seeded by the organization bootstrap)');
select is((select array_agg(c.label order by c.sort_order) from public.asset_categories c where c.organization_id = pg_temp.id('org_b')),
  array['HVAC', 'Pool mechanical', 'Fitness equipment', 'Scoreboards and AV', 'Vehicles', 'Building', 'Other'],
  'org B has the same defaults, in order');
insert into public.organizations (id, name, slug) values (pg_temp.id('org_c'), 'Test Org C', 'test-org-c');
select is(pg_temp.ocnt('asset_categories', format('organization_id = %L', pg_temp.id('org_c'))), 7::bigint,
  'a new organization gets them too');

select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('asset_categories'), 7::bigint, 'staff A1 reads the 7 categories of org A, none of org B or C');
select matches(pg_temp.v($$public.save_asset_category(pg_temp.id('org_a'), 'Pool chemicals')$$), '^ERR 42501', 'staff A1 cannot add a category');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v($$public.save_asset_category(pg_temp.id('org_a'), 'Pool chemicals')$$), '^ERR 42501',
  'manager A1 (equipment admin at A1 only) cannot add a category: categories are organization-wide');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.v($$public.save_asset_category(pg_temp.id('org_a'), 'Pool chemicals')$$), '^ERR 42501', 'org admin B cannot add one to org A');
select matches(pg_temp.v(format('public.archive_asset_category(%L)', pg_temp.cat('org_a', 'vehicles'))), '^ERR 42501', 'nor archive one of org A');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select matches(pg_temp.v($$public.save_asset_category(pg_temp.id('org_a'), 'Pool chemicals')$$), '^ERR 42501', 'org admin A at aal1 is refused');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.keep('cat_chem', $$public.save_asset_category(pg_temp.id('org_a'), ' Pool chemicals ')$$), '^[0-9a-f-]{36}$',
  'twin: org admin A adds "Pool chemicals"');
select is(pg_temp.oval(format('(select key || '' '' || label || '' '' || sort_order from public.asset_categories where id = %L)', pg_temp.gid('cat_chem'))),
  'pool_chemicals Pool chemicals 110', 'its key comes from the label and it goes last');
select matches(pg_temp.v($$public.save_asset_category(pg_temp.id('org_a'), 'POOL CHEMICALS')$$), '^ERR 22023 a category with that label already exists',
  'a label is unique per organization, case-insensitive');
select is(pg_temp.v(format('public.save_asset_category(%L, %L, 5, %L)', pg_temp.id('org_a'), 'Chemicals', pg_temp.gid('cat_chem'))),
  pg_temp.gid('cat_chem')::text, 'org admin A renames it and moves it first');
select is(pg_temp.oval(format('(select key || '' '' || label || '' '' || sort_order from public.asset_categories where id = %L)', pg_temp.gid('cat_chem'))),
  'pool_chemicals Chemicals 5', 'the key never changes');
select matches(pg_temp.v(format('public.save_asset_category(%L, %L, null, %L)', pg_temp.id('org_b'), 'Moved', pg_temp.gid('cat_chem'))), '^ERR 42501',
  'a category cannot be saved under another organization');
select is(pg_temp.v(format('public.archive_asset_category(%L)', pg_temp.gid('cat_chem'))), '', 'org admin A archives it');
select is(pg_temp.cnt('asset_categories', 'archived_at is null'), 7::bigint, 'seven active categories again');
select pg_temp.act_as('postgres');
update public.asset_categories set archived_at = now()
where organization_id = pg_temp.id('org_a') and key not in ('other', 'pool_chemicals') and archived_at is null;
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(format('public.archive_asset_category(%L)', pg_temp.cat('org_a', 'other'))), '^ERR 22023 keep at least one category',
  'the last active category cannot be archived');
select pg_temp.act_as('postgres');
update public.asset_categories set archived_at = null where organization_id = pg_temp.id('org_a') and key <> 'pool_chemicals';
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- 2. Assets: equipment admin at the location writes, equipment view reads
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(format('public.save_asset(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.cat('org_a', 'hvac'), 'Heater')), '^ERR 42501',
  'staff A1 (equipment view) cannot add an asset');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('heater', format('public.save_asset(%L, %L, %L, %L, %L, %L, %L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.cat('org_a', 'pool_mechanical'),
  'Main pool heater', pg_temp.id('space_a1'), 'PH-1', 'Raypak', 'R406', 'SN123', pg_temp.today_a1() - 400)), '^[0-9a-f-]{36}$',
  'twin: manager A1 (equipment admin at A1) adds the pool heater with a tag');
select matches(pg_temp.v(format('public.save_asset(%L, %L, %L)', pg_temp.id('loc_a2'), pg_temp.cat('org_a', 'hvac'), 'A2 heater')), '^ERR 42501',
  'manager A1 cannot add an asset at A2');
select matches(pg_temp.v(format('public.save_asset(%L, %L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.cat('org_a', 'hvac'), 'Wrong space', pg_temp.id('space_a2'))),
  '^ERR 22023 unknown space at this location', 'a space of another location is refused');
select matches(pg_temp.v(format('public.save_asset(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.cat('org_b', 'hvac'), 'Wrong category')),
  '^ERR 22023 unknown category', 'a category of another organization is refused');
select matches(pg_temp.v(format('public.save_asset(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.gid('cat_chem'), 'Archived category')),
  '^ERR 22023 unknown category', 'an archived category is refused for a new asset');
select matches(pg_temp.v(format('public.save_asset(%L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.cat('org_a', 'hvac'), '  ')),
  '^ERR 22023', 'a blank name is refused');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(format('public.save_asset(%L, %L, %L, null, %L)', pg_temp.id('loc_a2'), pg_temp.cat('org_a', 'hvac'), 'A2 heater', 'ph-1')),
  '^ERR 22023 an asset with that tag already exists', 'a tag is unique among the organization''s active assets, case-insensitive (also at another location)');
select matches(pg_temp.keep('a2_heater', format('public.save_asset(%L, %L, %L, null, %L)', pg_temp.id('loc_a2'), pg_temp.cat('org_a', 'hvac'), 'A2 heater', 'PH-2')),
  '^[0-9a-f-]{36}$', 'twin: another tag is fine');
select matches(pg_temp.v(format('public.save_asset(%L, %L, %L, null, null, null, null, null, null, %L)', pg_temp.id('loc_a2'), pg_temp.cat('org_a', 'hvac'),
  'Moved heater', pg_temp.gid('heater'))), '^ERR 42501', 'an asset cannot move to another location');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.keep('b_heater', format('public.save_asset(%L, %L, %L, %L, %L)', pg_temp.id('loc_b1'), pg_temp.cat('org_b', 'hvac'), 'B heater',
  pg_temp.id('space_b1'), 'PH-1')), '^[0-9a-f-]{36}$', 'org B may use the same tag');
select matches(pg_temp.v(format('public.save_asset(%L, %L, %L, null, null, null, null, null, null, %L)', pg_temp.id('loc_a1'), pg_temp.cat('org_a', 'hvac'),
  'Taken', pg_temp.gid('heater'))), '^ERR 42501', 'org admin B cannot change an asset of org A');
select is(pg_temp.cnt('assets'), 1::bigint, 'org admin B reads only the asset of org B');

select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('assets'), 1::bigint, 'staff A1 reads the asset at A1 (equipment view), not the one at A2');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('assets'), 1::bigint, 'staff A2 reads only the asset at A2');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('assets'), -1::bigint, 'service_role reads no asset table');
select pg_temp.act_as('anon');
select is(pg_temp.cnt('asset_categories'), -1::bigint, 'anon reads nothing');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.affected(format('update public.assets set name = %L where id = %L', 'x', pg_temp.gid('heater'))), -1::bigint,
  'no direct writes: an update by manager A1 is denied');
select is(pg_temp.v(format('public.save_asset(%L, %L, %L, %L, %L, null, null, null, null, %L)', pg_temp.id('loc_a1'), pg_temp.cat('org_a', 'pool_mechanical'),
  'Pool heater 1', pg_temp.id('space_a1'), 'PH-1', pg_temp.gid('heater'))), pg_temp.gid('heater')::text,
  'manager A1 renames the heater (every field replaced: make, model and serial cleared)');
select is(pg_temp.oval(format('(select name || ''|'' || coalesce(make, ''-'') || ''|'' || tag from public.assets where id = %L)', pg_temp.gid('heater'))),
  'Pool heater 1|-|PH-1', 'the change is saved');

-- ===========================================================================
-- 3. Status: out of service with a reason, events asset.out_of_service / asset.back_in_service
-- ===========================================================================
select matches(pg_temp.v(format('public.set_asset_status(%L, %L)', pg_temp.gid('heater'), 'out_of_service')), '^ERR 22023',
  'out of service needs a reason');
select is(pg_temp.v(format('public.set_asset_status(%L, %L, %L)', pg_temp.gid('heater'), 'out_of_service', 'Igniter broken')), '',
  'manager A1 marks the heater out of service');
select is(pg_temp.evs('asset.out_of_service', pg_temp.gid('heater')), 1::bigint, 'one asset.out_of_service event');
select is(pg_temp.oval(format($q$(select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k
                                  where e.type = 'asset.out_of_service' and e.entity_id = %L)$q$, pg_temp.gid('heater'))),
  'anchor_at,asset_id,location_id,space_id', 'its payload is ids and a time only (no reason)');
select is(pg_temp.v(format('public.set_asset_status(%L, %L, %L)', pg_temp.gid('heater'), 'out_of_service', 'Igniter broken')), '',
  'the same status again changes nothing');
select is(pg_temp.evs('asset.out_of_service', pg_temp.gid('heater')), 1::bigint, 'and emits nothing');
select matches(pg_temp.v(format('public.set_asset_status(%L, %L, %L)', pg_temp.gid('heater'), 'in_service', 'Fixed')), '^ERR 22023',
  'a reason is only for out of service');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(format('public.set_asset_status(%L, %L)', pg_temp.gid('heater'), 'in_service')), '^ERR 42501', 'staff A1 cannot change the status');
select is(pg_temp.cnt('assets', 'status = ''out_of_service'' and out_of_service_reason = ''Igniter broken'''), 1::bigint,
  'staff A1 reads the status and the reason');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_asset_status(%L, %L)', pg_temp.gid('heater'), 'in_service')), '', 'back in service');
select is(pg_temp.evs('asset.back_in_service', pg_temp.gid('heater')), 1::bigint, 'one asset.back_in_service event');
select is(pg_temp.oval(format('(select coalesce(out_of_service_reason, ''none'') from public.assets where id = %L)', pg_temp.gid('heater'))), 'none',
  'the reason is cleared');
select is(pg_temp.v(format('public.set_asset_status(%L, %L)', pg_temp.gid('a2_heater'), 'retired')), 'ERR 42501 not allowed',
  'manager A1 cannot retire the asset at A2');

-- ===========================================================================
-- 4. Archive: the tag is free again; a restore needs it free
-- ===========================================================================
select is(pg_temp.v(format('public.archive_asset(%L)', pg_temp.gid('heater'))), '', 'manager A1 archives the heater');
select matches(pg_temp.v(format('public.set_asset_status(%L, %L)', pg_temp.gid('heater'), 'retired')), '^ERR 22023 this asset is archived',
  'an archived asset''s status cannot change');
select matches(pg_temp.keep('heater2', format('public.save_asset(%L, %L, %L, %L, %L)', pg_temp.id('loc_a1'), pg_temp.cat('org_a', 'pool_mechanical'),
  'New pool heater', pg_temp.id('space_a1'), 'PH-1')), '^[0-9a-f-]{36}$', 'its tag can be used again');
select matches(pg_temp.v(format('public.archive_asset(%L, false)', pg_temp.gid('heater'))), '^ERR 22023 an asset with that tag already exists',
  'so the old one cannot be restored while the tag is taken');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- 5. booking_space_warnings: out-of-service assets in the space, its parent or its children (facility_schedule view)
-- ===========================================================================
select pg_temp.act_as('postgres');
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('gym'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'Gym'
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'gym';
insert into public.spaces (id, organization_id, location_id, space_kind_id, parent_space_id, name)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, pg_temp.id('gym'), v.nm
from (values ('court_a', 'Court A'), ('court_b', 'Court B')) v (k, nm)
join public.space_kinds k on k.organization_id = pg_temp.id('org_a') and k.key = 'court';
insert into public.assets (id, organization_id, location_id, space_id, category_id, name, status, out_of_service_reason, status_changed_at) values
  (pg_temp.id('scoreboard'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('gym'), pg_temp.cat('org_a', 'scoreboards_av'), 'Scoreboard', 'out_of_service', 'No power', now()),
  (pg_temp.id('hoop'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_a'), pg_temp.cat('org_a', 'fitness_equipment'), 'Hoop', 'out_of_service', 'Bent rim', now()),
  (pg_temp.id('fan'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_b'), pg_temp.cat('org_a', 'hvac'), 'Fan', 'in_service', null, null),
  (pg_temp.id('old_hoop'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('court_b'), pg_temp.cat('org_a', 'fitness_equipment'), 'Old hoop', 'out_of_service', 'Gone', now());
update public.assets set archived_at = now() where id = pg_temp.id('old_hoop');
create function pg_temp.warn(p_space text) returns text language plpgsql as $f$
declare r text;
begin
  select coalesce(string_agg(w.asset_name || '@' || w.space_name || ':' || w.out_of_service_reason, ', ' order by w.space_name, w.asset_name), '')
    into r from public.booking_space_warnings(pg_temp.id('loc_a1'), pg_temp.id(p_space), now() + interval '1 day', now() + interval '25 hours') w;
  return r;
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.warn(text) to public;
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.warn('court_a'), 'Hoop@Court A:Bent rim, Scoreboard@Gym:No power', 'Court A: its own hoop and the scoreboard of its parent (staff A1, facility_schedule view)');
select is(pg_temp.warn('gym'), 'Hoop@Court A:Bent rim, Scoreboard@Gym:No power', 'the Gym: its scoreboard and the hoop of its child');
select is(pg_temp.warn('court_b'), 'Scoreboard@Gym:No power', 'Court B: only the parent''s scoreboard (the fan works, the old hoop is archived)');
select is(pg_temp.warn('space_a1'), '', 'the pool: nothing (the heaters are in service)');
select is(pg_temp.v(format('(select count(*) from public.booking_space_warnings(%L, %L, now() + interval ''2 hours'', now() + interval ''1 hour''))',
  pg_temp.id('loc_a1'), pg_temp.id('gym'))), 'ERR 22023 invalid time', 'an end before the start is refused');
select is(pg_temp.v(format('(select count(*) from public.booking_space_warnings(%L, %L, now(), now() + interval ''1 hour''))',
  pg_temp.id('loc_a1'), pg_temp.id('space_a2'))), 'ERR 22023 unknown space at this location', 'a space of another location is refused');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.warn('gym'), 'ERR 42501 not allowed', 'staff A2 (not at A1) is refused');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.warn('gym'), 'ERR 42501 not allowed', 'staff B1 (other organization) is refused');
select pg_temp.act_as('anon');
select matches(pg_temp.warn('gym'), '^ERR 42501 permission denied', 'anon cannot call it');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'facility_schedule', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.warn('gym'), 'ERR 42501 not allowed', 'with the facility schedule off at A1 it is refused');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'facility_schedule', true);

-- ===========================================================================
-- 6. Equipment switched off at a location
-- ===========================================================================
select pg_temp.module('loc_a1', 'equipment', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('assets'), 0::bigint, 'with equipment off at A1, staff A1 reads no asset there');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(format('public.set_asset_status(%L, %L, %L)', pg_temp.gid('heater2'), 'out_of_service', 'x')), '^ERR 42501',
  'and manager A1 cannot change one');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'equipment', true);

select pg_temp.act_as('postgres');
select * from finish();
rollback;
