-- Phase 4c (20261210000100): the daily log. Categories (seeded, organization admins only), entries (append-only,
-- local business date, corrections, required submission id with replay), handoffs and handoff.posted (payload
-- without text, per-person limit, per-location cap), mark_handoff_read, RLS and module switches, audit redaction,
-- and worker_handoff_recipients.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(120);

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
create function pg_temp.cat(p_org text, p_key text) returns uuid language sql stable security definer set search_path = ''
as $f$ select c.id from public.daily_log_categories c where c.organization_id = pg_temp.id(p_org) and c.key = p_key $f$;
grant execute on function pg_temp.cat(text, text) to public;
create function pg_temp.reset_limits() returns void language sql as $f$ delete from private.rate_limit_counters $f$;
-- post: the SQL of a post_daily_log_entry call at a location of org A.
create function pg_temp.post(p_loc text, p_body text, p_csid uuid, p_handoff boolean default false, p_space text default null,
                             p_corrects uuid default null, p_cat uuid default null)
returns text language sql stable as $f$
  select format('public.post_daily_log_entry(%L::uuid, %L::uuid, %L, %L::uuid, %L::uuid, %L::boolean, %L::uuid)',
                pg_temp.id(p_loc), coalesce(p_cat, pg_temp.cat('org_a', 'general')), p_body, p_csid,
                case when p_space is not null then pg_temp.id(p_space) end, p_handoff, p_corrects)
$f$;
grant execute on function pg_temp.post(text, text, uuid, boolean, text, uuid, uuid) to public;
-- A scheduled shift for a person at a location (the week's schedule is made when missing, published by default).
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

-- ===========================================================================
-- Seeded categories and levels
-- ===========================================================================
select is((select string_agg(key || ':' || label, ', ' order by sort_order) from public.daily_log_categories
           where organization_id = pg_temp.id('org_a')),
  'general:General, facility:Facility, guest:Guest, safety:Safety, staffing:Staffing, maintenance_note:Maintenance note',
  'every organization gets the six default categories');
insert into public.organizations (id, name, slug) values (pg_temp.id('org_c'), 'Test Org C', 'test-org-c');
select is((select count(*) from public.daily_log_categories where organization_id = pg_temp.id('org_c')), 6::bigint,
  'a new organization gets them too');
select is((select string_agg(r.key || ' ' || d.level, ', ' order by r.rank) from public.role_default_permissions d
           join public.roles r on r.id = d.role_id where r.organization_id is null and d.module_key = 'daily_log' and r.key in ('staff', 'manager', 'admin')),
  'staff edit, manager admin, admin admin', 'daily_log defaults: staff edit, manager admin, admin admin');

-- ===========================================================================
-- Categories: daily_log admin at organization scope
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v($q$public.save_daily_log_category(pg_temp.id('org_a'), '  Lost and found ')$q$), '^[0-9a-f-]{36}$', 'org admin A adds a category');
select is((select key || '|' || label || '|' || sort_order from public.daily_log_categories where organization_id = pg_temp.id('org_a') and label = 'Lost and found'),
  'lost_and_found|Lost and found|70', 'the label is trimmed, the key comes from it, and it goes last');
select is(pg_temp.v($q$public.save_daily_log_category(pg_temp.id('org_a'), 'lost and FOUND')$q$), 'ERR 22023 a category with that label already exists', 'labels are unique per organization (any case)');
select is(pg_temp.v($q$public.save_daily_log_category(pg_temp.id('org_a'), '   ')$q$), 'ERR 22023 a label needs 1 to 100 characters', 'a blank label is refused');
select is(pg_temp.v($q$public.save_daily_log_category(pg_temp.id('org_a'), 'X', -1)$q$), 'ERR 22023 invalid order', 'a negative order is refused');
select is(pg_temp.v(format('public.save_daily_log_category(%L, %L, null, %L)', pg_temp.id('org_a'), 'Lost & found', pg_temp.cat('org_a', 'lost_and_found'))),
  (select id::text from public.daily_log_categories where organization_id = pg_temp.id('org_a') and key = 'lost_and_found'), 'renaming keeps the id');
