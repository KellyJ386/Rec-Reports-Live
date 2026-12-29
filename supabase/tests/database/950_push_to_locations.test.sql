-- Phase 13 (20261227000300): push a form or checklist, or a workflow rule, to other locations. The preview writes nothing and
-- says what the push then does; a second push changes nothing; only an admin at the source and at every target may push; no
-- other organization is reached; a draft someone is working on is never overwritten.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(60);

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
-- pf: the lines of push_form as "location:outcome:before>after:assets:schedule:no-space names". p_apply pushes with the stamps of a
-- preview read just before; p_kept uses those keep_f read earlier, so a test can change something in between. pr, keep_r: the same for rules.
create temp table kept (k text primary key, j jsonb);
grant all on kept to public;
create function pg_temp.pf(p_form text, p_locs text[], p_apply boolean default false, p_kept boolean default false,
                           p_publish boolean default false, p_schedule boolean default false) returns text language plpgsql as $$
declare
  v_ids uuid[] := (select array_agg(pg_temp.id(x)) from unnest(p_locs) x);
  v_expect jsonb;
begin
  if p_kept then
    v_expect := (select j from kept where k = 'form');
  elsif p_apply then
    begin
      select jsonb_object_agg(location_id, stamp) into v_expect from public.push_form(pg_temp.id(p_form), v_ids, false, null, p_publish, p_schedule);
    exception when others then v_expect := null; end;
  end if;
  return pg_temp.v(format($q$(select string_agg(location_name || ':' || outcome || ':' || fields_before || '>' || fields_after || ':'
                              || assets_dropped || ':' || schedule_added || ':' || array_to_string(schedule_no_space, '+'), ' ' order by location_name)
                       from public.push_form(%L, %L, %L, %L, %L, %L))$q$, pg_temp.id(p_form), v_ids, p_apply, v_expect, p_publish, p_schedule));
end $$;
create function pg_temp.keep_f(p_form text, p_locs text[], p_publish boolean default false, p_schedule boolean default false) returns void language sql as $$
  insert into kept select 'form', jsonb_object_agg(location_id, stamp)
  from public.push_form(pg_temp.id(p_form), (select array_agg(pg_temp.id(x)) from unnest(p_locs) x), false, null, p_publish, p_schedule)
  on conflict (k) do update set j = excluded.j $$;
create function pg_temp.pr(p_rule text, p_locs text[], p_apply boolean default false, p_kept boolean default false) returns text language plpgsql as $$
declare
  v_ids uuid[] := (select array_agg(pg_temp.id(x)) from unnest(p_locs) x);
  v_expect jsonb;
begin
  if p_kept then
    v_expect := (select j from kept where k = 'rule');
  elsif p_apply then
    select jsonb_object_agg(location_id, stamp) into v_expect from public.push_workflow_rule(pg_temp.id(p_rule), v_ids, false);
  end if;
  return pg_temp.v(format($q$(select string_agg(location_name || ':' || outcome || ':' || rule_enabled || ':' || new_task_template, ' ' order by location_name)
                       from public.push_workflow_rule(%L, %L, %L, %L))$q$, pg_temp.id(p_rule), v_ids, p_apply, v_expect));
end $$;
create function pg_temp.keep_r(p_rule text, p_locs text[]) returns void language sql as $$
  insert into kept select 'rule', jsonb_object_agg(location_id, stamp)
  from public.push_workflow_rule(pg_temp.id(p_rule), (select array_agg(pg_temp.id(x)) from unnest(p_locs) x), false)
  on conflict (k) do update set j = excluded.j $$;
grant execute on function pg_temp.pf(text, text[], boolean, boolean, boolean, boolean), pg_temp.pr(text, text[], boolean, boolean),
  pg_temp.keep_f(text, text[], boolean, boolean), pg_temp.keep_r(text, text[]) to public;

-- A third location in A (so a push can go to two), an archived one, and "Main Pool" by the same name at A1 and A2 only.
insert into public.locations (id, organization_id, name, code, timezone, archived_at) values
  (pg_temp.id('loc_a3'), pg_temp.id('org_a'), 'A3 Fields', 'A3', 'America/New_York', null),
  (pg_temp.id('loc_a4'), pg_temp.id('org_a'), 'A4 Closed', 'A4', 'America/New_York', now());
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id('sp_' || v.loc), pg_temp.id('org_a'), pg_temp.id(v.loc), k.id, 'Main Pool'
from (values ('loc_a1'), ('loc_a2')) v (loc) join public.space_kinds k on k.organization_id = pg_temp.id('org_a') and k.key = 'pool';
insert into public.assets (id, organization_id, location_id, category_id, name)
select pg_temp.id('asset_' || v.loc), pg_temp.id('org_a'), pg_temp.id(v.loc),
       (select c.id from public.asset_categories c where c.organization_id = pg_temp.id('org_a') order by c.id limit 1), 'Pump'
