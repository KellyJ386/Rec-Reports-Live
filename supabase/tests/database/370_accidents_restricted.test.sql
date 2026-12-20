-- Phase 4b (20261209000100): accidents. THE PHASE 4b GATE half "injury details stay restricted" (docs/plans/phase-4.md):
-- incident_sensitive_details is read only by an accidents admin at the location (and platform admins); the reporter,
-- staff, a manager with accidents view, an incidents admin without accidents admin, another location's admin, another
-- organization, anon and service_role read nothing. accident_summaries gives view-level readers time, place and status
-- only. No event payload, worker read, notification, audit row or error message carries a detail.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(103);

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

-- BEGIN P4B SETUP: byte-identical in every Phase 4b file (360-380). Helpers; no rows.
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
-- Count p_n hits on a location's hourly event cap (owner only).
create function pg_temp.fill_loc(p_bucket text, p_loc text, p_n int) returns bigint language sql as $$
  select count(public.consume_rate_limit(p_bucket, pg_temp.id(case when p_loc like 'loc_b%' then 'org_b' else 'org_a' end)::text || ':' || pg_temp.id(p_loc)::text, 1000000, 3600))
  from generate_series(1, p_n) $$;
-- lk: the id of a choice by organization, kind and key (read with the owner's rights).
create function pg_temp.lk(p_org text, p_kind text, p_key text) returns uuid language sql stable security definer set search_path = '' as $$
  select k.id from public.incident_lookups k where k.organization_id = pg_temp.id(p_org) and k.kind = p_kind and k.key = p_key $$;
grant execute on function pg_temp.lk(text, text, text) to public;
-- inc_sql: the statement that reports an incident at a fixture location (happened 10 minutes ago) with a type and a
-- severity key of that location's organization; p_more is appended to the argument list (named arguments).
create function pg_temp.inc_sql(p_loc text, p_type text, p_sev text, p_summary text, p_csid uuid, p_more text default '') returns text
language sql stable as $$
  select format('select public.submit_incident(%L, now() - interval %L, %L, %L, %L, %L%s)',
    pg_temp.id(p_loc), '10 minutes',
    pg_temp.lk(case when p_loc like 'loc_b%' then 'org_b' else 'org_a' end, 'incident_type', p_type),
    pg_temp.lk(case when p_loc like 'loc_b%' then 'org_b' else 'org_a' end, 'severity', p_sev),
    p_summary, p_csid, p_more) $$;
-- det: valid injury details (an adult, a left-knee bruise, first aid); p_patch is merged over them.
create function pg_temp.det(p_patch jsonb default '{}') returns jsonb language sql immutable as $$
  select '{"injured_name":"Pat Doe","injured_age":34,"is_minor":false,"body_parts":["knee_left"],"injury_types":["bruise"],
           "treatment_level":"first_aid","description":"Slipped on the wet deck and bruised the left knee"}'::jsonb || p_patch $$;
-- acc_sql: the statement that reports an accident at a fixture location (happened 10 minutes ago).
create function pg_temp.acc_sql(p_loc text, p_details jsonb, p_csid uuid, p_more text default '') returns text
language sql stable as $$
  select format('select public.submit_accident(%L, now() - interval %L, %L, %L, %L%s)',
    pg_temp.id(p_loc), '10 minutes', 'Fell near the pool', p_details, p_csid, p_more) $$;
grant execute on function pg_temp.inc_sql(text, text, text, text, uuid, text), pg_temp.det(jsonb),
  pg_temp.acc_sql(text, jsonb, uuid, text) to public;
-- END P4B SETUP

-- ===========================================================================
-- Setup: who is who for accidents at A1 (seeded defaults plus overrides, owner's rights)
--   staff A1      accidents edit (reporter)          manager A1   lowered to accidents view (the seeded manager
--                                                                   default is edit since 20261209000200), incidents admin
--   loc admin A1  lowered to accidents edit: an incidents admin who is NOT an accidents admin
--   staff A2      raised to accidents admin at A2: an accidents admin of ANOTHER location
--   org admin A   accidents admin (org scope)        platform     accidents admin
-- ===========================================================================
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_locadmin_a1'), pg_temp.id('loc_a1'), 'accidents', 'edit'),
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a2'), pg_temp.id('loc_a2'), 'accidents', 'admin'),
  (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), 'accidents', 'view');
