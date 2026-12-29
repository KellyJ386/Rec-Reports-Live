-- Tasks for whoever is on shift (20261227000700): who gets one, what waits, when the sweep gives it out, that a person's choice
-- ends the automatic part, and a booking's task following the booking.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(85);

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

-- ---------------------------------------------------------------------------
-- People, areas and shifts of this file, all at A1. Titles: Sam (staff_a1) is a Lifeguard; Kim is another staff member without the title.
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values (pg_temp.id('u_kim'), 'kim@test.invalid');
insert into public.people (id, organization_id, first_name, last_name) values (pg_temp.id('p_kim'), pg_temp.id('org_a'), 'Kim', 'Second');
insert into public.accounts (id, organization_id, person_id, user_id) values (pg_temp.id('acct_kim'), pg_temp.id('org_a'), pg_temp.id('p_kim'), pg_temp.id('u_kim'));
insert into public.role_assignments (organization_id, person_id, role_id, location_id) values (pg_temp.id('org_a'), pg_temp.id('p_kim'), pg_temp.sys_role('staff'), pg_temp.id('loc_a1'));
insert into public.positions (id, organization_id, location_id, name) values (pg_temp.id('pos'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Guard');
-- on: put someone on shift from p_from to p_to hours from now, on the published schedule of the week it starts in. off: take every shift away.
create function pg_temp.on(p_who text, p_from numeric default -1, p_to numeric default 2, p_space text default null) returns void language plpgsql as $$
declare v_start timestamptz := now() + make_interval(secs => p_from * 3600); v_week date := (v_start at time zone 'America/New_York')::date;
begin
  v_week := v_week - (extract(isodow from v_week)::int - 1);
  insert into public.schedules (id, organization_id, location_id, week_start, status, published_at)
  values (pg_temp.id('sched' || v_week), pg_temp.id('org_a'), pg_temp.id('loc_a1'), v_week, 'published', now()) on conflict (id) do nothing;
  insert into public.shifts (organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id, space_id)
  values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('sched' || v_week), pg_temp.id('pos'), v_start,
          now() + make_interval(secs => p_to * 3600), pg_temp.id('p_' || p_who), pg_temp.id(p_space));
end $$;
create function pg_temp.off() returns void language sql as $$ delete from public.shifts $$;
-- who: who the picker answers.
create function pg_temp.name(p uuid) returns text language sql as $$
  select coalesce((select k from (values ('staff_a1'), ('kim'), ('manager_a1'), ('locadmin_a1'), ('staff_a2'), ('disabled_a'), ('unassigned_a')) v (k) where pg_temp.id('p_' || k) = p), 'nobody') $$;
create function pg_temp.who(p_title text default null, p_space text default null, p_for numeric default 0) returns text language sql as $$
  select pg_temp.name(private.person_for_on_shift_task(pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id(p_space), pg_temp.id(p_title), now() + make_interval(secs => p_for * 3600))) $$;

-- ---------------------------------------------------------------------------
-- Who it picks
-- ---------------------------------------------------------------------------
select is(pg_temp.who(), 'nobody', 'nobody on shift: nobody');
select pg_temp.on('kim', -1, 1);
select is(pg_temp.who(), 'kim', 'the one on shift');
select is(pg_temp.who('jt_a'), 'nobody', 'not without the job title it asks for');
select is(pg_temp.who(null, null, 1), 'kim', 'a shift that ends when the work is due reaches it');
select is(pg_temp.who(null, null, 4.5), 'kim', 'work due soon after the last shift is the closing crew''s');
select is(pg_temp.who(null, null, 5.5), 'nobody', 'more than 4 hours after is not');
select pg_temp.on('staff_a1', 0.5, 2);
select is(pg_temp.who(null, null, 4.5), 'nobody', 'a later shift comes first: it waits for that one');
select is(pg_temp.who('jt_a', null, 4.5), 'nobody', 'also with the job title');
delete from public.shifts where assigned_person_id = pg_temp.id('p_staff_a1');
select is(pg_temp.who(null, null, -30), 'kim', 'a time already past counts as now');
select pg_temp.on('staff_a1', -1, 3);
select is(pg_temp.who(), 'staff_a1', 'equal work: the shift that ends last');
select is(pg_temp.who('jt_a'), 'staff_a1', 'the one with the job title');
insert into public.tasks (id, organization_id, location_id, title, assigned_person_id) values (pg_temp.id('busy'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Busy', pg_temp.id('p_staff_a1'));
select is(pg_temp.who(), 'kim', 'the one with fewer unfinished tasks');
update public.tasks set status = 'cancelled', cancelled_at = now() where id = pg_temp.id('busy');
select is(pg_temp.who(), 'staff_a1', 'a cancelled one does not count');
select pg_temp.off();
select pg_temp.on('staff_a1', -1, 3), pg_temp.on('kim', -1, 1, 'space_a1');
select is(pg_temp.who(null, 'space_a1'), 'kim', 'the one working in that area comes first');
select is(pg_temp.who(null, 'space_a1_lane'), 'kim', 'or in the area it is part of');
select pg_temp.off();
select pg_temp.on('disabled_a'), pg_temp.on('unassigned_a'), pg_temp.on('staff_a2');
select is(pg_temp.who(), 'nobody', 'not a disabled login, someone without a role here, or a role only at another location');
select pg_temp.off();
select pg_temp.on('kim', 0.5, 3);
select is(pg_temp.who(null, null, 1), 'nobody', 'not before the shift has begun');
select pg_temp.off();
select pg_temp.on('kim');
update public.schedules set status = 'draft', published_at = null;
select is(pg_temp.who(), 'nobody', 'not from an unpublished schedule');
update public.schedules set status = 'published', published_at = now();
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values (pg_temp.id('org_a'), pg_temp.id('p_kim'), null, 'tasks', 'view');
select is(pg_temp.who(), 'nobody', 'not someone who may only look at tasks');
delete from public.user_permissions where person_id = pg_temp.id('p_kim');
select is(pg_temp.who(), 'kim', 'and again with it back');
select is(private.person_for_on_shift_task(pg_temp.id('org_b'), pg_temp.id('loc_b1'), null, null, now()), null, 'another organization has nobody on shift');
select pg_temp.off();

-- ---------------------------------------------------------------------------
-- Templates
-- ---------------------------------------------------------------------------
select is(pg_temp.try($$insert into public.task_templates (id, organization_id, title, assign_to, assign_job_title_id) values (pg_temp.id('tt_guard'), pg_temp.id('org_a'), 'Fix it', 'on_shift', pg_temp.id('jt_a'))$$), 'ok', 'whoever is on shift, with a job title');
select is(pg_temp.try($$insert into public.task_templates (id, organization_id, title, assign_to) values (pg_temp.id('tt_any'), pg_temp.id('org_a'), 'Look at it', 'on_shift')$$), 'ok', 'or without');
select is(pg_temp.try($$insert into public.task_templates (organization_id, title, assign_to) values (pg_temp.id('org_a'), 'x', 'job_title')$$), '23514', 'people with a job title still need the title');
select is(pg_temp.try($$insert into public.task_templates (organization_id, title, assign_to, assign_job_title_id) values (pg_temp.id('org_a'), 'x', 'none', pg_temp.id('jt_a'))$$), '23514', 'nobody still takes none');

-- ---------------------------------------------------------------------------
-- A failed check (the roadmap's demo): the task it makes
-- ---------------------------------------------------------------------------
insert into public.workflow_rules (id, organization_id, name, event_type, enabled, task_template_id) values
  (pg_temp.id('rule_any'), pg_temp.id('org_a'), 'Any', 'checklist.item_failed', true, pg_temp.id('tt_any')),
  (pg_temp.id('rule_guard'), pg_temp.id('org_a'), 'Guard', 'checklist.item_failed', true, pg_temp.id('tt_guard'));
update public.workflow_rules set enabled = true;  -- a new one is always off
create function pg_temp.fail(p_k text) returns void language sql as $$
  insert into public.outbox_events (id, organization_id, location_id, type, entity_table, entity_id, correlation_id, payload)
  values (pg_temp.id(p_k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist.item_failed', 'checklist_runs', gen_random_uuid(), gen_random_uuid(), '{}') $$;
create function pg_temp.task(p_k text) returns text language sql security definer as $$
  select pg_temp.name(t.assigned_person_id) || '/' || coalesce(t.on_shift_state, '-') || '/' || t.status || '/' || (t.assigned_job_title_id is not null)
  from public.tasks t where t.id = (select id from ids where k = p_k) $$;
grant execute on function pg_temp.task(text), pg_temp.name(uuid) to public;
select pg_temp.fail('e1'), pg_temp.fail('e2'), pg_temp.on('kim', -1, 3);
select pg_temp.act_as('service_role');
select is(pg_temp.keep('t1', $$public.create_task_from_event(pg_temp.id('e1'), pg_temp.id('rule_any'))$$), 'id', 'a check fails while Kim is on shift');
select is(pg_temp.task('t1'), 'kim/given/open/false', 'the task is Kim''s');
select is(pg_temp.v($$public.create_task_from_event(pg_temp.id('e1'), pg_temp.id('rule_any')) = pg_temp.g('t1')$$), 'true', 'run again: the same task');
select results_eq($$select public.task_recipient_person_ids(pg_temp.g('t1'))$$, $$values (pg_temp.id('p_kim'))$$, 'and Kim is told');
select is(pg_temp.keep('t2', $$public.create_task_from_event(pg_temp.id('e2'), pg_temp.id('rule_guard'))$$), 'id', 'one for a lifeguard, with no lifeguard on shift');
select is(pg_temp.task('t2'), 'nobody/waiting/open/true', 'waits');
select is((select count(*) from public.task_recipient_person_ids(pg_temp.g('t2'))), 0::bigint, 'and tells nobody yet, not every lifeguard');
select is(public.give_on_shift_tasks(), 0, 'the sweep has nobody for it');
select pg_temp.act_as('postgres');
select pg_temp.on('staff_a1', -0.1, 4);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.give_on_shift_tasks()$$), 'ERR 42501 permission denied for function give_on_shift_tasks', 'a person cannot run the sweep');
select is(pg_temp.v($$(select on_shift_state from public.tasks where id = pg_temp.g('t2'))$$), 'waiting', 'an admin sees that it waits');
select is(pg_temp.affected($$update public.tasks set on_shift_state = null, on_shift_for = null$$), -1::bigint, 'and cannot write to it directly');
select pg_temp.act_as_service('u_orgadmin_a');
select is(pg_temp.try($$select public.give_on_shift_tasks()$$), '42501', 'nor with a person''s sign-in on the server key');
select pg_temp.act_as('service_role');
select is(pg_temp.try($$select public.give_on_shift_tasks(0)$$), '22023', 'the limit is checked');
select is(public.give_on_shift_tasks(), 1, 'a lifeguard comes on shift: given');
select is(public.give_on_shift_tasks(), 0, 'once');
select is(pg_temp.task('t2'), 'staff_a1/given/open/true', 'to them');
select results_eq($$select public.task_recipient_person_ids(pg_temp.g('t2'))$$, $$values (pg_temp.id('p_staff_a1'))$$, 'they are told');
select pg_temp.act_as('postgres');
select is((select count(*) || '/' || count(e.actor_person_id) from public.task_events e where e.task_id = pg_temp.g('t2') and e.kind = 'assigned'), '1/0', 'one line in the history, by the system');
select is((select count(*) from public.outbox_events e where e.type = 'task.assigned' and e.entity_id = pg_temp.g('t2')), 1::bigint, 'and one event');

-- ---------------------------------------------------------------------------
-- A person's choice ends the automatic part
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_kim');
select is(pg_temp.v($$public.start_task(pg_temp.g('t1'))$$), '', 'Kim starts it');
select is(pg_temp.task('t1'), 'kim/-/in_progress/false', 'an ordinary task from now on');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.assign_task(pg_temp.g('t2'), null, null)$$), '', 'the manager takes the lifeguard task off Sam');
select is(pg_temp.task('t2'), 'nobody/-/open/false', 'it does not go back to waiting');
select pg_temp.act_as('service_role');
select is(public.give_on_shift_tasks(), 0, 'and the sweep leaves it');

-- "nobody" on a waiting one, and the same person on a given one, are choices too
select pg_temp.act_as('postgres');
select pg_temp.off(), pg_temp.fail('e6'), pg_temp.fail('e7');
select pg_temp.act_as('service_role');
select is(pg_temp.keep('t6', $$public.create_task_from_event(pg_temp.id('e6'), pg_temp.id('rule_any'))$$), 'id', 'one with nobody on shift');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.assign_task(pg_temp.g('t6'), null, null)$$), '', 'the manager sets it to nobody');
select is(pg_temp.task('t6'), 'nobody/-/open/false', 'it stops waiting');
select is(pg_temp.v($$public.assign_task(pg_temp.g('t6'), null, null)$$), 'ERR 22023 nothing to change', 'a second time there is nothing to change');
select pg_temp.act_as('postgres');
select pg_temp.on('kim');
select pg_temp.act_as('service_role');
select is(pg_temp.keep('t7', $$public.create_task_from_event(pg_temp.id('e7'), pg_temp.id('rule_any'))$$), 'id', 'one that Kim is given');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.assign_task(pg_temp.g('t7'), pg_temp.id('p_kim'), null)$$), '', 'the manager says Kim');
select is(pg_temp.task('t7'), 'kim/-/open/false', 'and that is the manager''s choice now');

