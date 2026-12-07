-- Phase 4b review fixes (20261209000200): one block per finding, each with its deny tests and an allowed twin.
--   M1  an accident's status change takes no note; its reporter never reads a body on its history
--   M2  per-person hourly limits (incidents 6, accidents 3); events_capped is visible in accident_summaries
--   M3  managers report accidents (seeded edit); L1: summaries show every accident at the location to staff and managers
--   M4  injury details only through get_accident_details, one audit "view" row per call, 42501 and no row otherwise
--   L2  audit rows of an accident's report, people and history: accidents admins only
--   L3  reported_to_supervisor_at bounds; injured_age 17.0 accepted, 17.5 refused
--   L4  at most 10 review events per report per hour; the status change always saves
--   and the two new messages of transition_incident.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(84);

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

-- Helpers for this file (owner rights where they read what a tenant cannot).
-- reset_limits: start a fresh window for every per-person write limit (owner only).
create function pg_temp.reset_limits() returns void language sql as $$ delete from private.rate_limit_counters where bucket like 'write.%' $$;
-- views: audit rows that record a read of injury details (owner rights, so a test can count them while acting as anyone).
create function pg_temp.views() returns bigint language sql stable security definer set search_path = '' as $$
  select count(*) from public.audit_log where action = 'view' $$;
-- audit_of: audit rows of a report, its people and its history, as visible to the current role.
create function pg_temp.audit_of(p_id uuid) returns bigint language sql stable as $$
  select count(*) from public.audit_log a
  where a.table_schema = 'public'
    and ((a.table_name = 'incidents' and a.row_id = p_id::text)
         or (a.table_name in ('incident_history', 'incident_parties')
             and coalesce(a.new_row ->> 'incident_id', a.old_row ->> 'incident_id') = p_id::text)) $$;
grant execute on function pg_temp.views(), pg_temp.audit_of(uuid) to public;

-- Setup (owner): staff A2 is an accidents admin of ANOTHER location (A2); manager A1 may read the audit log at A1.
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a2'), pg_temp.id('loc_a2'), 'accidents', 'admin'),
  (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), 'audit_log', 'view');

-- ===========================================================================
-- 0. Catalog
-- ===========================================================================
select is((select p.prosecdef and p.proconfig @> array['search_path=""'] from pg_proc p where p.oid = 'public.get_accident_details(uuid)'::regprocedure), true,
  'get_accident_details is SECURITY DEFINER with an empty search_path');
select is(has_function_privilege('anon', 'public.get_accident_details(uuid)', 'execute') || '/' || has_function_privilege('service_role', 'public.get_accident_details(uuid)', 'execute')
          || '/' || has_function_privilege('authenticated', 'public.get_accident_details(uuid)', 'execute'), 'false/false/true',
  'get_accident_details: authenticated only (not anon, not service_role)');
select is((select count(*) from information_schema.role_table_grants where table_schema = 'public' and table_name = 'incident_sensitive_details'
             and grantee in ('anon', 'authenticated', 'service_role', 'PUBLIC')), 0::bigint,
  'M4: no API role has any privilege on incident_sensitive_details');
select is((select pg_get_constraintdef(k.oid) ~ '''view''' from pg_constraint k where k.conname = 'audit_log_action_check'), true, 'audit_log.action allows view');
select is(to_regprocedure('private.can_read_incident_history(uuid,text,uuid)') is null and to_regprocedure('private.can_read_incident_history(uuid,text,uuid,boolean)') is not null, true,
  'the history policy helper takes "has a body" (the 3-argument version is gone)');

-- ===========================================================================
-- M3: managers report accidents
-- ===========================================================================
select is((select d.level::text from public.role_default_permissions d join public.roles r on r.id = d.role_id
           where r.organization_id is null and r.key = 'manager' and d.module_key = 'accidents'), 'edit', 'M3: the seeded manager default for accidents is edit');