select pg_temp.act_as('u_staff_a1');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'accidents'), 'edit', '(setup) staff A1: accidents edit (seeded default)');
select pg_temp.act_as('u_manager_a1');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'accidents') || '/' || public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incidents'),
  'view/admin', '(setup) manager A1: accidents view (override), incidents admin (seeded default)');
select pg_temp.act_as('u_locadmin_a1');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'accidents') || '/' || public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incidents'),
  'edit/admin', '(setup) location admin A1: incidents admin, accidents only edit');

-- ===========================================================================
-- 1. Reporting an accident (staff A1). Marker words make any leak easy to find.
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
insert into ids values ('cs1', gen_random_uuid());
insert into ids values ('a1', pg_temp.f(pg_temp.acc_sql('loc_a1', jsonb_build_object(
  'injured_name', 'Zed Secretname', 'injured_age', 9, 'is_minor', true, 'guardian_name', 'Gail Secretguardian', 'guardian_phone', '555-0199',
  'body_parts', jsonb_build_array('head', 'wrist_right'), 'injury_types', jsonb_build_array('head_injury', 'sprain'),
  'treatment_level', 'ems_called', 'ems_called', true, 'aed_used', false, 'care_refused', false,
  'description', 'Secretdescription: hit the head on the slide ladder'), pg_temp.gid('cs1'),
  format(', p_space_id => %L, p_activity_id => %L, p_severity_id => %L, p_parties => %L', pg_temp.id('space_a1'), pg_temp.lk('org_a', 'activity', 'open_swim'),
         pg_temp.lk('org_a', 'severity', 'high'), '[{"role":"witness","name":"Wes Secretwitness"}]')))::uuid);
select isnt(pg_temp.gid('a1'), null, 'staff A1 reports an accident: a minor, head and right wrist, EMS called, one witness');
select is(pg_temp.f(pg_temp.acc_sql('loc_a1', pg_temp.det(), pg_temp.gid('cs1')))::uuid, pg_temp.gid('a1'), 'a retry with the same submission id returns the same report (nothing new written)');
select is(pg_temp.fd(format('select count(*) from public.get_accident_details(%L)', pg_temp.gid('a1'))), '42501 not allowed', 'THE GATE: the reporter cannot read the injury details back');
select results_eq(format('select kind, status, summary, space_id, incident_type_id from public.incidents where id = %L', pg_temp.gid('a1')),
  format('values (%L::text, %L::text, %L::text, %L::uuid, null::uuid)', 'accident', 'submitted', 'Fell near the pool', pg_temp.id('space_a1')),
  'the reporter reads their own report: the facts they typed in the summary, no incident type');
select is(pg_temp.cnt('incident_parties', format('incident_id = %L', pg_temp.gid('a1'))), 1::bigint, 'and the witness they named');
select pg_temp.act_as('postgres');
select results_eq(format('select injured_name, injured_age::int, is_minor, guardian_name, body_parts, injury_types, treatment_level, ems_called from public.incident_sensitive_details where incident_id = %L', pg_temp.gid('a1')),
  $$values ('Zed Secretname'::text, 9, true, 'Gail Secretguardian'::text, '{head,wrist_right}'::text[], '{head_injury,sprain}'::text[], 'ems_called'::text, true)$$,
  'the details are stored once, in incident_sensitive_details');
select is((select count(*) from public.incident_sensitive_details where incident_id = pg_temp.gid('a1')), 1::bigint, 'exactly one row for the accident');