from (values ('loc_a1'), ('loc_a2')) v (loc);

-- The checklist at A1: two published fields, one linked to A1's pump, and two schedule entries (the pool, the whole building).
insert into public.form_templates (id, organization_id, location_id, kind, name) values
  (pg_temp.id('f_open'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Opening'),
  (pg_temp.id('f_draft'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Never published'),
  (pg_temp.id('f_all'), pg_temp.id('org_a'), null, 'checklist', 'Everywhere'),
  (pg_temp.id('f_inc'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incident', 'Extra questions'),
  (pg_temp.id('f_b'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), 'checklist', 'Opening');
insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at)
select pg_temp.id(v.id), pg_temp.id(v.org), pg_temp.id(v.f), 1, v.fields, v.st, case when v.st = 'published' then now() end
from (values
  ('v_open', 'org_a', 'f_open', format('[{"key":"pump","label":"Pump runs","type":"pass_fail","fail_creates_work_order":true,"asset_id":"%s"},{"key":"deck","label":"Deck clear","type":"pass_fail"}]', pg_temp.id('asset_loc_a1'))::jsonb, 'published'),
  ('v_draft', 'org_a', 'f_draft', '[{"key":"x","label":"X","type":"text"}]'::jsonb, 'draft'),
  ('v_all', 'org_a', 'f_all', '[{"key":"x","label":"X","type":"text"}]'::jsonb, 'published'),
  ('v_inc', 'org_a', 'f_inc', '[{"key":"x","label":"X","type":"text"}]'::jsonb, 'published'),
  ('v_b', 'org_b', 'f_b', '[{"key":"x","label":"X","type":"text"}]'::jsonb, 'published')) v (id, org, f, fields, st);
insert into public.checklist_assignments (organization_id, location_id, template_id, space_id, days_of_week, due_time, window_minutes)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('f_open'), pg_temp.id('sp_loc_a1'), '{1,2,3}', time '06:00', 60),
       (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('f_open'), null, '{6,7}', time '08:00', 90);
-- Rules at A1: one to copy with its own template, one on a shared template, one for a person, one about a single record.
insert into public.task_templates (id, organization_id, location_id, title, instructions, assign_to, assign_person_id) values
  (pg_temp.id('t_own'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Set out cones', 'By the door', 'on_shift', null),
  (pg_temp.id('t_all'), pg_temp.id('org_a'), null, 'Shared task', null, 'none', null),
  (pg_temp.id('t_person'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'For Sam', null, 'person', pg_temp.id('p_staff_a1'));
insert into public.workflow_rules (id, organization_id, location_id, name, event_type, condition, task_template_id)
select pg_temp.id(v.id), pg_temp.id('org_a'), case when v.id <> 'r_everywhere' then pg_temp.id('loc_a1') end, v.nm, 'booking.confirmed', v.c, pg_temp.id(v.t)
from (values ('r_own', 'Cones', '{"all":[{"field":"kind","op":"eq","value":"practice"}]}'::jsonb, 't_own'), ('r_all', 'Shared', '{}'::jsonb, 't_all'),
             ('r_person', 'Sam only', '{}'::jsonb, 't_person'), ('r_everywhere', 'Everywhere', '{}'::jsonb, 't_all'),
             ('r_record', 'One space', format('{"all":[{"field":"space_id","op":"eq","value":"%s"}]}', pg_temp.id('sp_loc_a1'))::jsonb, 't_all'))
     v (id, nm, c, t);
update public.workflow_rules set enabled = true where id = pg_temp.id('r_own');

-- ---------------------------------------------------------------------------
-- A form: the preview
-- ---------------------------------------------------------------------------
create temp table before_push as select (select count(*) from public.form_templates) f, (select count(*) from public.form_template_versions) v,
  (select count(*) from public.checklist_assignments) a;
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_open', array['loc_a2', 'loc_a3']), 'A2 Centre:new:0>2:1:0: A3 Fields:new:0>2:1:0:',
  'preview: new at both, two fields, the equipment link is not copied');
select is(pg_temp.pf('f_open', array['loc_a2', 'loc_a3'], false, false, true, true), 'A2 Centre:new:0>2:1:2: A3 Fields:new:0>2:1:1:Main Pool',
  'with the schedule: both entries at A2 (it has a Main Pool), one at A3, which has no space of that name');
select pg_temp.act_as('postgres');
select is((select row(f, v, a)::text from before_push), (select row((select count(*) from public.form_templates), (select count(*) from public.form_template_versions),
  (select count(*) from public.checklist_assignments))::text), 'a preview writes nothing');

-- ---------------------------------------------------------------------------
-- A form: the push
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_open', array['loc_a2'], true, true), 'ERR 22023 this changed since the preview', 'a push needs the stamps of its preview');
select is(pg_temp.pf('f_open', array['loc_a2', 'loc_a3'], true, false, true, true), 'A2 Centre:new:0>2:1:2: A3 Fields:new:0>2:1:1:Main Pool',
  'the push does what the preview said');
select pg_temp.act_as('postgres');
select is((select string_agg(l.name || '/' || t.name || '/' || v.status || '/' || (v.fields @? '$[*].asset_id')::text, ' ' order by l.name)
           from public.form_templates t join public.locations l on l.id = t.location_id join public.form_template_versions v on v.template_id = t.id
           where t.name = 'Opening' and t.organization_id = pg_temp.id('org_a') and t.id <> pg_temp.id('f_open')),
  'A2 Centre/Opening/published/false A3 Fields/Opening/published/false', 'published at both, without A1''s equipment');
select is((select string_agg(l.name || '/' || coalesce(s.name, 'all') || '/' || a.due_time::text, ' ' order by l.name, a.due_time)
           from public.checklist_assignments a join public.locations l on l.id = a.location_id left join public.spaces s on s.id = a.space_id
           where a.location_id in (pg_temp.id('loc_a2'), pg_temp.id('loc_a3'))),
  'A2 Centre/Main Pool/06:00:00 A2 Centre/all/08:00:00 A3 Fields/all/08:00:00', 'the schedule uses each location''s own space');
select is((select count(*) from public.checklist_assignments a join public.spaces s on s.id = a.space_id where s.location_id <> a.location_id), 0::bigint,
  'no entry points at another location''s space');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_open', array['loc_a2', 'loc_a3'], true, false, true, true), 'A2 Centre:same:2>2:1:0: A3 Fields:same:2>2:1:0:Main Pool',
  'a second push changes nothing');

-- An equipment link made there survives the next push; a change at the source arrives.
select pg_temp.act_as('postgres');
insert into public.form_template_versions (organization_id, template_id, version, fields, status, published_at)
select t.organization_id, t.id, 2, jsonb_set(v.fields, '{0,asset_id}', to_jsonb(pg_temp.id('asset_loc_a2'))), 'published', now()
from public.form_templates t join public.form_template_versions v on v.template_id = t.id
where t.location_id = pg_temp.id('loc_a2') and t.name = 'Opening';
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_open', array['loc_a2']), 'A2 Centre:same:2>2:0:0:', 'their own equipment link alone is no difference');
select pg_temp.keep_f('f_open', array['loc_a2'], true);
select pg_temp.act_as('postgres');
insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at)
select pg_temp.id('v_open2'), organization_id, template_id, 2, fields || '[{"key":"lights","label":"Lights on","type":"yes_no"}]'::jsonb, 'published', now()
from public.form_template_versions where id = pg_temp.id('v_open');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_open', array['loc_a2'], true, true, true), 'ERR 22023 this changed since the preview', 'an old preview is refused once a newer version is published');
select is(pg_temp.pf('f_open', array['loc_a2'], true), 'A2 Centre:change:2>3:0:0:', 'the change is pushed, here as a draft');
select pg_temp.act_as('postgres');
select is((select v.fields -> 0 ->> 'asset_id' from public.form_templates t join public.form_template_versions v on v.template_id = t.id and v.status = 'draft'
           where t.location_id = pg_temp.id('loc_a2') and t.name = 'Opening'), pg_temp.id('asset_loc_a2')::text, 'A2''s own equipment link is kept');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_open', array['loc_a2']), 'A2 Centre:same:3>3:0:0:', 'the same draft is not pushed twice');
select is(pg_temp.pf('f_open', array['loc_a2'], true, false, true), 'A2 Centre:change:3>3:0:0:', 'but asking to publish publishes it');
-- Something published there after the preview: refused, not overwritten.
select pg_temp.keep_f('f_open', array['loc_a3'], true);
select pg_temp.act_as('postgres');
insert into public.form_template_versions (organization_id, template_id, version, fields, status, published_at)
select t.organization_id, t.id, 8, '[{"key":"theirs","label":"Theirs","type":"text"}]'::jsonb, 'published', now()
from public.form_templates t where t.location_id = pg_temp.id('loc_a3') and t.name = 'Opening';
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_open', array['loc_a3'], true, true, true), 'ERR 22023 this changed since the preview', 'a version published there after the preview stops the push');
-- Equipment there that is no longer in use is not kept (and does not stop the push).
select pg_temp.act_as('postgres');
update public.assets set status = 'retired' where id = pg_temp.id('asset_loc_a2');
insert into public.form_template_versions (organization_id, template_id, version, fields, status, published_at)
select organization_id, template_id, 3, fields - 1, 'published', now() from public.form_template_versions where id = pg_temp.id('v_open2');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_open', array['loc_a2'], true, false, true), 'A2 Centre:change:3>2:1:0:', 'a link to retired equipment is dropped and counted');
-- Two entries that become one there are counted once; an entry for an archived job title is left out and counted.
select pg_temp.act_as('postgres');
insert into public.job_titles (id, organization_id, name, archived_at) values (pg_temp.id('jt_old'), pg_temp.id('org_a'), 'Old title', now());
insert into public.checklist_assignments (organization_id, location_id, template_id, days_of_week, due_time, window_minutes, job_title_id)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('f_open'), '{5}'::smallint[], time '10:00', 60, null::uuid from generate_series(1, 2)
union all select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('f_open'), '{5}'::smallint[], time '11:00', 60, pg_temp.id('jt_old');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(format('(select schedule_added || %L || schedule_left_out from public.push_form(%L, %L, false, null, true, true))', '/', pg_temp.id('f_open'), array[pg_temp.id('loc_a2')])),
  '1/1', 'the preview counts the entry once and says one was left out');
select is(pg_temp.pf('f_open', array['loc_a2'], true, false, true, true), 'A2 Centre:same:2>2:1:1:', 'and the push adds exactly that');

-- The schedule, a space or a piece of equipment changed after the preview: refused too, as is a push asked to do more than the preview.
select pg_temp.keep_f('f_open', array['loc_a2']);
select is(pg_temp.pf('f_open', array['loc_a2'], true, true, true), 'ERR 22023 this changed since the preview', 'stamps of a draft-only preview do not publish');
select pg_temp.act_as('postgres');
insert into public.checklist_assignments (organization_id, location_id, template_id, space_id, days_of_week, due_time, window_minutes)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('f_open'), pg_temp.id('sp_loc_a1'), '{4}', time '12:00', 60);
select pg_temp.act_as('u_orgadmin_a');
select pg_temp.keep_f('f_open', array['loc_a2'], true, true);
select pg_temp.act_as('postgres');
insert into public.checklist_assignments (organization_id, location_id, template_id, days_of_week, due_time, window_minutes)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('f_open'), '{4}', time '13:00', 60);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_open', array['loc_a2'], true, true, true, true), 'ERR 22023 this changed since the preview', 'an entry added at the source after the preview stops the push');
select pg_temp.keep_f('f_open', array['loc_a2'], true, true);
select pg_temp.act_as('postgres');
update public.spaces set archived_at = now() where id = pg_temp.id('sp_loc_a2');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_open', array['loc_a2'], true, true, true, true), 'ERR 22023 this changed since the preview', 'a space archived there after the preview stops the push');
select pg_temp.act_as('postgres');
update public.spaces set archived_at = null where id = pg_temp.id('sp_loc_a2');
update public.spaces set archived_at = now() where id = pg_temp.id('sp_loc_a1');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(format('(select schedule_added || %L || schedule_left_out from public.push_form(%L, %L, false, null, true, true))', '/', pg_temp.id('f_open'), array[pg_temp.id('loc_a2')])),
  '1/3', 'entries of an archived source space are left out and counted (two here, and the old job title)');