select is((select key from public.daily_log_categories where label = 'Lost & found'), 'lost_and_found', 'and the key');
select is(pg_temp.v(format('public.save_daily_log_category(%L, %L, null, %L)', pg_temp.id('org_b'), 'Hijack', pg_temp.cat('org_a', 'guest'))), 'ERR 42501 not allowed',
  'a category of another organization cannot be renamed through your own organization id');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v($q$public.save_daily_log_category(pg_temp.id('org_a'), 'Local')$q$), 'ERR 42501 not allowed', 'a location admin (not organization scope) cannot add categories');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($q$public.save_daily_log_category(pg_temp.id('org_a'), 'Manager')$q$), 'ERR 42501 not allowed', 'a manager cannot add categories');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($q$public.save_daily_log_category(pg_temp.id('org_a'), 'Staff')$q$), 'ERR 42501 not allowed', 'staff cannot add categories');
select is(pg_temp.v(format('public.archive_daily_log_category(%L)', pg_temp.cat('org_a', 'guest'))), 'ERR 42501 not allowed', 'staff cannot archive categories');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($q$public.save_daily_log_category(pg_temp.id('org_a'), 'Other org')$q$), 'ERR 42501 not allowed', 'org admin B cannot add categories to org A');
select is(pg_temp.v(format('public.archive_daily_log_category(%L)', pg_temp.cat('org_a', 'guest'))), 'ERR 42501 not allowed', 'org admin B cannot archive org A categories');
select pg_temp.act_as('anon');
select is(pg_temp.v($q$public.save_daily_log_category(pg_temp.id('org_a'), 'Anon')$q$), 'ERR 42501 permission denied for function save_daily_log_category', 'anon cannot call it');
-- Test-only grant (rolled back with the test): since 20261221000100 service_role has no table privilege (580), but the
-- assertions below read rows while acting as the worker. Every function service_role can run is
-- SECURITY DEFINER (580), so this grant cannot make a worker call pass that would fail for real.
select pg_temp.act_as('postgres');
grant select on public.outbox_events to service_role;
select pg_temp.act_as('service_role');
select is(pg_temp.v($q$public.save_daily_log_category(pg_temp.id('org_a'), 'Server')$q$), 'ERR 42501 not signed in', 'the server key without a user is refused (not signed in)');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(format('public.archive_daily_log_category(%L)', pg_temp.cat('org_a', 'guest'))), '', 'org admin A archives a category');
select isnt((select archived_at from public.daily_log_categories where id = pg_temp.cat('org_a', 'guest')), null, 'it is archived');
select is(pg_temp.v(format('public.archive_daily_log_category(%L, false)', pg_temp.cat('org_a', 'guest'))), '', 'and restores it');
select pg_temp.act_as('postgres');
update public.daily_log_categories set archived_at = now() where organization_id = pg_temp.id('org_a') and key <> 'general';
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(format('public.archive_daily_log_category(%L)', pg_temp.cat('org_a', 'general'))), 'ERR 22023 keep at least one category', 'the last active category cannot be archived');
select pg_temp.act_as('postgres');
update public.daily_log_categories set archived_at = null where organization_id = pg_temp.id('org_a') and key not in ('general', 'staffing');
insert into public.daily_log_categories (organization_id, key, label) select pg_temp.id('org_c'), 'extra_' || n, 'Extra ' || n from generate_series(1, 44) n;
select pg_temp.act_as('postgres');
select is((select count(*) from public.daily_log_categories where organization_id = pg_temp.id('org_c')), 50::bigint, 'org C now has 50 categories');
-- an org C admin, at aal2
insert into auth.users (id, email) values (pg_temp.id('u_orgadmin_c'), 'orgadmin-c@test.invalid');
insert into public.people (id, organization_id, first_name, last_name) values (pg_temp.id('p_orgadmin_c'), pg_temp.id('org_c'), 'Cy', 'OrgAdminC');
insert into public.accounts (organization_id, person_id, user_id) values (pg_temp.id('org_c'), pg_temp.id('p_orgadmin_c'), pg_temp.id('u_orgadmin_c'));
insert into public.role_assignments (organization_id, person_id, role_id, location_id) values (pg_temp.id('org_c'), pg_temp.id('p_orgadmin_c'), pg_temp.sys_role('admin'), null);
select pg_temp.act_as('u_orgadmin_c');
select is(pg_temp.v($q$public.save_daily_log_category(pg_temp.id('org_c'), 'One too many')$q$), 'ERR 23514 at most 50 categories', 'at most 50 categories per organization');