-- ===========================================================================
-- 2. THE GATE: injury details stay restricted
-- ===========================================================================
create temp table sd (who text, aal text, expect bigint, note text);
insert into sd values
  ('u_staff_a1',    'aal2', 0,  'the reporter (accidents edit)'),
  ('u_manager_a1',  'aal2', 0,  'manager A1 with accidents view (and incidents admin)'),
  ('u_locadmin_a1', 'aal2', 0,  'an incidents admin at A1 without accidents admin'),
  ('u_staff_a2',    'aal2', 0,  'an accidents admin of another location (A2)'),
  ('u_orgadmin_b',  'aal2', 0,  'another organization''s admin'),
  ('u_staff_b1',    'aal2', 0,  'another organization''s staff'),
  ('u_noaccount',   'aal2', 0,  'signed in without an account'),
  ('u_disabled_a',  'aal2', 0,  'a disabled account at A1'),
  ('u_orgadmin_a',  'aal1', 0,  'the org admin at aal1 (no second factor yet)'),
  ('anon',          'aal2', 0,  'anon (no privilege at all)'),
  ('service_role',  'aal2', 0,  'service_role (no privilege at all)'),
  ('u_orgadmin_a',  'aal2', 1,  'ALLOWED: org admin A (accidents admin)'),
  ('u_platform',    'aal2', 1,  'ALLOWED: platform admin');
grant all on sd to public;
-- got: what get_accident_details gives (0 = refused with 42501); direct: a plain SELECT on the table (-1 = no privilege)
create temp table sd_got (who text, aal text, got bigint, rpt bigint, parties bigint, direct bigint);
grant all on sd_got to public;
do $$
declare r record;
begin
  for r in select * from sd loop
    perform pg_temp.act_as(r.who, r.aal);
    insert into sd_got values (r.who, r.aal,
      (select case when x ~ '^42501 ' then 0 when x ~ '^[0-9]+$' then x::bigint else -99 end
       from pg_temp.f(format('select count(*) from public.get_accident_details(%L)', pg_temp.gid('a1'))) x),
      pg_temp.cnt('incidents', format('id = %L', pg_temp.gid('a1'))), pg_temp.cnt('incident_parties', format('incident_id = %L', pg_temp.gid('a1'))),
      pg_temp.cnt('incident_sensitive_details'));
  end loop;
  perform pg_temp.act_as('postgres');
end $$;
select is((select g.got from sd_got g where g.who = s.who and g.aal = s.aal), s.expect,
  'injury details: ' || s.note || case when s.expect = 1 then ' reads them' else ' cannot read them' end) from sd s;
select is((select count(*) from sd_got g where g.direct <> -1), 0::bigint,
  'since 20261209000200 nobody selects incident_sensitive_details directly (the allowed readers included): only get_accident_details');
select is((select g.rpt || '/' || g.parties from sd_got g where g.who = 'u_manager_a1'), '0/0', 'manager A1 (accidents view) does not see the accident row or its witness either');
select is((select g.rpt || '/' || g.parties from sd_got g where g.who = 'u_locadmin_a1'), '0/0', 'nor does an incidents admin without accidents admin');
select is((select g.rpt || '/' || g.parties from sd_got g where g.who = 'u_staff_a2'), '0/0', 'nor an accidents admin of another location');
select is((select g.rpt || '/' || g.parties from sd_got g where g.who = 'u_orgadmin_a' and g.aal = 'aal2'), '1/1', 'the accidents admin sees the report and its witness');
select is((select g.rpt || '/' || g.parties from sd_got g where g.who = 'u_staff_a1'), '1/1', 'the reporter sees their report and its witness');
select is((select count(*) from information_schema.role_table_grants where table_schema = 'public' and table_name = 'incident_sensitive_details'
             and grantee in ('anon', 'service_role', 'PUBLIC')), 0::bigint, 'no grant at all on incident_sensitive_details to anon, service_role or PUBLIC');
select is((select string_agg(privilege_type, ',') from information_schema.role_table_grants where table_schema = 'public'
             and table_name = 'incident_sensitive_details' and grantee = 'authenticated'), null, 'authenticated: no privilege at all since 20261209000200 (reads go through get_accident_details)');