select pg_temp.act_as('postgres');
update public.spaces set archived_at = null where id = pg_temp.id('sp_loc_a1');
select pg_temp.act_as('u_orgadmin_a');

-- Someone's own draft is never overwritten, and nothing of that location is touched.
select pg_temp.act_as('postgres');
insert into public.form_template_versions (organization_id, template_id, version, fields, status)
select t.organization_id, t.id, 9, '[{"key":"mine","label":"My work","type":"text"}]'::jsonb, 'draft'
from public.form_templates t where t.location_id = pg_temp.id('loc_a3') and t.name = 'Opening';
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_open', array['loc_a2', 'loc_a3'], true, false, true, true), 'A2 Centre:same:2>2:1:2: A3 Fields:has_draft:1>1:0:0:',
  'a location with a draft of its own is left alone');
select pg_temp.act_as('postgres');
select is((select fields -> 0 ->> 'label' from public.form_template_versions where version = 9 and status = 'draft'), 'My work', 'that draft is untouched');

-- ---------------------------------------------------------------------------
-- A form: what is refused
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pf('f_draft', array['loc_a2']), 'ERR 22023 publish the form here first', 'only a published form is pushed');
select is(pg_temp.pf('f_all', array['loc_a2']), 'ERR 22023 a form for every location is already at each of them', 'an organization-wide form is everywhere already');
select is(pg_temp.pf('f_inc', array['loc_a2'], false, false, true, true), 'ERR 22023 only a checklist has days and times', 'an incident form has no schedule');
select is(pg_temp.pf('f_open', array['loc_a2'], false, false, false, true), 'ERR 22023 publish it there to copy its days and times', 'a schedule needs a published copy');
select is(pg_temp.pf('f_open', array[]::text[]), 'ERR 22023 choose at least one location', 'no location');
select is(pg_temp.pf('f_open', array['loc_a1']), 'ERR 22023 choose other locations', 'not its own location');
select is(pg_temp.v(format('(select count(*) from public.push_form(%L, (select array_agg(gen_random_uuid()) from generate_series(1, 21)), false))', pg_temp.id('f_open'))),
  'ERR 22023 choose at most 20 locations at a time', 'at most 20');