select pg_temp.act_as('u_manager_a1');
select is(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'accidents'), 'edit', 'M3: manager A1 holds accidents edit at A1');
insert into ids values ('a_mgr', pg_temp.f(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid()))::uuid);
select isnt(pg_temp.gid('a_mgr'), null, 'M3: manager A1 reports an accident');
select is(pg_temp.fd(format('select count(*) from public.get_accident_details(%L)', pg_temp.gid('a_mgr'))), '42501 not allowed',
  'M3: but cannot read the injury details, not even of their own report');

-- staff A1 reports an accident and an incident (one witness each)
select pg_temp.act_as('u_staff_a1');
insert into ids values ('cs_a1', gen_random_uuid());
insert into ids values ('a1', pg_temp.f(pg_temp.acc_sql('loc_a1', pg_temp.det(), pg_temp.gid('cs_a1'), format(', p_parties => %L', '[{"role":"witness","name":"Wes Witness"}]')))::uuid);
insert into ids values ('i1', pg_temp.f(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'A bag went missing', gen_random_uuid(), format(', p_parties => %L', '[{"role":"witness","name":"Ina Witness"}]')))::uuid);
select is(pg_temp.gid('a1') is not null and pg_temp.gid('i1') is not null, true, '(setup) staff A1 reports an accident and an incident');

-- ===========================================================================
-- M1: no admin note reaches the reporter of an accident
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L, %L)', pg_temp.gid('a1'), 'in_review', 'Secretreview: called the parent')),
  '22023 an accident status change has no note: add a note instead', 'M1: a status change of an accident refuses a note');
select pg_temp.act_as('postgres');
select is((select i.status || '/' || (select count(*) from public.incident_history h where h.incident_id = i.id) from public.incidents i where i.id = pg_temp.gid('a1')),
  'submitted/0', 'M1: the refused change wrote nothing');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L, %L)', pg_temp.gid('a1'), 'in_review', '   ')), 'ok', 'M1 twin: a blank note counts as none');
select is(pg_temp.fd(format('select public.add_incident_note(%L, %L)', pg_temp.gid('a1'), 'Secretnote: called the parent')), 'ok', 'M1 twin: the admin writes the commentary as a note');
select pg_temp.act_as('postgres');
select is(pg_temp.fd(format('insert into public.incident_history (organization_id, location_id, incident_id, kind, from_status, to_status, body) values (%L, %L, %L, %L, %L, %L, %L)',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('a1'), 'status_change', 'in_review', 'resolved', 'Secretbody')),
  '23514 an accident status change has no note: add a note instead', 'M1: even the owner cannot store a body on a status row of an accident (trigger)');
-- A row the trigger never saw (replica role skips triggers) still never reaches the reporter: the policy hides it.
set session_replication_role = replica;
insert into public.incident_history (organization_id, location_id, incident_id, kind, from_status, to_status, body)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('a1'), 'status_change', 'in_review', 'resolved', 'Secretbody');
set session_replication_role = origin;
select pg_temp.act_as('u_staff_a1');
select is((select string_agg(kind, ',' order by kind) from public.incident_history where incident_id = pg_temp.gid('a1')), 'review',
  'M1: the reporter of an accident reads its review only: not the note, not a status row with a body');
select is((select count(*) from public.incident_history where body is not null), 0::bigint, 'M1: the reporter reads no history body at all');
select pg_temp.act_as('u_orgadmin_a');
select is((select string_agg(kind || ':' || (body is not null)::text, ',' order by kind) from public.incident_history where incident_id = pg_temp.gid('a1')),
  'note:true,review:false,status_change:true', 'M1 twin: the accidents admin reads every row, bodies included');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L, %L)', pg_temp.gid('i1'), 'in_review', 'Reviewed: CCTV checked')), 'ok',
  'M1 twin: a status change of an incident still takes a note');
select pg_temp.act_as('u_staff_a1');
select is((select body from public.incident_history where incident_id = pg_temp.gid('i1') and kind = 'review'), 'Reviewed: CCTV checked',
  'M1 twin: and the reporter of the incident reads it');

-- Messages
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'in_review')), '22023 the report already has that status', 'message: the report already has that status');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L, %L)', pg_temp.gid('i1'), 'resolved', repeat('n', 2001))),
  '22023 a note can have at most 2,000 characters', 'message: a note can have at most 2,000 characters');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L, %L)', pg_temp.gid('i1'), 'resolved', repeat('n', 2000))), 'ok', 'twin: 2,000 characters are fine');