-- a waiting one taken by hand, one cancelled, and one nobody was there for
select pg_temp.act_as('postgres');
select pg_temp.off(), pg_temp.fail('e3'), pg_temp.fail('e4'), pg_temp.fail('e5');
select pg_temp.act_as('service_role');
select is(pg_temp.keep('t3', $$public.create_task_from_event(pg_temp.id('e3'), pg_temp.id('rule_any'))$$)
  || pg_temp.keep('t4', $$public.create_task_from_event(pg_temp.id('e4'), pg_temp.id('rule_any'))$$)
  || pg_temp.keep('t5', $$public.create_task_from_event(pg_temp.id('e5'), pg_temp.id('rule_guard'))$$), 'ididid', 'three with nobody on shift');
select pg_temp.act_as('u_kim');
select is(pg_temp.v($$public.start_task(pg_temp.g('t3'))$$), '', 'Kim, not on shift, may still take one');
select is(pg_temp.task('t3'), 'kim/-/in_progress/false', 'it is Kim''s');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.cancel_task(pg_temp.g('t4'), 'not needed')$$), '', 'the manager cancels one');
select is(pg_temp.task('t4'), 'nobody/-/cancelled/false', 'it no longer waits');
select pg_temp.act_as('postgres');
update public.tasks set on_shift_for = now() - interval '8 days' where id = pg_temp.g('t5');
select pg_temp.on('staff_a1');
select pg_temp.act_as('service_role');
select is(public.give_on_shift_tasks(), 0, 'after a week the sweep stops looking');
select is(pg_temp.task('t5'), 'nobody/-/open/true', 'and it is an ordinary task for that job title');
select results_eq($$select public.task_recipient_person_ids(pg_temp.g('t5'))$$, $$values (pg_temp.id('p_staff_a1'))$$, 'whose holders are told');
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events e where e.type = 'task.assigned' and e.entity_id = pg_temp.g('t5')), 1::bigint, 'by an event');