select is(pg_temp.pf('f_open', array['loc_a4']), 'ERR 42501 not allowed', 'an archived location is refused');
select is(pg_temp.pf('f_open', array['loc_b1']), 'ERR 42501 not allowed', 'a location of another organization is refused');
select is(pg_temp.pf('f_open', array['loc_a2', 'loc_b1'], true, false, true), 'ERR 42501 not allowed', 'and refuses the whole push');
select is(pg_temp.pf('f_b', array['loc_a2']), 'ERR 42501 not allowed', 'a form of another organization is refused');
select is(pg_temp.pf('nothing', array['loc_a2']), 'ERR 42501 not allowed', 'the same refusal for an unknown form');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.pf('f_open', array['loc_a2']), 'ERR 42501 not allowed', 'an admin of A1 only cannot push to A2');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.pf('f_open', array['loc_a2']), 'ERR 42501 not allowed', 'staff cannot push');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.pf('f_open', array['loc_a2']), 'ERR 42501 not allowed', 'nor an admin who has not finished two-step sign-in');
select pg_temp.act_as('service_role');
select is(pg_temp.pf('f_open', array['loc_a2']), 'ERR 42501 not signed in', 'nor the server key');
select pg_temp.act_as('anon');
select is(pg_temp.pf('f_open', array['loc_a2']), 'ERR 42501 permission denied for function push_form', 'nor anon');
select pg_temp.act_as('postgres');
select is((select count(*) from public.form_templates where organization_id = pg_temp.id('org_b')), 1::bigint, 'organization B has only its own form');