-- ===========================================================================
-- M4: the audited read of injury details
-- ===========================================================================
create temp table v0 as select pg_temp.views() as n;
grant all on v0 to public;
select pg_temp.act_as('u_orgadmin_a');
select results_eq(format('select injured_name, injured_age::int, body_parts from public.get_accident_details(%L)', pg_temp.gid('a1')),
  $$values ('Pat Doe'::text, 34, '{knee_left}'::text[])$$, 'M4: org admin A (accidents admin, aal2) reads the details');
select is((select count(*) from public.get_accident_details(pg_temp.gid('a1'))), 1::bigint, 'M4: and again');
select is(pg_temp.cnt('incident_sensitive_details'), -1::bigint, 'M4: but never with a plain SELECT');
select pg_temp.act_as('postgres');
select is(pg_temp.views() - (select n from v0), 2::bigint, 'M4: one viewed record per call (two calls, two rows)');
select results_eq(format('select table_name, row_id, actor_person_id, actor_user_id, location_id, actor_role, new_row, old_row is null, changed_columns is null from public.audit_log where action = %L order by id desc limit 1', 'view'),
  format('values (%L::text, %L::text, %L::uuid, %L::uuid, %L::uuid, %L::text, %L::jsonb, true, true)', 'incidents', pg_temp.gid('a1'), pg_temp.id('p_orgadmin_a'),
         pg_temp.id('u_orgadmin_a'), pg_temp.id('loc_a1'), 'authenticated', '{"kind":"accident","viewed":"incident_sensitive_details"}'),
  'M4: the record says who, when and which report, and nothing of the details');
select is((select count(*) from public.audit_log where action = 'view' and coalesce(new_row::text, '') ~* 'pat|knee|bruise|first_aid'), 0::bigint, 'M4: no value in any viewed record');
select pg_temp.act_as('u_locadmin_a1');
select is((select count(*) from public.get_accident_details(pg_temp.gid('a1'))), 1::bigint, 'M4: the location admin of A1 (accidents admin there) reads them');
select pg_temp.act_as('u_platform');
select is((select count(*) from public.get_accident_details(pg_temp.gid('a1'))), 1::bigint, 'M4: a platform admin reads them');
select pg_temp.act_as('postgres');
select is((select actor_person_id is null from public.audit_log where action = 'view' order by id desc limit 1), true, 'M4: recorded too (no person in the organization)');
select is(pg_temp.views() - (select n from v0), 4::bigint, 'M4: four reads, four records');

create temp table gd (who text, aal text, target text, note text);
insert into gd values
  ('u_staff_a1',   'aal2', 'a1',      'the reporter'),
  ('u_manager_a1', 'aal2', 'a1',      'manager A1 (accidents edit)'),
  ('u_staff_a2',   'aal2', 'a1',      'an accidents admin of another location (A2)'),
  ('u_orgadmin_b', 'aal2', 'a1',      'another organization''s admin'),
  ('u_orgadmin_a', 'aal1', 'a1',      'the org admin at aal1'),
  ('u_platform',   'aal1', 'a1',      'a platform admin at aal1'),
  ('u_noaccount',  'aal2', 'a1',      'signed in without an account'),
  ('u_disabled_a', 'aal2', 'a1',      'a disabled account at A1'),
  ('u_orgadmin_a', 'aal2', 'i1',      'org admin A asking for an incident (not an accident)'),
  ('u_orgadmin_a', 'aal2', 'unknown', 'org admin A asking for an unknown id'),
  ('anon',         'aal2', 'a1',      'anon'),
  ('service_role', 'aal2', 'a1',      'service_role');
grant all on gd to public;
create temp table gd_got (who text, aal text, target text, got text);
grant all on gd_got to public;
do $$
declare r record;
begin
  for r in select * from gd loop
    perform pg_temp.act_as(r.who, r.aal);
    insert into gd_got values (r.who, r.aal, r.target, pg_temp.fd(format('select count(*) from public.get_accident_details(%L)',
      coalesce(pg_temp.gid(r.target), gen_random_uuid()))));
  end loop;
  perform pg_temp.act_as('postgres');