-- RLS on categories
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('daily_log_categories', format('organization_id = %L', pg_temp.id('org_a'))), 7::bigint, 'staff A1 reads the categories of org A');
select is(pg_temp.cnt('daily_log_categories', format('organization_id = %L', pg_temp.id('org_b'))), 0::bigint, 'but none of org B');
select pg_temp.act_as('anon');
select is(pg_temp.cnt('daily_log_categories'), -1::bigint, 'anon has no SELECT on categories');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('daily_log_categories'), -1::bigint, 'service_role has no SELECT on categories');

-- ===========================================================================
-- Posting entries
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
insert into ids values ('e1', pg_temp.v(pg_temp.post('loc_a1', '  Wet floor by the lobby  ', pg_temp.id('cs_e1'), false, 'space_a1'))::uuid);
select isnt(pg_temp.gid('e1'), null, 'staff A1 writes an entry at A1');
select pg_temp.act_as('postgres');
select is((select business_date from public.daily_log_entries where id = pg_temp.gid('e1')), (now() at time zone 'America/New_York')::date,
  'its business date is the local date at A1');
select is((select author_person_id::text || '|' || body || '|' || is_handoff || '|' || space_id::text from public.daily_log_entries where id = pg_temp.gid('e1')),
  pg_temp.id('p_staff_a1')::text || '|Wet floor by the lobby|false|' || pg_temp.id('space_a1')::text, 'author, trimmed body, not a handoff, the space');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.post('loc_a1', 'Wet floor (retry)', pg_temp.id('cs_e1'))), pg_temp.gid('e1')::text, 'a retry with the same submission id returns the first entry');
select is(pg_temp.cnt('daily_log_entries', format('client_submission_id = %L', pg_temp.id('cs_e1'))), 1::bigint, 'and writes nothing more');
select is(pg_temp.v(pg_temp.post('loc_a1', 'No id', null)), 'ERR 22023 an entry needs a submission id', 'a submission id is required');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid(), false, null, null, pg_temp.cat('org_a', 'staffing'))), 'ERR 22023 unknown category', 'an archived category is refused');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid(), false, null, null, pg_temp.cat('org_b', 'general'))), 'ERR 22023 unknown category', 'a category of another organization is refused');
select is(pg_temp.v(format('public.post_daily_log_entry(%L, null, %L, %L)', pg_temp.id('loc_a1'), 'x', gen_random_uuid())), 'ERR 22023 choose a category', 'a category is required');
select is(pg_temp.v(pg_temp.post('loc_a1', '   ', gen_random_uuid())), 'ERR 22023 an entry needs 1 to 2000 characters', 'a blank entry is refused');
select is(pg_temp.v(pg_temp.post('loc_a1', repeat('x', 2001), gen_random_uuid())), 'ERR 22023 an entry needs 1 to 2000 characters', 'an entry over 2000 characters is refused');
select matches(pg_temp.v(pg_temp.post('loc_a1', repeat('x', 2000), gen_random_uuid())), '^[0-9a-f-]{36}$', 'twin: exactly 2000 characters is fine');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid(), false, 'space_a2')), 'ERR 22023 unknown space at this location', 'a space of another location is refused');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(pg_temp.post('loc_a1', 'At A1', pg_temp.id('cs_oa'))), '^[0-9a-f-]{36}$', 'org admin A writes at A1');
select is(pg_temp.v(pg_temp.post('loc_a2', 'Same id at A2', pg_temp.id('cs_oa'))), 'ERR 22023 that submission id was already used', 'the same submission id for another location is refused');
select is(pg_temp.v(pg_temp.post('loc_a2', 'At A2', gen_random_uuid(), false, null, pg_temp.gid('e1'))), 'ERR 22023 unknown entry at this location', 'a correction cannot point at another location''s entry');