-- ---------------------------------------------------------------------------
-- A workflow rule
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pr('r_own', array['loc_a2', 'loc_a3']), 'A2 Centre:new:false:true A3 Fields:new:false:true', 'preview: a new rule and template at both');
select is(pg_temp.pr('r_own', array['loc_a2'], true, true), 'ERR 22023 this changed since the preview', 'a push needs the stamps of its preview');
select is(pg_temp.pr('r_own', array['loc_a2', 'loc_a3'], true), 'A2 Centre:new:false:true A3 Fields:new:false:true', 'the push');
select pg_temp.act_as('postgres');
select is((select string_agg(l.name || '/' || r.enabled || '/' || (r.condition = (select condition from public.workflow_rules where id = pg_temp.id('r_own')))::text || '/'
                             || t.title || '/' || (t.location_id = r.location_id)::text, ' ' order by l.name)
           from public.workflow_rules r join public.locations l on l.id = r.location_id join public.task_templates t on t.id = r.task_template_id
           where r.name = 'Cones' and r.id <> pg_temp.id('r_own')),
  'A2 Centre/false/true/Set out cones/true A3 Fields/false/true/Set out cones/true', 'the copies are switched off (the source is on) and use their own location''s template');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pr('r_own', array['loc_a2', 'loc_a3'], true), 'A2 Centre:same:false:false A3 Fields:same:false:false', 'a second push changes nothing');