-- ---------------------------------------------------------------------------
-- A booking's task is for the time it is due
-- ---------------------------------------------------------------------------
select pg_temp.act_as('postgres');
select pg_temp.off(), pg_temp.on('kim', -1, 2);
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('gym'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), k.id, 'Gym' from public.space_kinds k where k.organization_id = pg_temp.id('org_a') and k.key = 'gym';
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.keep('bt', $$public.save_booking_task_template(pg_temp.id('loc_a1'), 'game', pg_temp.id('tt_any'), 'before_start', 60)$$), 'id', 'games get a task an hour before');
create function pg_temp.at_h(p numeric) returns timestamptz language sql stable as $$ select date_trunc('hour', now()) + make_interval(secs => p * 3600) $$;
grant execute on function pg_temp.at_h(numeric) to public;
select is(pg_temp.keep('b', $$public.create_booking(pg_temp.id('loc_a1'), pg_temp.id('gym'), 'Game', 'game', pg_temp.at_h(72), pg_temp.at_h(74), gen_random_uuid())$$), 'id', 'a game in three days');
select pg_temp.act_as('postgres');
create function pg_temp.ev_of(p_type text) returns uuid language sql stable security definer set search_path = '' as $$
  select e.id from public.outbox_events e where e.type = p_type order by e.created_at desc, e.id limit 1 $$;