end $$;
select matches((select g.got from gd_got g where g.who = d.who and g.aal = d.aal and g.target = d.target), '^42501 ', 'M4 deny: ' || d.note || ' gets 42501')
from gd d order by d.who, d.aal, d.target;
select is(pg_temp.views() - (select n from v0), 4::bigint, 'M4 deny: no refused call wrote a record');

-- ===========================================================================
-- M2: per-person hourly limits below the location caps
-- ===========================================================================
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid())), 'ok', 'M2: accident ' || n || ' of 3 this hour') from generate_series(1, 3) n;
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid())), 'PT429 slow down', 'M2: the 4th accident in an hour is refused (accident_hourly 3/h)');
select is(pg_temp.f(pg_temp.acc_sql('loc_a1', pg_temp.det(), pg_temp.gid('cs_a1')))::uuid, pg_temp.gid('a1'), 'M2 twin: a retry of an earlier report still answers (replay comes first)');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid())), 'ok', 'M2: incident ' || n || ' of 6 this hour') from generate_series(1, 6) n;
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid())), 'PT429 slow down', 'M2: the 7th incident in an hour is refused (incident_hourly 6/h)');
select pg_temp.act_as('postgres');
select is((select count(*) from public.incidents where reported_by_person_id = pg_temp.id('p_staff_a1') and created_at = now()), 11::bigint,
  'M2: the refused ones wrote nothing (a1, i1, 3 accidents and 6 incidents)');
select is((select string_agg(action || ' ' || max_hits || '/' || window_seconds, ', ' order by action) from private.write_limits() where action like '%hourly'),
  'accident_hourly 3/3600, incident_hourly 6/3600', 'M2: the two hourly limits');

-- events_capped stays visible
select pg_temp.fill_loc('incidents.accident_submitted', 'loc_a1', 30);
select pg_temp.act_as('u_manager_a1');
insert into ids values ('a_capped', pg_temp.f(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select is((select i.events_capped::text || '/' || (select count(*) from public.outbox_events e where e.payload ->> 'incident_id' = i.id::text)
           from public.incidents i where i.id = pg_temp.gid('a_capped')), 'true/0', '(setup) over the location cap: saved with events_capped, no event');
select pg_temp.act_as('u_manager_a1');
select is((select events_capped from public.accident_summaries(pg_temp.id('loc_a1')) where incident_id = pg_temp.gid('a_capped')), true,
  'M2: accident_summaries shows that the alert of that report was held back');
select is((select events_capped from public.accident_summaries(pg_temp.id('loc_a1')) where incident_id = pg_temp.gid('a1')), false, 'M2 twin: and not for one whose alert went out');

-- L1: summaries show every accident at the location to staff and managers there (intended)
select pg_temp.act_as('u_staff_a1');
select is((select count(*) from public.accident_summaries(pg_temp.id('loc_a1')) where incident_id in (pg_temp.gid('a_mgr'), pg_temp.gid('a_capped'))), 2::bigint,
  'L1: staff A1 sees that the manager''s accidents happened (time, place, status)');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.fd(format('select count(*) from public.accident_summaries(%L)', pg_temp.id('loc_a1'))), '42501 not allowed', 'L1 deny: staff of another location do not');

-- ===========================================================================
-- L2: audit rows of an accident are for accidents admins
-- ===========================================================================
select pg_temp.act_as('postgres');
create temp table au as select pg_temp.audit_of(pg_temp.gid('a1')) as acc, pg_temp.audit_of(pg_temp.gid('i1')) as inc;
grant all on au to public;
select is((select acc > 0 and inc > 0 from au), true, '(non-vacuity) the accident and the incident both have audit rows');
select pg_temp.act_as('u_manager_a1');
select is(public.has_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'audit_log', 'view'), true, '(setup) manager A1 may read the audit log at A1');
select is(pg_temp.audit_of(pg_temp.gid('a1')), 0::bigint, 'L2: manager A1 (audit_log view, accidents edit) reads no audit row of the accident, its witness or its history');
select is((select count(*) from public.audit_log where action = 'view'), 0::bigint, 'L2: nor the records of who read its details');
select is(pg_temp.audit_of(pg_temp.gid('i1')), (select inc from au), 'L2 twin: but every audit row of the incident');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.audit_of(pg_temp.gid('a1')), (select acc from au), 'L2 twin: org admin A (accidents admin) reads all of the accident''s audit rows');
select cmp_ok((select count(*) from public.audit_log where action = 'view'), '>', 0::bigint, 'L2 twin: and the viewed records');
select pg_temp.act_as('u_platform');
select is(pg_temp.audit_of(pg_temp.gid('a1')), (select acc from au), 'L2 twin: so does a platform admin');