select is(pg_temp.pr('r_all', array['loc_a2'], true), 'A2 Centre:new:false:false', 'a rule on a shared template keeps using it');
-- switched on there, then changed at the source: it stays on, and the template there that differs is not overwritten
select pg_temp.act_as('postgres');
update public.workflow_rules set enabled = true where name = 'Cones' and location_id = pg_temp.id('loc_a2');
update public.task_templates set instructions = 'By the gate' where id = pg_temp.id('t_own');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pr('r_own', array['loc_a2'], true), 'A2 Centre:change:true:true', 'the change is pushed; the rule there stays on');
select pg_temp.act_as('postgres');
select is((select string_agg(t.instructions, ',' order by t.instructions) from public.task_templates t where t.location_id = pg_temp.id('loc_a2')), 'By the door,By the gate',
  'a new template beside the old one, which other rules there may use');
-- An older equal task template there: the rule keeps its own, so nothing changes. An archived job title is refused.
insert into public.task_templates (organization_id, location_id, title, instructions, assign_to, created_at)
values (pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'Set out cones', 'By the gate', 'on_shift', now() - interval '1 year');
insert into public.task_templates (id, organization_id, location_id, title, assign_to, assign_job_title_id)
values (pg_temp.id('t_old'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'For the old title', 'job_title', pg_temp.id('jt_a'));
insert into public.workflow_rules (id, organization_id, location_id, name, event_type, task_template_id)
values (pg_temp.id('r_old'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Old title', 'booking.confirmed', pg_temp.id('t_old'));
update public.job_titles set archived_at = now() where id = pg_temp.id('jt_a');
select pg_temp.act_as('u_orgadmin_a');
select is(split_part(pg_temp.pr('r_own', array['loc_a2']), ':', 2), 'same', 'a rule with its own equal task template is the same, even beside an older one');
select is(pg_temp.pr('r_old', array['loc_a3']), 'ERR 22023 this rule gives its task to an archived job title', 'a task for an archived job title is not copied');
select pg_temp.act_as('postgres');
update public.job_titles set archived_at = null where id = pg_temp.id('jt_a');
select pg_temp.act_as('u_orgadmin_a');
select pg_temp.keep_r('r_own', array['loc_a3']);
select pg_temp.act_as('postgres');
update public.workflow_rules set enabled = true where name = 'Cones' and location_id = pg_temp.id('loc_a3');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pr('r_own', array['loc_a3'], true, true), 'ERR 22023 this changed since the preview', 'a rule switched on there after the preview stops the push');
select pg_temp.act_as('postgres');
insert into public.workflow_rules (organization_id, location_id, name, event_type, task_template_id)
values (pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'cones', 'booking.confirmed', pg_temp.id('t_all'));
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pr('r_own', array['loc_a2']), 'A2 Centre:several:false:false', 'two rules there with that name: left alone');
select is(pg_temp.pr('r_person', array['loc_a2']), 'ERR 22023 this rule gives its task to one person', 'a task for one person is refused');
select is(pg_temp.pr('r_record', array['loc_a2']), 'ERR 22023 this rule is about one record of its own location', 'a condition on one record is refused');
select is(pg_temp.pr('r_everywhere', array['loc_a2']), 'ERR 22023 a rule for every location already applies to each of them', 'an organization-wide rule is everywhere already');
select is(pg_temp.pr('r_own', array['loc_b1']), 'ERR 42501 not allowed', 'another organization''s location is refused');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.pr('r_own', array['loc_a2']), 'ERR 42501 not allowed', 'an admin of A1 only cannot push a rule to A2');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