grant execute on function pg_temp.ev_of(text) to public;
select pg_temp.act_as('service_role');
select is(public.create_booking_tasks(pg_temp.ev_of('booking.confirmed')), 1, 'its task');
select pg_temp.act_as('postgres');
insert into ids select 'tb', t.id from public.tasks t where t.source_event_id = pg_temp.ev_of('booking.confirmed');
select is(pg_temp.task('tb'), 'nobody/waiting/open/false', 'waits: Kim''s shift today is not the one it falls in');
select is((select on_shift_for = due_at and due_at = pg_temp.at_h(71) from public.tasks where id = pg_temp.g('tb')), true, 'for the time it is due');
select pg_temp.act_as('service_role');
select is(public.give_on_shift_tasks(), 0, 'the sweep keeps it for later');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.update_booking(pg_temp.g('b'), pg_temp.id('gym'), 'Game', pg_temp.at_h(2), pg_temp.at_h(4), 0, 0, null, null)$$), '', 'the game moves to today');
select pg_temp.act_as('service_role');
select is(public.move_booking_tasks(pg_temp.ev_of('booking.rescheduled')), 1, 'its task moves');
select is(public.give_on_shift_tasks(), 1, 'and now falls in Kim''s shift');
select is(pg_temp.task('tb'), 'kim/given/open/false', 'Kim has it');
select pg_temp.act_as('postgres');
create function pg_temp.moved(p_from numeric) returns uuid language plpgsql as $$
declare v uuid;
begin
  update public.bookings set start_at = pg_temp.at_h(p_from), end_at = pg_temp.at_h(p_from + 2) where id = pg_temp.g('b');
  insert into public.outbox_events (organization_id, location_id, type, entity_table, entity_id, correlation_id, payload)
  values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'booking.rescheduled', 'bookings', pg_temp.g('b'), gen_random_uuid(), '{}') returning id into v;
  return v;
