-- Phase 4a review fixes (20261208000200): one block per finding. M1 event caps per location and the ad hoc write
-- limit; M2 only an organization admin turns a module off; M3 at most 300 active assignments per location and a
-- bounded, batched generator that skips archived spaces (L6); L1 a time zone change drops runs that have not opened;
-- L2 publishing moves runs that have not opened to the new version; L3 retries and the required submission id on the
-- spot; L5 no service_role table reads; and the late window (60 minutes after due_at).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(81);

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

-- BEGIN P4A SETUP: byte-identical in every Phase 4a file (310-340). Helpers and owner-made forms.
-- f: the value of a scalar statement as text ('null' for NULL), or 'SQLSTATE message' when it fails.
create function pg_temp.f(p_sql text) returns text language plpgsql as $$
declare r text;
begin
  execute p_sql into r;
  return coalesce(r, 'null');
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.f(text) to public;
-- fd: 'ok', or the SQLSTATE, message and DETAIL of a failing statement
create function pg_temp.fd(p_sql text) returns text language plpgsql as $$
declare v_detail text;
begin
  execute p_sql;
  return 'ok';
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail;
  return sqlstate || ' ' || sqlerrm || coalesce(' [' || nullif(v_detail, '') || ']', '');
end $$;
grant execute on function pg_temp.fd(text) to public;
create temp table ids (k text primary key, v uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $$ select v from ids where k = p_k $$;
grant execute on function pg_temp.gid(text) to public;
-- Use up a person's write limit for an action in the current window (owner only; the next call is refused).
create function pg_temp.fill(p_action text, p_user text) returns bigint language sql as $$
  select count(public.consume_rate_limit('write.' || p_action, pg_temp.id(p_user)::text, w.max_hits, w.window_seconds))
  from private.write_limits() w cross join generate_series(1, w.max_hits) where w.action = p_action $$;
-- A published form made with the owner's rights: template id('ft_<key>'), version 1 id('fv_<key>').
create function pg_temp.mkform(p_key text, p_org text, p_loc text, p_kind text, p_fields jsonb) returns void language sql as $$
  insert into public.form_templates (id, organization_id, location_id, kind, name)
  values (pg_temp.id('ft_' || p_key), pg_temp.id(p_org), case when p_loc is not null then pg_temp.id(p_loc) end, p_kind, 'Form ' || p_key);
  insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at)
  values (pg_temp.id('fv_' || p_key), pg_temp.id(p_org), pg_temp.id('ft_' || p_key), 1, p_fields, 'published', now());
$$;
-- END P4A SETUP


-- Forms used below (owner-made, published version 1):
--   ck   checklist at A1: a, b, c (pass_fail, fail_creates_task)
--   ckorg org-wide checklist of org A: lights (pass_fail, fail_creates_task)
--   ck2  checklist at A1: z (pass_fail)
select pg_temp.mkform('ck', 'org_a', 'loc_a1', 'checklist', '[
  {"key":"a","label":"A","type":"pass_fail","fail_creates_task":true},
  {"key":"b","label":"B","type":"pass_fail","fail_creates_task":true},
  {"key":"c","label":"C","type":"pass_fail","fail_creates_task":true}]');
select pg_temp.mkform('ckorg', 'org_a', null, 'checklist', '[{"key":"lights","label":"Lights off","type":"pass_fail","fail_creates_task":true}]');
select pg_temp.mkform('ck2', 'org_a', 'loc_a1', 'checklist', '[{"key":"z","label":"Z","type":"pass_fail"}]');
-- An owner-made assignment and a scheduled run of it, due p_due_in from now, opening p_window before.
create function pg_temp.mkrun(p_key text, p_assignment uuid, p_version uuid, p_due_in interval, p_window interval default interval '60 minutes')
returns void language sql as $$
  insert into public.checklist_runs (id, organization_id, location_id, assignment_id, template_version_id, due_at, opens_at)
  values (pg_temp.id(p_key), pg_temp.id('org_a'), pg_temp.id('loc_a1'), p_assignment, p_version, now() + p_due_in, now() + p_due_in - p_window) $$;