-- ===========================================================================
-- L3: input bounds
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(jsonb_build_object('is_staff_injury', true, 'reported_to_supervisor_at', now() - interval '2 days')), gen_random_uuid())),
  '22023 some injury details are not valid [reported_to_supervisor_at: between a day before it happened and now]', 'L3: told to a supervisor two days before it happened is refused');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(jsonb_build_object('is_staff_injury', true, 'reported_to_supervisor_at', now() + interval '1 hour')), gen_random_uuid())),
  '22023 some injury details are not valid [reported_to_supervisor_at: between a day before it happened and now]', 'L3: told to a supervisor in the future is refused');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det(jsonb_build_object('is_staff_injury', true, 'reported_to_supervisor_at', now() - interval '12 hours')), gen_random_uuid())),
  'ok', 'L3 twin: half a day before it happened is fine (a staff member mentioned it before the report)');
select is(pg_temp.fd(pg_temp.acc_sql('loc_a1', pg_temp.det('{"injured_age":17.5,"is_minor":true,"guardian_name":"G","guardian_phone":"1"}'), gen_random_uuid())),
  '22023 some injury details are not valid [injured_age: a whole number from 0 to 120]', 'L3: an age of 17.5 is refused, naming the field');
insert into ids values ('a_age', pg_temp.f(pg_temp.acc_sql('loc_a1', pg_temp.det('{"injured_age":17.0,"is_minor":true,"guardian_name":"G","guardian_phone":"1"}'), gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select is((select injured_age::int from public.incident_sensitive_details where incident_id = pg_temp.gid('a_age')), 17, 'L3: an age of 17.0 is accepted and stored as 17');

-- ===========================================================================
-- L4: at most 10 review events per report per hour
-- ===========================================================================
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
insert into ids values ('i2', pg_temp.f(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'Churn', gen_random_uuid()))::uuid);
create temp table churn (n int, got text);
grant all on churn to public;
select pg_temp.act_as('u_orgadmin_a');
do $$
begin
  for n in 1 .. 12 loop
    insert into churn values (n, pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i2'),
      case when n % 2 = 1 then 'in_review' else 'resolved' end)));
  end loop;
end $$;
select is((select count(*) from churn where got = 'ok'), 12::bigint, 'L4: twelve status changes in an hour all save');
select pg_temp.act_as('postgres');
select is((select count(*) from public.incident_history where incident_id = pg_temp.gid('i2')), 12::bigint, 'L4: twelve history rows');
select is((select count(*) from public.outbox_events where type = 'incident.reviewed' and payload ->> 'incident_id' = pg_temp.gid('i2')::text), 10::bigint,
  'L4: but only ten incident.reviewed events');
select is((select status from public.incidents where id = pg_temp.gid('i2')), 'resolved', 'L4: the last change is the status');
select is((select count(*) from public.outbox_events where type = 'incident.reviewed' and payload ->> 'incident_id' = pg_temp.gid('i1')::text), 2::bigint,
  'L4 twin: another report keeps its own count (i1: two changes, two events)');
select is((select count(*) from public.outbox_events where type = 'accident.reviewed' and payload ->> 'incident_id' = pg_temp.gid('a1')::text), 1::bigint,
  'L4 twin: an accident''s review emits accident.reviewed as before');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