-- corrections
select pg_temp.act_as('u_staff_a1');
insert into ids values ('e1c', pg_temp.v(pg_temp.post('loc_a1', 'Correction: the wet floor was by the pool', gen_random_uuid(), false, null, pg_temp.gid('e1')))::uuid);
select pg_temp.act_as('postgres');
select is((select corrects_entry_id from public.daily_log_entries where id = pg_temp.gid('e1c')), pg_temp.gid('e1'), 'a correction points at the earlier entry');
select is((select body from public.daily_log_entries where id = pg_temp.gid('e1')), 'Wet floor by the lobby', 'and the original stays as it was');
select throws_ok(format($q$insert into public.daily_log_entries (organization_id, location_id, business_date, author_person_id, category_id, body, corrects_entry_id, client_submission_id, created_at)
                         values (%L, %L, current_date, %L, %L, 'x', %L, gen_random_uuid(), now())$q$,
                        pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('p_staff_a2'), pg_temp.cat('org_a', 'general'), pg_temp.gid('e1')),
  '23514', 'a correction points at an earlier entry of this location', 'the table itself refuses a correction across locations');

-- who may write
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid())), 'ERR 42501 not allowed', 'staff A2 cannot write at A1');
select matches(pg_temp.v(pg_temp.post('loc_a2', 'At A2', gen_random_uuid())), '^[0-9a-f-]{36}$', 'twin: staff A2 writes at A2');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid())), 'ERR 42501 not allowed', 'staff B1 (other organization) cannot write at A1');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid())), 'ERR 42501 not allowed', 'a user without an account cannot write');
select pg_temp.act_as('u_disabled_a');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid())), 'ERR 42501 not allowed', 'a disabled account cannot write');
select pg_temp.act_as('u_platform');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid())), 'ERR 42501 not allowed', 'a platform admin without a person in the organization cannot write (no author)');
select pg_temp.act_as('anon');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid())), 'ERR 42501 permission denied for function post_daily_log_entry', 'anon cannot call it');
select pg_temp.act_as('service_role');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid())), 'ERR 42501 not signed in', 'the server key without a user cannot write');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'daily_log', 'view');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid())), 'ERR 42501 not allowed', 'daily_log = view cannot write');
select cmp_ok(pg_temp.cnt('daily_log_entries', format('location_id = %L', pg_temp.id('loc_a1'))), '>', 0::bigint, 'but still reads the log');
select pg_temp.act_as('postgres');
update public.user_permissions set level = 'none' where person_id = pg_temp.id('p_staff_a1') and module_key = 'daily_log';
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('daily_log_entries', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint, 'daily_log = none reads nothing');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_staff_a1') and module_key = 'daily_log';
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'daily_log', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid())), 'ERR 42501 not allowed', 'with daily_log turned off at A1, staff cannot write there');
select is(pg_temp.cnt('daily_log_entries', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint, 'and read nothing there');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(pg_temp.post('loc_a1', 'x', gen_random_uuid())), 'ERR 42501 not allowed', 'not even the org admin');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1') and module_key = 'daily_log';
select pg_temp.act_as('u_staff_a1');
select cmp_ok(pg_temp.cnt('daily_log_entries', format('location_id = %L', pg_temp.id('loc_a1'))), '>', 0::bigint, 'twin: turned back on, staff A1 reads the A1 log');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('daily_log_entries', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint, 'staff A2 reads nothing of A1');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.cnt('daily_log_entries', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint, 'staff B1 reads nothing of org A');
select pg_temp.act_as('anon');
select is(pg_temp.cnt('daily_log_entries'), -1::bigint, 'anon has no SELECT on daily_log_entries');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('daily_log_entries'), -1::bigint, 'service_role has no SELECT on daily_log_entries');
select is(pg_temp.cnt('daily_log_reads'), -1::bigint, 'nor on daily_log_reads');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try(format($q$insert into public.daily_log_entries (organization_id, location_id, business_date, author_person_id, category_id, body, client_submission_id) values (%L, %L, current_date, %L, %L, 'x', gen_random_uuid())$q$,
                             pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_orgadmin_a'), pg_temp.cat('org_a', 'general'))), '42501', 'no tenant inserts entries directly');
select is(pg_temp.affected(format('update public.daily_log_entries set body = %L where id = %L', 'changed', pg_temp.gid('e1'))), -1::bigint, 'no tenant updates entries');

-- append-only, for every role
select pg_temp.act_as('postgres');
select throws_ok(format('update public.daily_log_entries set body = %L where id = %L', 'changed', pg_temp.gid('e1')), '42501', null, 'the owner cannot update an entry (append-only)');
select throws_ok(format('delete from public.daily_log_entries where id = %L', pg_temp.gid('e1c')), '42501', null, 'the owner cannot delete an entry');
select throws_ok('truncate public.daily_log_entries cascade', '42501', null, 'the owner cannot truncate the log');

-- audit: the body is redacted
select is((select new_row ->> 'body' from public.audit_log where table_name = 'daily_log_entries' and row_id = pg_temp.gid('e1')::text and action = 'insert'),
  '[redacted]', 'the audit row of an entry has its body redacted');
select is((select count(*) from public.audit_log where table_name = 'daily_log_entries' and new_row::text like '%Wet floor%'), 0::bigint, 'the body text appears nowhere in the audit log');

-- ===========================================================================
-- Handoffs and handoff.posted
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_manager_a1');
insert into ids values ('h1', pg_temp.v(pg_temp.post('loc_a1', 'Pool heater is making noise, keep an eye on it', pg_temp.id('cs_h1'), true))::uuid);
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events where type = 'handoff.posted'), 1::bigint, 'a handoff emits one handoff.posted');
select is((select count(*) from public.outbox_events where type = 'handoff.posted' and entity_id = pg_temp.gid('e1')), 0::bigint, 'an ordinary entry emits nothing');
select is((select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k where e.type = 'handoff.posted'),
  'anchor_at,business_date,entry_id,location_id', 'payload keys: entry_id, location_id, business_date, anchor_at');