end $$;
insert into ids values ('m1', pg_temp.moved(2.5)), ('m2', null);
select pg_temp.act_as('service_role');
select is(public.move_booking_tasks(pg_temp.g('m1')), 1, 'half an hour later');
select is(pg_temp.task('tb'), 'kim/given/open/false', 'Kim keeps it: the shift still reaches it');
select pg_temp.act_as('postgres');
update ids set id = pg_temp.moved(96) where k = 'm2';
select pg_temp.act_as('service_role');
select is(public.move_booking_tasks(pg_temp.g('m2')), 1, 'then four days away');
select is(pg_temp.task('tb'), 'nobody/waiting/open/false', 'it waits for whoever is on shift then');

select pg_temp.act_as('postgres');
update public.tasks set on_shift_state = 'given', assigned_person_id = pg_temp.id('p_kim') where id = pg_temp.g('tb');
select pg_temp.act_as('u_kim');
select is(pg_temp.v($$public.add_task_comment(pg_temp.g('tb'), 'Half done')$$) !~ '^ERR', true, 'Kim writes on it');
select pg_temp.act_as('postgres');
update ids set id = pg_temp.moved(120) where k = 'm2';
select pg_temp.act_as('service_role');
select is(public.move_booking_tasks(pg_temp.g('m2')), 1, 'the game moves again');
select is(pg_temp.task('tb'), 'kim/given/open/false', 'and Kim keeps it');

-- ---------------------------------------------------------------------------
-- A limit is shared fairly between organizations
-- ---------------------------------------------------------------------------
select pg_temp.act_as('postgres');
select pg_temp.off(), pg_temp.on('kim');
delete from public.tasks;
insert into public.positions (id, organization_id, location_id, name) values (pg_temp.id('pos_b'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), 'Guard');
insert into public.schedules (id, organization_id, location_id, week_start, status, published_at)
select pg_temp.id('sched_b'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), d - (extract(isodow from d)::int - 1), 'published', now()
from (select ((now() - interval '1 hour') at time zone 'America/Denver')::date d) x;
insert into public.shifts (organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id)
values (pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('sched_b'), pg_temp.id('pos_b'), now() - interval '1 hour', now() + interval '2 hours', pg_temp.id('p_staff_b1'));
insert into public.tasks (organization_id, location_id, title, on_shift_for, on_shift_state)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'A' || i, now() - make_interval(hours => i), 'waiting' from generate_series(1, 5) i;
insert into public.tasks (organization_id, location_id, title, on_shift_for, on_shift_state) values (pg_temp.id('org_b'), pg_temp.id('loc_b1'), 'B', now(), 'waiting');
select pg_temp.act_as('service_role');
select is(public.give_on_shift_tasks(2), 2, 'two at most');
select pg_temp.act_as('postgres');
select is((select string_agg(title, ' ' order by title) from public.tasks where on_shift_state = 'given'), 'A5 B', 'the oldest of each organization');
select is((select assigned_person_id from public.tasks where title = 'B'), pg_temp.id('p_staff_b1'), 'each to its own people');

select * from finish();
rollback;