insert into public.checklist_assignments (id, organization_id, location_id, template_id, days_of_week, due_time, window_minutes) values
  (pg_temp.id('ca'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck'), '{1,2,3,4,5,6,7}', '09:00', 60);
-- The hourly event counters of a location (owner only), like pg_temp.fill for people.
create function pg_temp.fill_loc(p_bucket text, p_loc text, p_n int) returns bigint language sql as $$
  select count(public.consume_rate_limit(p_bucket, pg_temp.id(case when p_loc like 'loc_b%' then 'org_b' else 'org_a' end)::text || ':' || pg_temp.id(p_loc)::text, 1000000, 3600))
  from generate_series(1, p_n) $$;
create function pg_temp.adhoc(p_answers text, p_form text, p_loc text) returns text language sql as $$
  select pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, %L)', p_answers, pg_temp.id(p_form), pg_temp.id(p_loc), gen_random_uuid())) $$;
grant execute on function pg_temp.adhoc(text, text, text) to public;
create function pg_temp.ev(p_type text, p_run uuid) returns bigint language sql as $$
  select count(*) from public.outbox_events where type = p_type and entity_id = p_run $$;

-- ===========================================================================
-- M1. Event caps per location per clock hour; the ad hoc write limit
-- ===========================================================================
select is(private.max_checklist_item_failed_per_hour(), 60, 'M1: checklist.item_failed is capped at 60 per location per hour');
select is(private.max_checklist_completed_per_hour(), 200, 'M1: checklist.completed is capped at 200 per location per hour');
-- 58 item_failed already this hour at A1: a run with 3 flagged failures gets 2 events
select pg_temp.fill_loc('checklists.item_failed', 'loc_a1', 58);
select pg_temp.act_as('u_staff_a1');
insert into ids values ('m1a', pg_temp.adhoc('{"a":"fail","b":"fail","c":"fail"}', 'ft_ck', 'loc_a1')::uuid);
select pg_temp.act_as('postgres');
select results_eq(format('select status, failed_keys, events_capped from public.checklist_runs where id = %L', pg_temp.gid('m1a')),
  $$values ('completed'::text, '{a,b,c}'::text[], true)$$, 'M1: over the item_failed cap the run still saves with every failed key, and says events_capped');
select is(pg_temp.ev('checklist.item_failed', pg_temp.gid('m1a')), 2::bigint, 'M1: only the 2 item_failed events under the cap (59th and 60th) go out');
select is((select array_agg(payload ->> 'item_key' order by payload ->> 'item_key') from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.gid('m1a')),
  '{a,b}'::text[], 'M1: the first ones in form order');
select is(pg_temp.ev('checklist.completed', pg_temp.gid('m1a')), 1::bigint, 'M1: checklist.completed is under its own cap, so it goes out');
select pg_temp.act_as('u_staff_a1');
insert into ids values ('m1b', pg_temp.adhoc('{"a":"fail"}', 'ft_ck', 'loc_a1')::uuid);
select pg_temp.act_as('postgres');
select is(pg_temp.ev('checklist.item_failed', pg_temp.gid('m1b')), 0::bigint, 'M1: at the cap, no further item_failed event this hour');
select is((select events_capped from public.checklist_runs where id = pg_temp.gid('m1b')), true, 'M1: and the run records it');
-- twin: A2 has its own counters
select pg_temp.act_as('u_staff_a2');
insert into ids values ('m1c', pg_temp.adhoc('{"lights":"fail"}', 'ft_ckorg', 'loc_a2')::uuid);
select pg_temp.act_as('postgres');
select results_eq(format('select events_capped, (select count(*) from public.outbox_events e where e.entity_id = r.id and e.type like %L) from public.checklist_runs r where r.id = %L', 'checklist.%', pg_temp.gid('m1c')),
  $$values (false, 2::bigint)$$, 'M1 twin: at A2 (own counters) both events go out and events_capped is false');
-- checklist.completed at its cap at A1
select pg_temp.fill_loc('checklists.completed', 'loc_a1', 200);
select pg_temp.act_as('u_staff_a1');
insert into ids values ('m1d', pg_temp.adhoc('{"z":"pass"}', 'ft_ck2', 'loc_a1')::uuid);
select pg_temp.act_as('postgres');
select isnt(pg_temp.gid('m1d'), null, 'M1: over the completed cap the submission still succeeds');
select is(pg_temp.ev('checklist.completed', pg_temp.gid('m1d')), 0::bigint, 'M1: but no checklist.completed is emitted');
select is((select events_capped from public.checklist_runs where id = pg_temp.gid('m1d')), true, 'M1: and the run records it');
select is(pg_temp.f($$insert into public.checklist_runs (organization_id, location_id, assignment_id, template_version_id, due_at, opens_at, events_capped)
  values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ca'), pg_temp.id('fv_ck'), now() + interval '9 days', now() + interval '8 days', true)$$),
  '23514 new row for relation "checklist_runs" violates check constraint "checklist_runs_capped_only_completed"', 'M1: only a completed run can say events_capped (CHECK)');
-- the ad hoc write limit: 30 per 10 minutes, on top of checklist_submit; scheduled runs are not charged
select results_eq($$select max_hits, window_seconds from private.write_limits() where action = 'checklist_adhoc'$$, $$values (30, 600)$$,
  'M1: checklist_adhoc is 30 per 10 minutes');
select pg_temp.fill('checklist_adhoc', 'u_manager_a1');
select pg_temp.mkrun('r_m1', pg_temp.id('ca'), pg_temp.id('fv_ck'), interval '30 minutes');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.adhoc('{"z":"pass"}', 'ft_ck2', 'loc_a1'), 'PT429 slow down', 'M1: past the ad hoc limit, a checklist on the spot is refused');
select is(pg_temp.f(format('select public.submit_checklist_run(%L, %L, null, null, null, %L)', '{"a":"pass"}', pg_temp.id('r_m1'), gen_random_uuid()))::uuid,
  pg_temp.id('r_m1'), 'M1 twin: a scheduled run is still accepted (not charged to checklist_adhoc)');
select pg_temp.act_as('u_staff_a1');
select isnt(pg_temp.adhoc('{"z":"pass"}', 'ft_ck2', 'loc_a1'), 'PT429 slow down', 'M1 twin: another person is not limited');
select pg_temp.act_as('postgres');
-- the location counters start over (a new clock hour) for the rest of this file
delete from private.rate_limit_counters where bucket like 'checklists.%';

-- ===========================================================================
-- M2. Only an organization-scope admin (or a platform admin) turns a module off
-- ===========================================================================
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'tasks', false)$$), '42501 only an organization admin can turn a module off',
  'M2: a location admin cannot turn a module off at their location');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'daily_log', false)$$), '42501 only an organization admin can turn a module off',
  'M2: whatever the module');