select is((select payload ->> 'entry_id' || '|' || (payload ->> 'location_id') || '|' || (payload ->> 'business_date') || '|' || entity_table || '|' || location_id::text
           from public.outbox_events where type = 'handoff.posted'),
  pg_temp.gid('h1')::text || '|' || pg_temp.id('loc_a1')::text || '|' || to_char((now() at time zone 'America/New_York')::date, 'YYYY-MM-DD') || '|daily_log_entries|' || pg_temp.id('loc_a1')::text,
  'the payload names the entry, the location and the local business date');
select is((select count(*) from public.outbox_events where type = 'handoff.posted' and payload::text like '%heater%'), 0::bigint, 'the payload carries no text of the entry');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.post('loc_a1', 'retry', pg_temp.id('cs_h1'), true)), pg_temp.gid('h1')::text, 'a retry of the handoff returns it');
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events where type = 'handoff.posted'), 1::bigint, 'and emits nothing more');

-- per-person limit: 6 handoffs per hour (below the location cap)
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(pg_temp.post('loc_a1', 'handoff ' || n, gen_random_uuid(), true)), '^[0-9a-f-]{36}$', 'staff A1 handoff ' || n || ' of 6 this hour') from generate_series(1, 6) n;
select is(pg_temp.v(pg_temp.post('loc_a1', 'handoff 7', gen_random_uuid(), true)), 'ERR PT429 slow down', 'the 7th handoff in an hour is refused (handoff_post 6/h)');
select matches(pg_temp.v(pg_temp.post('loc_a1', 'plain entry', gen_random_uuid(), false)), '^[0-9a-f-]{36}$', 'twin: an ordinary entry is still fine');
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events where type = 'handoff.posted'), 7::bigint, 'seven handoffs, seven events');