-- view level: only time, place, status
select pg_temp.act_as('u_manager_a1');
select results_eq(format('select incident_id, location_id, space_id, status from public.accident_summaries(%L)', pg_temp.id('loc_a1')),
  format('values (%L::uuid, %L::uuid, %L::uuid, %L::text)', pg_temp.gid('a1'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'submitted'),
  'manager A1 (accidents view) sees that an accident happened: when, where, status');
select is((select count(*) from public.accident_summaries(pg_temp.id('loc_a1'), now())), 0::bigint, 'p_since bounds it (nothing happened after now)');
select is((select count(*) from public.accident_summaries(pg_temp.id('loc_a1'), null, now())), 1::bigint, 'p_before bounds it');
select is(pg_temp.fd(format('select count(*) from public.accident_summaries(%L, null, null, 501)', pg_temp.id('loc_a1'))), '22023 invalid limit', 'at most 500 rows');
select is(pg_get_function_result('public.accident_summaries(uuid, timestamptz, timestamptz, integer)'::regprocedure),
  'TABLE(incident_id uuid, location_id uuid, space_id uuid, occurred_at timestamp with time zone, status text, submitted_at timestamp with time zone, events_capped boolean)',
  'accident_summaries returns ids, times, the status and events_capped (20261209000200): no summary, no names, no details');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.fd(format('select count(*) from public.accident_summaries(%L)', pg_temp.id('loc_a1'))), '42501 not allowed', 'staff A2 (nothing at A1) cannot list A1 accidents');
select is((select count(*) from public.accident_summaries(pg_temp.id('loc_a2'))), 0::bigint, 'twin: staff A2 lists A2 (none)');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.fd(format('select count(*) from public.accident_summaries(%L)', pg_temp.id('loc_a1'))), '42501 not allowed', 'org admin B cannot list A1 accidents');
select pg_temp.act_as('anon');
select is(pg_temp.fd(format('select count(*) from public.accident_summaries(%L)', pg_temp.id('loc_a1'))) ~ '^42501', true, 'anon cannot call accident_summaries');

-- ===========================================================================
-- 3. Review and notes on an accident: accidents admin only
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('a1'), 'in_review')), '42501 not allowed', 'manager A1 (incidents admin, accidents view) cannot review an accident');
select is(pg_temp.fd(format('select public.add_incident_note(%L, %L)', pg_temp.gid('a1'), 'x')), '42501 not allowed', 'nor note on one');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('a1'), 'in_review')), '42501 not allowed', 'nor can an incidents admin without accidents admin');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(format('select public.add_incident_note(%L, %L)', pg_temp.gid('a1'), 'Correction')), '42501 not allowed', 'the reporter of an accident cannot add notes');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('a1'), 'in_review')), 'ok', 'the accidents admin reviews it (an accident status change takes no note since 20261209000200)');
select is(pg_temp.fd(format('select public.add_incident_note(%L, %L)', pg_temp.gid('a1'), 'Parent says the child is fine')), 'ok', 'and adds a note');
select pg_temp.act_as('u_staff_a1');
select is((select string_agg(kind, ',' order by kind) from public.incident_history where incident_id = pg_temp.gid('a1')), 'review',
  'the reporter sees the review of their accident, not the admin''s note');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('incident_history', format('incident_id = %L', pg_temp.gid('a1'))), 0::bigint, 'the manager (accidents view) sees no history');
select is((select status from public.accident_summaries(pg_temp.id('loc_a1'))), 'in_review', 'but the summary shows the new status');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 4. Events, notifications, audit: no injury detail anywhere
-- ===========================================================================
select results_eq(format('select type, entity_table from public.outbox_events where payload ->> %L = %L order by type', 'incident_id', pg_temp.gid('a1')),
  $$values ('accident.reviewed'::text, 'incident_history'::text), ('accident.submitted', 'incidents')$$, 'accident.submitted and accident.reviewed were emitted, once each');
select is((select count(*) from public.outbox_events e where e.type like 'accident.%'
             and (select array_agg(k order by k) from jsonb_object_keys(e.payload) k) <> array['incident_id', 'location_id']), 0::bigint,
  'every accident event carries incident_id and location_id only');
select is((select count(*) from public.outbox_events where type like 'incident.%' and payload ->> 'incident_id' = pg_temp.gid('a1')::text), 0::bigint,
  'an accident never emits an incident.* event');
