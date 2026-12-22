-- Staffing areas on shift templates (20261226000200): a template line may name the space it covers, through
-- set_shift_template_item_space only, and apply_shift_template copies it onto the shifts it makes. Allowed: a
-- staff_schedule editor of the template's location sets, changes and clears an active space of that location.
-- Refused: another location's or organization's space and an archived one (22023, DETAIL shift_space), staff without
-- edit, org B on org A's line, an unknown line and anon (42501). Applying: a line's active space goes onto its shift; a
-- space archived since then, and a line with no space, give a shift for the whole location.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(21);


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

create function pg_temp.fd(p_sql text) returns text language plpgsql as $$
declare v_detail text;
begin
  execute p_sql;
  return 'ok';
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail;
  return sqlstate || coalesce(' [' || nullif(v_detail, '') || ']', '');
end $$;
grant execute on function pg_temp.fd(text) to public;

create function pg_temp.item_space(p_item text) returns text language sql stable security definer set search_path = '' as $$
  select coalesce(i.space_id::text, 'null') from public.shift_template_items i where i.id = pg_temp.id(p_item) $$;
grant execute on function pg_temp.item_space(text) to public;

-- A position and a week template at A1 with three lines, one at B1; a draft week in 2030 at A1; a room at A1 to archive.
insert into public.positions (id, organization_id, location_id, name)
select pg_temp.id('pos_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'Position ' || v.k
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.shift_templates (id, organization_id, location_id, name)
select pg_temp.id('tpl_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'Template ' || v.k
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.shift_template_items (id, organization_id, location_id, template_id, position_id, day_offset, start_time,
                                         duration_minutes)
values
  (pg_temp.id('item_a1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('tpl_a'), pg_temp.id('pos_a'), 0, '09:00', 240),
  (pg_temp.id('item_a2'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('tpl_a'), pg_temp.id('pos_a'), 1, '09:00', 240),
  (pg_temp.id('item_a3'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('tpl_a'), pg_temp.id('pos_a'), 2, '09:00', 240),
  (pg_temp.id('item_b1'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('tpl_b'), pg_temp.id('pos_b'), 0, '09:00', 240);
insert into public.schedules (id, organization_id, location_id, week_start)
values (pg_temp.id('sched_a'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), date '2030-01-07');
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('space_a1_room'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'A1 Party Room'
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'pool';
insert into public.spaces (id, organization_id, location_id, space_kind_id, name, archived_at)
select pg_temp.id('space_a1_old'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'A1 Old Room', now()
from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'pool';

-- Schema
select has_column('public', 'shift_template_items', 'space_id', 'shift_template_items.space_id exists');
select is((select pg_get_constraintdef(c.oid) from pg_constraint c where c.conname = 'shift_template_items_space_fkey'),
  'FOREIGN KEY (space_id, organization_id, location_id) REFERENCES spaces(id, organization_id, location_id)',
  'the space of a template line is tied to the template''s own organization and location');
select ok(not has_function_privilege('anon', 'public.set_shift_template_item_space(uuid, uuid)', 'execute'),
  'anon cannot call set_shift_template_item_space');

-- Allowed: the A1 manager (staff_schedule edit at A1)
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd($$select public.set_shift_template_item_space(pg_temp.id('item_a1'), pg_temp.id('space_a1'))$$), 'ok',
  'a scheduler gives a template line a space of its location');
select is(pg_temp.item_space('item_a1'), pg_temp.id('space_a1')::text, 'the line now names that space');
select is(pg_temp.fd($$select public.set_shift_template_item_space(pg_temp.id('item_a2'), pg_temp.id('space_a1_room'))$$), 'ok',
  'a second line gets another space');

-- Refused: wrong place, archived
select is(pg_temp.fd($$select public.set_shift_template_item_space(pg_temp.id('item_a1'), pg_temp.id('space_a2'))$$),
  '22023 [shift_space]', 'a space of another location is refused');
select is(pg_temp.fd($$select public.set_shift_template_item_space(pg_temp.id('item_a1'), pg_temp.id('space_b1'))$$),
  '22023 [shift_space]', 'a space of another organization is refused');
select is(pg_temp.fd($$select public.set_shift_template_item_space(pg_temp.id('item_a1'), pg_temp.id('space_a1_old'))$$),
  '22023 [shift_space]', 'an archived space is refused');
select is(pg_temp.item_space('item_a1'), pg_temp.id('space_a1')::text, 'the refusals changed nothing');

-- Refused: who
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd($$select public.set_shift_template_item_space(pg_temp.id('item_a1'), null)$$), '42501',
  'staff without staff_schedule edit cannot change it');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.fd($$select public.set_shift_template_item_space(pg_temp.id('item_a1'), null)$$), '42501',
  'org B cannot change org A''s line (the same refusal as an unknown one)');
select is(pg_temp.fd($$select public.set_shift_template_item_space(gen_random_uuid(), null)$$), '42501',
  'an unknown line is refused');
select is(pg_temp.fd($$select public.set_shift_template_item_space(pg_temp.id('item_b1'), pg_temp.id('space_b1'))$$), 'ok',
  'the twin: org B sets a space on its own line');
select pg_temp.act_as('anon');
select is(pg_temp.fd($$select public.set_shift_template_item_space(pg_temp.id('item_a1'), null)$$), '42501', 'anon is refused');

-- Applying: the room is archived after it was picked
select pg_temp.act_as('postgres');
update public.spaces set archived_at = now() where id = pg_temp.id('space_a1_room');
select pg_temp.act_as('u_manager_a1');
create temp table stamp as
  select * from public.apply_shift_template(pg_temp.id('sched_a'), pg_temp.id('tpl_a'), 0);
select pg_temp.act_as('postgres');
select is((select count(*) from stamp where shift_id is not null), 3::bigint, 'applying the template makes three shifts');
select is((select s.space_id from public.shifts s join stamp t on t.shift_id = s.id where t.item_id = pg_temp.id('item_a1')),
  pg_temp.id('space_a1'), 'the shift of a line with an active space names that space');
select is((select count(*) from public.shifts s join stamp t on t.shift_id = s.id
           where t.item_id = pg_temp.id('item_a2') and s.space_id is null), 1::bigint,
  'a space archived since it was picked gives a shift for the whole location');
select is((select count(*) from public.shifts s join stamp t on t.shift_id = s.id
           where t.item_id = pg_temp.id('item_a3') and s.space_id is null), 1::bigint,
  'a line with no space gives a shift for the whole location');

-- Clearing
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd($$select public.set_shift_template_item_space(pg_temp.id('item_a1'), null)$$), 'ok',
  'a scheduler clears the space of a line');
select is(pg_temp.item_space('item_a1'), 'null', 'the line names no space again');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