-- location cap: 20 per location per clock hour; over that the entry saves with events_capped
select is((select count(*) from generate_series(1, 14) n where public.consume_rate_limit('daily_log.handoff_posted', pg_temp.id('org_a')::text || ':' || pg_temp.id('loc_a1')::text, 20, 3600)), 14::bigint,
  'the A1 handoff counter is brought to 20');
select pg_temp.act_as('u_orgadmin_a');
insert into ids values ('hcap', pg_temp.v(pg_temp.post('loc_a1', 'over the cap', gen_random_uuid(), true))::uuid);
select pg_temp.act_as('postgres');
select is((select events_capped from public.daily_log_entries where id = pg_temp.gid('hcap')), true, 'the 21st handoff at A1 this hour saves with events_capped');
select is((select count(*) from public.outbox_events where type = 'handoff.posted'), 7::bigint, 'and emits no event');
select pg_temp.act_as('u_staff_a2');
select matches(pg_temp.v(pg_temp.post('loc_a2', 'A2 handoff', gen_random_uuid(), true)), '^[0-9a-f-]{36}$', 'twin: a handoff at A2 is not capped by A1');
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events where type = 'handoff.posted' and location_id = pg_temp.id('loc_a2')), 1::bigint, 'and emits its event');

-- ===========================================================================
-- mark_handoff_read
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
insert into ids values ('r1', pg_temp.v(format('public.mark_handoff_read(%L)', pg_temp.gid('h1')))::uuid);
select isnt(pg_temp.gid('r1'), null, 'staff A1 marks the manager''s handoff read');
select is(pg_temp.v(format('public.mark_handoff_read(%L)', pg_temp.gid('h1'))), pg_temp.gid('r1')::text, 'again: the same read, nothing new');
select is(pg_temp.cnt('daily_log_reads', format('entry_id = %L', pg_temp.gid('h1'))), 1::bigint, 'staff A1 sees their own read only');
select is(pg_temp.v(format('public.mark_handoff_read(%L)', pg_temp.gid('e1'))), 'ERR 22023 that entry is not a handoff', 'an ordinary entry cannot be marked read');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(format('public.mark_handoff_read(%L)', pg_temp.gid('h1'))), '^[0-9a-f-]{36}$', 'org admin A marks it read too');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('daily_log_reads', format('entry_id = %L', pg_temp.gid('h1'))), 1::bigint, 'staff A1 still sees only their own read');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('daily_log_reads', format('entry_id = %L', pg_temp.gid('h1'))), 2::bigint, 'a daily_log admin at A1 (the manager) sees every read of the handoff');
select pg_temp.act_as('postgres');
select is((select read_at = now() and person_id = pg_temp.id('p_staff_a1') from public.daily_log_reads where id = pg_temp.gid('r1')), true, 'read_at is the server time');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v(format('public.mark_handoff_read(%L)', pg_temp.gid('h1'))), 'ERR 42501 not allowed', 'staff A2 cannot mark an A1 handoff read');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.v(format('public.mark_handoff_read(%L)', pg_temp.gid('h1'))), 'ERR 42501 not allowed', 'staff B1 cannot either');
select is(pg_temp.v(format('public.mark_handoff_read(%L)', gen_random_uuid())), 'ERR 42501 not allowed', 'an unknown id gets the same answer');
select pg_temp.act_as('u_platform');
select is(pg_temp.v(format('public.mark_handoff_read(%L)', pg_temp.gid('h1'))), 'ERR 42501 not allowed', 'a platform admin without a person here has nobody to record');
select pg_temp.act_as('anon');
select is(pg_temp.v(format('public.mark_handoff_read(%L)', pg_temp.gid('h1'))), 'ERR 42501 permission denied for function mark_handoff_read', 'anon cannot call it');
select pg_temp.act_as('service_role');
select is(pg_temp.v(format('public.mark_handoff_read(%L)', pg_temp.gid('h1'))), 'ERR 42501 not signed in', 'the server key without a user cannot');
select pg_temp.act_as('postgres');
select throws_ok(format('update public.daily_log_reads set read_at = now() - interval %L where id = %L', '1 day', pg_temp.gid('r1')), '42501', null, 'the owner cannot change a read (append-only)');
select throws_ok(format('delete from public.daily_log_reads where id = %L', pg_temp.gid('r1')), '42501', null, 'nor delete one');