select is((select count(*) from public.outbox_events where payload::text ~* 'secret|slide ladder|555-0199|head_injury|ems'), 0::bigint,
  'no name, phone, body part, injury or treatment in any event');
-- Test-only grant (rolled back with the test): since 20261221000100 service_role has no table privilege (580), but the
-- assertions below read rows while acting as the worker. Every function service_role can run is
-- SECURITY DEFINER (580), so this grant cannot make a worker call pass that would fail for real.
select pg_temp.act_as('postgres');
grant select on public.outbox_events to service_role;
select pg_temp.act_as('service_role');
select is((select count(*) from public.outbox_events e, public.worker_incident_for_event(e.id) w
           where e.type = 'accident.submitted' and e.payload ->> 'incident_id' = pg_temp.gid('a1')::text
             and to_jsonb(w)::text ~* 'secret|slide|head|ems|fell near'), 0::bigint,
  'the worker read of the event has no summary or detail (what a notification is built from)');
select is(pg_get_function_result('public.worker_incident_for_event(uuid)'::regprocedure),
  'TABLE(incident_id uuid, kind text, organization_id uuid, location_id uuid, location_name text, location_timezone text, space_id uuid, space_name text, occurred_at timestamp with time zone, status text)',
  'worker_incident_for_event returns where, when and the status only');
select bag_eq(format('select person_id, reason from public.worker_incident_event_recipients((select id from public.outbox_events where type = %L and payload ->> %L = %L))',
  'accident.submitted', 'incident_id', pg_temp.gid('a1')),
  format('values (%L::uuid, %L::text)', pg_temp.id('p_orgadmin_a'), 'accident_submitted'),
  'accident.submitted notifies the accidents admins at A1 (org admin A), never the manager with view, the incidents-only admin or staff');
select is((select count(*) from public.worker_incident_event_recipients((select id from public.outbox_events where type = 'accident.reviewed' and payload ->> 'incident_id' = pg_temp.gid('a1')::text))),
  0::bigint, 'accident.reviewed notifies the other accidents admins; the one who reviewed (the only one here) is left out');
select pg_temp.act_as('postgres');
select is((select count(*) from public.notifications where (title || ' ' || coalesce(body, ''))::text ~* 'secret|slide ladder'), 0::bigint, 'no notification carries a detail');
select is((select count(*) from public.audit_log where table_name = 'incident_sensitive_details' and action = 'insert' and row_id is not null), 1::bigint,
  'the details insert is in the audit log once');
select is((select count(*) from public.audit_log a, jsonb_each(a.new_row) c
           where a.table_name = 'incident_sensitive_details' and c.key not in ('id', 'organization_id', 'location_id', 'incident_id', 'incident_kind', 'created_at', 'updated_at')
             and c.value not in ('"[redacted]"'::jsonb, 'null'::jsonb)), 0::bigint,
  'audit: every detail column that has a value is [redacted] (only ids and timestamps are readable)');
select is((select count(*) from public.audit_log a, jsonb_each(a.new_row) c where a.table_name = 'incident_sensitive_details'
             and c.key not in ('id', 'organization_id', 'location_id', 'incident_id', 'incident_kind', 'created_at', 'updated_at')), 16::bigint,
  'audit: all 16 detail columns are in the row (13 redacted here, the 3 staff-injury columns null)');
select is((select count(*) from public.audit_log where coalesce(new_row, '{}')::text || coalesce(old_row, '{}')::text ~* 'secret|slide ladder|555-0199'), 0::bigint,
  'no name, guardian, phone or description anywhere in the audit log (summary and witness names are redacted too)');
select is((select 'incident_sensitive_details' = any (private.audit_hidden_tables())), true, 'incident_sensitive_details is on the hidden audit list');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('audit_log', $$table_name = 'incident_sensitive_details'$$), 0::bigint,
  'no tenant reads the audit rows of injury details, not even an org admin (which columns are null would tell whether the person is a minor or staff)');