select pg_temp.act_as('postgres');
select is((select count(*) from public.location_modules), 0::bigint, 'M2: nothing was written');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'tasks', true)$$), '42501 not allowed', 'M2: a manager still cannot switch at all');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'tasks', false)$$), 'ok', 'M2 twin: the organization admin turns tasks off at A1');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'tasks', true)$$), 'ok', 'M2 twin: the location admin may turn it back on');
select pg_temp.act_as('postgres');
select results_eq($$select enabled, updated_by_person_id from public.location_modules where location_id = pg_temp.id('loc_a1') and module_key = 'tasks'$$,
  $$values (true, pg_temp.id('p_locadmin_a1'))$$, 'M2: tasks is on again at A1, changed by the location admin');
select pg_temp.act_as('u_platform');
select is(pg_temp.fd($$select public.set_location_module(pg_temp.id('loc_a1'), 'tasks', false)$$), 'ok', 'M2 twin: a platform admin may turn a module off');
select pg_temp.act_as('postgres');
delete from public.location_modules;

-- ===========================================================================
-- M3. At most 300 active assignments per location; a bounded generator; archived spaces (L6)
-- ===========================================================================
select is(private.max_checklist_assignments_per_location(), 300, 'M3: the cap is 300 active assignments per location');
-- A1 already has 'ca'; 298 more (owner-made) make 299, plus one archived
insert into public.checklist_assignments (organization_id, location_id, template_id, days_of_week, due_time, window_minutes)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck2'), '{1}', time '00:00' + make_interval(mins => i), 15 from generate_series(1, 298) i;
insert into public.checklist_assignments (id, organization_id, location_id, template_id, days_of_week, due_time, window_minutes, archived_at)
values (pg_temp.id('ca_arch'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck2'), '{2}', '10:00', 60, now());
select pg_temp.act_as('u_manager_a1');
select isnt(pg_temp.f(format('select public.save_checklist_assignment(%L, %L, %L, ''{3}'', ''08:00'', 30)', pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck2'))), null,
  'M3 twin: the 300th active assignment at A1 is accepted');
insert into ids values ('ca300', (select id from public.checklist_assignments where location_id = pg_temp.id('loc_a1') and due_time = '08:00' and days_of_week = '{3}'));
select is(pg_temp.fd(format('select public.save_checklist_assignment(%L, %L, %L, ''{3}'', ''08:30'', 30)', pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck2'))),
  '23514 a location holds at most 300 checklist assignments [too_many_assignments]', 'M3: the 301st is refused');
select is(pg_temp.fd(format('select public.archive_checklist_assignment(%L, false)', pg_temp.id('ca_arch'))),
  '23514 a location holds at most 300 checklist assignments [too_many_assignments]', 'M3: restoring an archived one past the cap is refused too');
select is(pg_temp.fd(format('select public.save_checklist_assignment(%L, %L, %L, ''{4}'', ''08:00'', 30, null, null, %L)', pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck2'), pg_temp.gid('ca300'))),
  'ok', 'M3 twin: changing an existing assignment at the cap is fine');
select is(pg_temp.fd(format('select public.archive_checklist_assignment(%L)', pg_temp.gid('ca300'))), 'ok', 'M3: archive one');
select is(pg_temp.fd(format('select public.archive_checklist_assignment(%L, false)', pg_temp.id('ca_arch'))), 'ok', 'M3 twin: then another can be restored');
select pg_temp.act_as('u_orgadmin_a');
select isnt(pg_temp.f(format('select public.save_checklist_assignment(%L, %L, %L, ''{3}'', ''08:00'', 30)', pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('ft_ckorg'))), null,
  'M3 twin: A2 has its own count');
select pg_temp.act_as('postgres');
select is((select count(*) from public.checklist_assignments where location_id = pg_temp.id('loc_a1') and archived_at is null), 300::bigint, 'M3: A1 holds exactly 300 active assignments');
-- the generator: 800 daily assignments at B1 (owner-made, past the RPC cap on purpose) make more than 5,000 runs in a week
update public.checklist_assignments set archived_at = now() where organization_id = pg_temp.id('org_a');
select pg_temp.mkform('ckb', 'org_b', 'loc_b1', 'checklist', '[{"key":"x","label":"X","type":"pass_fail"}]');
insert into public.checklist_assignments (organization_id, location_id, template_id, days_of_week, due_time, window_minutes)
select pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('ft_ckb'), '{1,2,3,4,5,6,7}', time '00:00' + make_interval(mins => i), 15 from generate_series(1, 800) i;
create temp table expect_gen as
select count(*)::int as n from public.checklist_assignments a cross join generate_series(current_date - 2, current_date + 9, interval '1 day') d
where a.archived_at is null and ((d::date + a.due_time) at time zone 'America/Denver') > now()
  and ((d::date + a.due_time) at time zone 'America/Denver') <= now() + interval '168 hours';
grant all on expect_gen to public;
select cmp_ok((select n from expect_gen), '>', 5000, 'M3: the setup has more than 5,000 runs to make');
select pg_temp.act_as('service_role');
select is(public.generate_checklist_runs(168), 5000, 'M3: one call writes at most 5,000 runs');
select is(public.generate_checklist_runs(168), (select n from expect_gen) - 5000, 'M3: the next call carries on with the rest');
select is(public.generate_checklist_runs(168), 0, 'M3: and the one after that has nothing left (idempotent)');
select pg_temp.act_as('postgres');
select is((select count(*)::int from public.checklist_runs where organization_id = pg_temp.id('org_b')), (select n from expect_gen), 'M3: every run exactly once');
delete from public.checklist_runs where organization_id = pg_temp.id('org_b');
update public.checklist_assignments set archived_at = now() where organization_id = pg_temp.id('org_b');
-- L6: an archived space gets no runs; twin: an active space does
insert into public.spaces (id, organization_id, location_id, space_kind_id, name, archived_at)
select pg_temp.id('space_old'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), s.space_kind_id, 'Old room', null from public.spaces s where s.id = pg_temp.id('space_a1');
insert into public.checklist_assignments (id, organization_id, location_id, template_id, space_id, days_of_week, due_time, window_minutes) values
  (pg_temp.id('ca_sp_old'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck2'), pg_temp.id('space_old'), '{1,2,3,4,5,6,7}', '09:00', 60),
  (pg_temp.id('ca_sp_ok'),  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck2'), pg_temp.id('space_a1'),  '{1,2,3,4,5,6,7}', '09:00', 60);
update public.spaces set archived_at = now() where id = pg_temp.id('space_old');
select pg_temp.act_as('service_role');
select cmp_ok(public.generate_checklist_runs(48), '>', 0, 'L6: the generator runs');
select pg_temp.act_as('postgres');
select is((select count(*) from public.checklist_runs where assignment_id = pg_temp.id('ca_sp_old')), 0::bigint, 'L6: no runs for an assignment whose space is archived');
select cmp_ok((select count(*) from public.checklist_runs where assignment_id = pg_temp.id('ca_sp_ok')), '>', 0::bigint, 'L6 twin: an active space gets its runs');
select is((select count(*) from public.checklist_runs where status = 'open' and assignment_id in (select id from public.checklist_assignments where archived_at is not null)), 0::bigint,
  'M3: no runs for archived assignments');

-- ===========================================================================
-- L1. A new time zone drops the runs that have not opened; saves and the generator lock
-- ===========================================================================
-- ca_sp_ok (daily 09:00 at A1) has runs for the next 48 hours; add one that is already open
select pg_temp.mkrun('r_tz_open', pg_temp.id('ca_sp_ok'), pg_temp.id('fv_ck2'), interval '20 minutes');
create temp table tz0 as select count(*) filter (where opens_at > now()) as future, count(*) filter (where opens_at <= now()) as opened
  from public.checklist_runs where assignment_id = pg_temp.id('ca_sp_ok');
update public.locations set name = 'A1 Arena (renamed)' where id = pg_temp.id('loc_a1');
select is((select count(*) from public.checklist_runs where assignment_id = pg_temp.id('ca_sp_ok') and opens_at > now()), (select future from tz0),
  'L1 twin: another change to the location keeps every run');
update public.locations set timezone = 'America/Los_Angeles' where id = pg_temp.id('loc_a1');
select is((select count(*) from public.checklist_runs where assignment_id = pg_temp.id('ca_sp_ok') and opens_at > now()), 0::bigint,
  'L1: a new time zone deletes the runs that have not opened yet');
select is((select count(*) from public.checklist_runs where assignment_id = pg_temp.id('ca_sp_ok') and opens_at <= now()), (select opened from tz0),
  'L1: runs already open stay');
select pg_temp.act_as('service_role');
select cmp_ok(public.generate_checklist_runs(48), '>', 0, 'L1: the generator makes them again');
select pg_temp.act_as('postgres');
select is((select bool_and((due_at at time zone 'America/Los_Angeles')::time = '09:00') from public.checklist_runs where assignment_id = pg_temp.id('ca_sp_ok') and opens_at > now()),
  true, 'L1: at 09:00 in the new time zone, with no run left on the old one');
update public.locations set timezone = 'America/New_York' where id = pg_temp.id('loc_a1');
-- a concurrent save or change cannot be proven in one session; the locks are checked in the function bodies
select ok((select prosrc ~ 'from public\.checklist_assignments a where a\.id = p_assignment_id for update;\s+if v_a\.archived_at'
           from pg_proc where oid = 'public.save_checklist_assignment(uuid, uuid, uuid, integer[], time, integer, uuid, uuid, uuid)'::regprocedure),
  'L1: save_checklist_assignment locks the assignment row FOR UPDATE before it reads the form');
select ok((select prosrc like '%for share of a, l, t skip locked%' from pg_proc where oid = 'public.generate_checklist_runs(integer)'::regprocedure),
  'L1: the generator locks each batch of assignments (with location and form) before it computes runs');

-- ===========================================================================
-- L2. Publishing a new version moves the runs that have not opened yet onto it
-- ===========================================================================
select pg_temp.act_as('service_role');
select cmp_ok(public.generate_checklist_runs(48), '>', 0, 'L1: back to the first time zone, the runs are made again');
select pg_temp.act_as('postgres');
select pg_temp.mkrun('r_v_open', pg_temp.id('ca_sp_ok'), pg_temp.id('fv_ck2'), interval '25 minutes');
create temp table v0 as select count(*) as n from public.checklist_runs where assignment_id = pg_temp.id('ca_sp_ok') and opens_at > now();
-- another form's runs are left alone
insert into public.checklist_assignments (id, organization_id, location_id, template_id, days_of_week, due_time, window_minutes) values
  (pg_temp.id('ca_other'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck'), '{1,2,3,4,5,6,7}', '10:00', 60);
select pg_temp.act_as('service_role');
select public.generate_checklist_runs(48);
select pg_temp.act_as('postgres');
create temp table v1 as select count(*) as n from public.checklist_runs where assignment_id = pg_temp.id('ca_other') and opens_at > now();
select cmp_ok((select n from v0), '>', 0::bigint, 'L2: setup: ck2 has runs that have not opened, on version 1');
select pg_temp.act_as('u_orgadmin_a');
insert into ids values ('fv_ck2_2', pg_temp.f(format('select public.save_form_draft(%L, %L)', pg_temp.id('ft_ck2'), '[{"key":"z","label":"Z","type":"pass_fail"},{"key":"y","label":"Y","type":"text"}]'))::uuid);
select is(pg_temp.f(format('select public.publish_form_draft(%L)', pg_temp.id('ft_ck2')))::uuid, pg_temp.gid('fv_ck2_2'), 'L2: the org admin publishes version 2');
select pg_temp.act_as('postgres');
select is((select count(*) from public.checklist_runs where template_version_id = pg_temp.id('fv_ck2') and opens_at > now()), 0::bigint,
  'L2: runs of version 1 that had not opened are deleted');
select is((select template_version_id from public.checklist_runs where id = pg_temp.id('r_v_open')), pg_temp.id('fv_ck2'), 'L2: a run already open stays on version 1');
select is((select count(*) from public.checklist_runs where assignment_id = pg_temp.id('ca_other') and opens_at > now()), (select n from v1), 'L2 twin: another form''s runs are untouched');
select pg_temp.act_as('service_role');
select cmp_ok(public.generate_checklist_runs(48), '>', 0, 'L2: the generator recreates them');
select pg_temp.act_as('postgres');
select is((select string_agg(distinct template_version_id::text, ',') from public.checklist_runs where assignment_id = pg_temp.id('ca_sp_ok') and opens_at > now()),
  pg_temp.gid('fv_ck2_2')::text, 'L2: on version 2');

-- ===========================================================================
-- L3. Retries, and the submission id is required on the spot
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L)', '{"a":"pass"}', pg_temp.id('ft_ck'), pg_temp.id('loc_a1'))),
  '22023 a checklist filled in on the spot needs a submission id', 'L3: a checklist on the spot without a submission id is refused');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L)', '{"a":"pass"}', pg_temp.id('ft_ck'), pg_temp.id('loc_a2'))),
  '42501 not allowed', 'L3: (an unpermitted caller still gets the plain refusal first)');
insert into ids values ('cs', gen_random_uuid());
insert into ids values ('l3', pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, %L)', '{"a":"fail"}', pg_temp.id('ft_ck'), pg_temp.id('loc_a1'), pg_temp.gid('cs')))::uuid);
select is(pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, %L)', '{"a":"pass"}', pg_temp.id('ft_ck'), pg_temp.id('loc_a1'), pg_temp.gid('cs')))::uuid,
  pg_temp.gid('l3'), 'L3 twin: a retry with the same submission id returns the same run');
select pg_temp.act_as('postgres');
-- the helper both race paths (the run lock and the unique key) answer with
select is(private.checklist_submission_replay(pg_temp.id('p_staff_a1'), pg_temp.gid('cs'), null, pg_temp.id('ft_ck'), pg_temp.id('loc_a1')), pg_temp.gid('l3'),
  'L3: the replay helper finds the run of the same person, id and target');
select is(private.checklist_submission_replay(pg_temp.id('p_manager_a1'), pg_temp.gid('cs'), null, pg_temp.id('ft_ck'), pg_temp.id('loc_a1')), null,
  'L3: another person''s id is not theirs');
select is(pg_temp.fd(format('select private.checklist_submission_replay(%L, %L, null, %L, %L)', pg_temp.id('p_staff_a1'), pg_temp.gid('cs'), pg_temp.id('ft_ck2'), pg_temp.id('loc_a1'))),
  '22023 that submission id was already used', 'L3: the same id for another target is refused');
select ok((select prosrc ~ 'exception when unique_violation then\s+.*v_prev := private\.checklist_submission_replay'
           from pg_proc where oid = 'public.submit_checklist_run(jsonb, uuid, uuid, uuid, uuid, uuid)'::regprocedure),
  'L3: a lost race on the unique key answers with the existing run');
-- a scheduled run done by the same person with the same id: the locked re-check answers with it
select pg_temp.mkrun('r_l3', pg_temp.id('ca_sp_ok'), pg_temp.gid('fv_ck2_2'), interval '21 minutes');
select pg_temp.act_as('u_staff_a1');
insert into ids values ('cs_s', gen_random_uuid());
select is(pg_temp.f(format('select public.submit_checklist_run(%L, %L, null, null, null, %L)', '{"z":"pass"}', pg_temp.id('r_l3'), pg_temp.gid('cs_s')))::uuid, pg_temp.id('r_l3'),
  'L3: staff A1 fills in a scheduled run');
select is(pg_temp.f(format('select public.submit_checklist_run(%L, %L, null, null, null, %L)', '{"z":"fail"}', pg_temp.id('r_l3'), pg_temp.gid('cs_s')))::uuid, pg_temp.id('r_l3'),
  'L3: and the retry returns it');
select pg_temp.act_as('postgres');
select is(pg_temp.ev('checklist.completed', pg_temp.id('r_l3')), 1::bigint, 'L3: one event for the run, however often it is sent');

-- ===========================================================================
-- L5. service_role reads none of the Phase 4a tables directly
-- ===========================================================================
select is((select string_agg(t, ',' order by t) from unnest(array['location_modules', 'form_templates', 'form_template_versions', 'checklist_assignments', 'checklist_runs']) t
           where has_table_privilege('service_role', 'public.' || t, 'select')), null, 'L5: service_role cannot select any of the five tables');
select is((select string_agg(t, ',' order by t) from unnest(array['location_modules', 'form_templates', 'form_template_versions', 'checklist_assignments', 'checklist_runs']) t
           where has_table_privilege('authenticated', 'public.' || t, 'select')),
  'checklist_assignments,checklist_runs,form_template_versions,form_templates,location_modules', 'L5 twin: authenticated still reads them (through RLS)');
select pg_temp.act_as('service_role');
select is(pg_temp.fd('select count(*) from public.checklist_runs'), '42501 permission denied for table checklist_runs', 'L5: the server key cannot read runs');
select cmp_ok(public.mark_missed_checklist_runs(), '>=', 0, 'L5 twin: the worker functions still work for the server key');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- Late submissions: up to 60 minutes after due_at
-- ===========================================================================
select is(private.checklist_late_minutes(), 60, 'late: the late window is 60 minutes');
select pg_temp.mkrun('r_late', pg_temp.id('ca_sp_ok'), pg_temp.gid('fv_ck2_2'), - interval '30 minutes');
select pg_temp.mkrun('r_closed', pg_temp.id('ca_sp_ok'), pg_temp.gid('fv_ck2_2'), - interval '61 minutes');
select pg_temp.mkrun('r_ontime', pg_temp.id('ca_sp_ok'), pg_temp.gid('fv_ck2_2'), interval '5 minutes');
select pg_temp.mkrun('r_lag59', pg_temp.id('ca_sp_ok'), pg_temp.gid('fv_ck2_2'), - interval '59 minutes');
select pg_temp.mkrun('r_lag61', pg_temp.id('ca_sp_ok'), pg_temp.gid('fv_ck2_2'), - interval '62 minutes');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.submit_checklist_run(%L, %L, null, null, null, %L)', '{"z":"pass"}', pg_temp.id('r_late'), gen_random_uuid()))::uuid, pg_temp.id('r_late'),
  'late: a run due 30 minutes ago can still be filled in');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, %L, null, null, null, %L)', '{"z":"pass"}', pg_temp.id('r_closed'), gen_random_uuid())),
  '22023 this checklist is closed', 'late: 61 minutes after its due time it is closed');
select is(pg_temp.f(format('select public.submit_checklist_run(%L, %L, null, null, null, %L)', '{"z":"pass"}', pg_temp.id('r_ontime'), gen_random_uuid()))::uuid, pg_temp.id('r_ontime'),
  'late twin: a run before its due time is filled in as usual');
select pg_temp.act_as('postgres');
select results_eq($$select id, completed_late from public.checklist_runs where id in (pg_temp.id('r_late'), pg_temp.id('r_ontime')) order by due_at$$,
  $$values (pg_temp.id('r_late'), true), (pg_temp.id('r_ontime'), false)$$, 'late: the late one is saved with completed_late; the one on time is not');
select is(pg_temp.ev('checklist.completed', pg_temp.id('r_late')), 1::bigint, 'late: a late submission still emits checklist.completed');
select is(pg_temp.f($$insert into public.checklist_runs (organization_id, location_id, template_version_id, status, answers, completed_by_person_id, completed_at, completed_late)
  values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('fv_ck2'), 'completed', '{}', pg_temp.id('p_staff_a1'), now(), true)$$),
  '23514 new row for relation "checklist_runs" violates check constraint "checklist_runs_late_only_scheduled"', 'late: a run on the spot is never late (CHECK)');
select pg_temp.act_as('service_role');
select cmp_ok(public.mark_missed_checklist_runs(), '>=', 1, 'late: the sweep runs');
select pg_temp.act_as('postgres');
select results_eq($$select id, status from public.checklist_runs where id in (pg_temp.id('r_lag59'), pg_temp.id('r_lag61'), pg_temp.id('r_closed')) order by due_at$$,
  $$values (pg_temp.id('r_lag61'), 'missed'::text), (pg_temp.id('r_closed'), 'missed'), (pg_temp.id('r_lag59'), 'open')$$,
  'late: the sweep marks a run missed only once due_at + 60 minutes has passed');

select * from finish();
rollback;