-- ===========================================================================
-- worker_handoff_recipients
-- ===========================================================================
-- staff A1: a shift at A1 starting in 3 hours (next shift); disabled A: one in 2 hours (not a member);
-- staff A2: one at A2 in 3 hours (other location); the manager (the author of h1) is excluded.
select pg_temp.mk_shift('loc_a1', pg_temp.id('p_staff_a1'), now() + interval '3 hours', now() + interval '7 hours');
select pg_temp.mk_shift('loc_a1', pg_temp.id('p_disabled_a'), now() + interval '2 hours', now() + interval '6 hours');
select pg_temp.mk_shift('loc_a2', pg_temp.id('p_staff_a2'), now() + interval '3 hours', now() + interval '7 hours');
select pg_temp.mk_shift('loc_a1', pg_temp.id('p_manager_a1'), now() + interval '1 hours', now() + interval '2 hours');
insert into ids select 'ev_h1', id from public.outbox_events where type = 'handoff.posted' and entity_id = pg_temp.gid('h1');
select pg_temp.act_as('service_role');
select is((select string_agg(p.first_name || ':' || r.reason, ', ' order by p.first_name) from public.worker_handoff_recipients(pg_temp.gid('ev_h1')) r
           join pg_temp.people_names p on p.id = r.person_id),
  'Lou:daily_log_admin, Olive:daily_log_admin, Sam:next_shift',
  'recipients: staff with a shift at A1 in the next 12 hours and the daily_log admins at A1, the author excluded');
select pg_temp.act_as('postgres');
select pg_temp.mk_shift('loc_a1', pg_temp.id('p_locadmin_a1'), now() + interval '4 hours', now() + interval '5 hours');
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_handoff_recipients(pg_temp.gid('ev_h1')) r where r.person_id = pg_temp.id('p_locadmin_a1')), 1::bigint,
  'one row per person (an admin who is also on the next shift)');
select is((select reason from public.worker_handoff_recipients(pg_temp.gid('ev_h1')) r where r.person_id = pg_temp.id('p_locadmin_a1')), 'next_shift', 'listed as next_shift');
select pg_temp.act_as('postgres');
select pg_temp.mk_shift('loc_a1', pg_temp.id('p_orgadmin_a'), now() + interval '13 hours', now() + interval '14 hours');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'daily_log', false);
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_handoff_recipients(pg_temp.gid('ev_h1'))), 0::bigint, 'with daily_log turned off at A1 nobody is told');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1') and module_key = 'daily_log';
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_handoff_recipients((select id from public.outbox_events where type = 'task.created' limit 1))), 0::bigint, 'another event type: nobody');
select is((select count(*) from public.worker_handoff_recipients(gen_random_uuid())), 0::bigint, 'an unknown event: nobody');
select pg_temp.act_as_service('u_orgadmin_a');
select is(pg_temp.try(format('select * from public.worker_handoff_recipients(%L)', pg_temp.gid('ev_h1'))), '42501', 'service_role carrying a user JWT is refused');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try(format('select * from public.worker_handoff_recipients(%L)', pg_temp.gid('ev_h1'))), '42501', 'a signed-in user cannot call the worker function');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