select cmp_ok(pg_temp.cnt('audit_log', $$table_name = 'incidents'$$), '>', 0::bigint, 'twin: the org admin reads the audit rows of the report itself');
select is(pg_temp.cnt('audit_log', $$(new_row::text ~* 'secret')$$), 0::bigint, 'and nothing of what was typed');
select pg_temp.act_as('u_platform');
select is(pg_temp.cnt('audit_log', $$table_name = 'incident_sensitive_details'$$), 0::bigint, 'nor does a platform admin');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 5. Input checks: refusals name the field, never the value
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
create temp table bad (n int, patch jsonb, expect text);
grant all on bad to public;
insert into bad values
  (1,  '{"injured_name":"  "}', 'injured_name: 1 to 200 characters'),
  (2,  '{"injured_age":121}', 'injured_age: a whole number from 0 to 120'),
  (3,  '{"injured_age":12.5}', 'injured_age: a whole number from 0 to 120'),
  (4,  '{"injured_age":12}', 'is_minor: does not match injured_age'),
  (5,  '{"injured_age":12,"is_minor":true}', 'guardian_name, guardian_phone: required for a minor'),
  (6,  '{"body_parts":[]}', 'body_parts: 1 or more distinct body parts from the list'),
  (7,  '{"body_parts":["tail"]}', 'body_parts: 1 or more distinct body parts from the list'),
  (8,  '{"body_parts":["knee_left","knee_left"]}', 'body_parts: 1 or more distinct body parts from the list'),
  (9,  '{"injury_types":["broken_heart"]}', 'injury_types: 1 or more distinct injury types from the list'),
  (10, '{"treatment_level":"surgery"}', 'treatment_level: one of the levels'),
  (11, '{"treatment_level":"ems_called"}', 'ems_called: must be true when EMS was called'),
  (12, '{"description":""}', 'description: 1 to 4000 characters'),
  (13, '{"lost_time":true}', 'employee_person_id, reported_to_supervisor_at, lost_time: only for a staff injury'),
  (14, '{"is_staff_injury":true,"reported_to_supervisor_at":"yesterday"}', 'reported_to_supervisor_at: a date and time'),
  (15, '{"Secretkey":"Secretvalue"}', 'unknown property'),
  (16, '{"is_minor":"no"}', 'is_minor: true or false');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(b.patch), gen_random_uuid())), '22023 some injury details are not valid [' || b.expect || ']',
  'details check ' || b.n || ': ' || b.expect) from bad b order by b.n;
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det('{"injured_name":"Secretname","injured_age":500}'), gen_random_uuid())) ~* 'secret', false,
  'a refusal never echoes a value');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(jsonb_build_object('is_staff_injury', true, 'employee_person_id', pg_temp.id('p_staff_b1'))), gen_random_uuid())),
  '22023 some injury details are not valid [employee_person_id: unknown person]', 'the injured employee must be a person of the organization');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', null, gen_random_uuid())), '22023 an accident needs the injury details', 'details are required');
select is(pg_temp.fd(format('select public.submit_accident(%L, now(), %L, %L, gen_random_uuid())', pg_temp.id('loc_a1'), '  ', pg_temp.det())),
  '22023 a summary needs 1 to 4000 characters', 'a summary is required');
insert into ids values ('a_staff', pg_temp.f(pg_temp.acc_sql('loc_a1', pg_temp.det(jsonb_build_object('injured_name', 'Sam StaffA1', 'is_staff_injury', true,
  'employee_person_id', pg_temp.id('p_staff_a1'), 'reported_to_supervisor_at', to_char(date_trunc('minute', now() - interval '1 hour') at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), 'lost_time', true)), gen_random_uuid()))::uuid);
select isnt(pg_temp.gid('a_staff'), null, 'a staff injury with the workers'' comp fields');
select pg_temp.act_as('postgres');
select results_eq(format('select is_staff_injury, employee_person_id, reported_to_supervisor_at, lost_time from public.incident_sensitive_details where incident_id = %L', pg_temp.gid('a_staff')),
  format('values (true, %L::uuid, %L::timestamptz, true)', pg_temp.id('p_staff_a1'), to_char(date_trunc('minute', now() - interval '1 hour') at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')), 'stored with the details');
select is((select count(*) from public.incidents where reported_by_person_id = pg_temp.id('p_staff_a1')), 2::bigint, 'the refused submissions wrote nothing (two accidents only)');

-- who may report an accident
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid())), '42501 not allowed', 'manager A1 (accidents view) cannot report an accident');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid())), '42501 not allowed', 'staff B1 cannot report at A1');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid())), '42501 not allowed', 'staff A2 cannot report at A1');
select pg_temp.act_as('postgres');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'accidents', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid())), '42501 not allowed', 'accidents off at A1: staff A1 cannot report there');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select count(*) from public.get_accident_details(%L)', pg_temp.gid('a1'))), '42501 not allowed', 'and even the org admin reads no A1 details while it is off');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1') and module_key = 'accidents';
select pg_temp.fill('accident_submit', 'u_staff_a1');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid())), 'PT429 slow down', 'accidents have their own tighter write limit (accident_submit, 10 per 10 minutes)');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 6. The table itself: one per accident, append-only, consistent
-- ===========================================================================
select is(pg_temp.fd(format('update public.incident_sensitive_details set description = %L where incident_id = %L', 'x', pg_temp.gid('a1'))),
  '42501 incident_sensitive_details is append-only (UPDATE blocked)', 'details never change, not even for the owner');
select is(pg_temp.fd(format('delete from public.incident_sensitive_details where incident_id = %L', pg_temp.gid('a1'))),
  '42501 incident_sensitive_details is append-only (DELETE blocked)', 'and are never deleted on their own');
select is(pg_temp.f(format('insert into public.incident_sensitive_details (organization_id, location_id, incident_id, injured_name, is_minor, body_parts, injury_types, treatment_level, description) values (%L, %L, %L, %L, false, %L, %L, %L, %L)',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('a1'), 'N', '{head}', '{cut}', 'none', 'd')) ~ '^23505', true, 'at most one row per accident');
select is(pg_temp.f(format('insert into public.incident_sensitive_details (organization_id, location_id, incident_id, injured_name, is_minor, body_parts, injury_types, treatment_level, description) values (%L, %L, %L, %L, true, %L, %L, %L, %L)',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), gen_random_uuid(), 'N', '{head}', '{cut}', 'none', 'd')),
  '23514 new row for relation "incident_sensitive_details" violates check constraint "incident_sensitive_details_minor_guardian"', 'a minor needs a guardian (CHECK)');
select is(pg_temp.f(format('insert into public.incident_sensitive_details (organization_id, location_id, incident_id, injured_name, is_minor, body_parts, injury_types, treatment_level, description) values (%L, %L, %L, %L, false, %L, %L, %L, %L)',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), gen_random_uuid(), 'N', '{elbow}', '{cut}', 'none', 'd')) ~ 'incident_sensitive_details_body_parts_check', true, 'body parts come from the fixed list, with left / right (CHECK)');
-- an accident without details cannot commit (deferred check, forced here)
select is(pg_temp.f(format($q$do $d$ begin
  insert into public.incidents (id, organization_id, location_id, kind, occurred_at, reported_by_person_id, summary, client_submission_id)
  values (%L, %L, %L, 'accident', now(), %L, 'no details', gen_random_uuid());
  set constraints public.incidents_accident_details immediate;
end $d$$q$, gen_random_uuid(), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'))), '23514 an accident needs its injury details',
  'an accident always has its injury details (checked at commit)');
set constraints public.incidents_accident_details deferred;
select is(pg_temp.f(format('insert into public.incidents (organization_id, location_id, kind, occurred_at, reported_by_person_id, incident_type_id, summary, client_submission_id) values (%L, %L, %L, now(), %L, %L, %L, gen_random_uuid())',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'accident', pg_temp.id('p_staff_a1'), pg_temp.lk('org_a', 'incident_type', 'theft'), 'x')),
  '23514 new row for relation "incidents" violates check constraint "incidents_accident_has_no_type"', 'an accident has no incident type (CHECK)');

select * from finish();
rollback;
