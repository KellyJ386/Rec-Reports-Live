-- Phase 4b (20261209000100): incidents. The default choices and the choice RPCs, submit_incident (input, retries,
-- refusals, write limit, module switch), reads by level and location, review / status changes / notes and their
-- events, immutability and append-only rows, audit redaction, and no link to maintenance.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(156);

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
-- 1. Choices (incident_lookups): seeded defaults, reads, the admin RPCs
-- ===========================================================================
select results_eq($$select kind, count(*) from public.incident_lookups where organization_id = pg_temp.id('org_a') group by kind order by kind$$,
  $$values ('activity'::text, 10::bigint), ('incident_type', 6::bigint), ('severity', 4::bigint)$$,
  'a new organization gets the default choices: 6 incident types, 4 severities, 10 activities');
select is((select string_agg(label, ', ' order by sort_order) from public.incident_lookups where organization_id = pg_temp.id('org_b') and kind = 'severity'),
  'Low, Medium, High, Critical', 'org B too (severities in order)');
select is((select string_agg(key, ',' order by sort_order) from public.incident_lookups where organization_id = pg_temp.id('org_a') and kind = 'incident_type'),
  'property_damage,disruptive_behavior,theft,security_concern,facility_problem,other', 'the incident types are injury-free');
insert into public.organizations (id, name, slug) values (pg_temp.id('org_c'), 'Test Org C', 'test-org-c');
select is((select count(*) from public.incident_lookups where organization_id = pg_temp.id('org_c')), 20::bigint, 'an organization created later gets the 20 defaults (bootstrap trigger)');

select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('incident_lookups', format('organization_id = %L', pg_temp.id('org_a'))), 20::bigint, 'staff A1 reads the choices of org A (configuration)');
select is(pg_temp.cnt('incident_lookups', format('organization_id <> %L', pg_temp.id('org_a'))), 0::bigint, 'and none of another organization');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.cnt('incident_lookups'), 0::bigint, 'signed in without an account: no choices');
select pg_temp.act_as('anon');
select is(pg_temp.cnt('incident_lookups'), -1::bigint, 'anon: no privilege');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('incident_lookups'), -1::bigint, 'service_role: no privilege on incident_lookups');

-- save: incidents admin at organization scope only
select pg_temp.act_as('u_orgadmin_a');
insert into ids values ('lk1', pg_temp.f(format('select public.save_incident_lookup(%L, %L, %L)', pg_temp.id('org_a'), 'incident_type', 'Lost item'))::uuid);
select results_eq(format('select key, label, sort_order from public.incident_lookups where id = %L', pg_temp.gid('lk1')),
  $$values ('lost_item'::text, 'Lost item'::text, 110)$$, 'org admin adds "Lost item": key from the label, placed last');
select is(pg_temp.fd(format('select public.save_incident_lookup(%L, %L, %L)', pg_temp.id('org_a'), 'incident_type', 'LOST ITEM')),
  '22023 a choice with that label already exists', 'the same label (any case) is refused');
insert into ids values ('lk2', pg_temp.f(format('select public.save_incident_lookup(%L, %L, %L, 5)', pg_temp.id('org_a'), 'incident_type', 'Lost item!'))::uuid);
select results_eq(format('select key, sort_order from public.incident_lookups where id = %L', pg_temp.gid('lk2')),
  $$values ('lost_item_2'::text, 5)$$, 'a label that makes the same key gets a numbered key; an explicit order is kept');
insert into ids values ('lk3', pg_temp.f(format('select public.save_incident_lookup(%L, %L, %L)', pg_temp.id('org_a'), 'activity', '2nd floor track'))::uuid);
select is((select key from public.incident_lookups where id = pg_temp.gid('lk3')), 'c_2nd_floor_track', 'a key always starts with a letter');
select is(pg_temp.fd(format('select public.save_incident_lookup(%L, %L, %L)', pg_temp.id('org_a'), 'location', 'X')), '22023 invalid kind', 'unknown kind');
select is(pg_temp.fd(format('select public.save_incident_lookup(%L, %L, %L)', pg_temp.id('org_a'), 'activity', '   ')), '22023 a label needs 1 to 100 characters', 'blank label');
select is(pg_temp.fd(format('select public.save_incident_lookup(%L, %L, %L, -1)', pg_temp.id('org_a'), 'activity', 'Diving')), '22023 invalid order', 'negative order');
select is(pg_temp.fd(format('select public.save_incident_lookup(%L, null, %L, null, %L)', pg_temp.id('org_a'), 'Lost property', pg_temp.gid('lk1'))), 'ok', 'rename');
select is((select key || ' ' || label from public.incident_lookups where id = pg_temp.gid('lk1')), 'lost_item Lost property', 'the key stays, the label changes');
select is(pg_temp.fd(format('select public.save_incident_lookup(%L, %L, %L, null, %L)', pg_temp.id('org_a'), 'severity', 'Lost property', pg_temp.gid('lk1'))),
  '22023 the kind of a choice cannot change', 'the kind cannot change');
select is(pg_temp.fd(format('select public.save_incident_lookup(%L, null, %L, null, %L)', pg_temp.id('org_b'), 'Hijack', pg_temp.gid('lk1'))), '42501 not allowed', 'naming another organization: not allowed');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd(format('select public.save_incident_lookup(%L, %L, %L)', pg_temp.id('org_a'), 'activity', 'Diving')), '42501 not allowed', 'a location admin (incidents admin at A1 only) cannot add choices');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd(format('select public.save_incident_lookup(%L, null, %L, null, %L)', pg_temp.id('org_a'), 'X', pg_temp.gid('lk1'))), '42501 not allowed', 'nor can a manager rename one');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(format('select public.archive_incident_lookup(%L)', pg_temp.gid('lk1'))), '42501 not allowed', 'nor can staff archive one');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.fd(format('select public.archive_incident_lookup(%L)', pg_temp.gid('lk1'))), '42501 not allowed', 'org admin B cannot archive an org A choice');
select is(pg_temp.fd(format('select public.reorder_incident_lookups(%L, %L, %L)', pg_temp.id('org_a'), 'severity', '{}')), '42501 not allowed', 'nor reorder org A choices');

-- reorder and archive
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select public.reorder_incident_lookups(%L, %L, %L)', pg_temp.id('org_a'), 'severity',
  array[pg_temp.lk('org_a', 'severity', 'low'), pg_temp.lk('org_a', 'severity', 'high')])), '22023 list every active choice once', 'reorder needs every active choice');
select is(pg_temp.fd(format('select public.reorder_incident_lookups(%L, %L, %L)', pg_temp.id('org_a'), 'severity',
  array[pg_temp.lk('org_a', 'severity', 'critical'), pg_temp.lk('org_a', 'severity', 'high'), pg_temp.lk('org_a', 'severity', 'medium'), pg_temp.lk('org_a', 'severity', 'low'), pg_temp.lk('org_a', 'severity', 'low')])),
  '22023 list every active choice once', 'and each once');
select is(pg_temp.fd(format('select public.reorder_incident_lookups(%L, %L, %L)', pg_temp.id('org_a'), 'severity',
  array[pg_temp.lk('org_a', 'severity', 'critical'), pg_temp.lk('org_a', 'severity', 'high'), pg_temp.lk('org_a', 'severity', 'medium'), pg_temp.lk('org_a', 'severity', 'low')])), 'ok', 'reorder the severities');
select is((select string_agg(key, ',' order by sort_order) from public.incident_lookups where organization_id = pg_temp.id('org_a') and kind = 'severity'),
  'critical,high,medium,low', 'now in the new order (10, 20, 30, 40)');
select is(pg_temp.fd(format('select public.archive_incident_lookup(%L)', pg_temp.lk('org_a', 'severity', 'medium'))), 'ok', 'archive a severity');
select is(pg_temp.fd(format('select public.archive_incident_lookup(%L)', pg_temp.lk('org_a', 'severity', 'low'))), 'ok', 'and another');
select is(pg_temp.fd(format('select public.archive_incident_lookup(%L)', pg_temp.lk('org_a', 'severity', 'critical'))), 'ok', 'and another');
select is(pg_temp.fd(format('select public.archive_incident_lookup(%L)', pg_temp.lk('org_a', 'severity', 'high'))), '22023 keep at least one choice', 'the last active severity cannot be archived');
select is(pg_temp.fd(format('select public.save_incident_lookup(%L, null, %L, null, %L)', pg_temp.id('org_a'), 'Mid', pg_temp.lk('org_a', 'severity', 'medium'))),
  '22023 this choice is archived', 'an archived choice cannot be renamed');
select is(pg_temp.fd(format('select public.archive_incident_lookup(%L, false)', pg_temp.lk('org_a', 'severity', 'medium'))), 'ok', 'restore');
select is(pg_temp.fd(format('select public.archive_incident_lookup(%L, false)', pg_temp.lk('org_a', 'severity', 'low'))), 'ok', 'restore');
select is(pg_temp.fd(format('select public.archive_incident_lookup(%L, false)', pg_temp.lk('org_a', 'severity', 'critical'))), 'ok', 'restore');
select is(pg_temp.fd(format('select public.archive_incident_lookup(%L)', pg_temp.gid('lk2'))), 'ok', 'archive "Lost item!"');
select pg_temp.act_as('postgres');
select is(pg_temp.fd(format('update public.incident_lookups set key = %L where id = %L', 'other_key', pg_temp.gid('lk1'))),
  '23514 incident_lookups.key cannot be changed', 'a key never changes (every role)');
select pg_temp.fill('incident_config', 'u_orgadmin_a');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select public.save_incident_lookup(%L, %L, %L)', pg_temp.id('org_a'), 'activity', 'Diving')), 'PT429 slow down', 'choices have a write limit (incident_config)');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 2. Reporting an incident
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
insert into ids values ('cs1', gen_random_uuid());
insert into ids values ('i1', pg_temp.f(pg_temp.inc_sql('loc_a1', 'theft', 'high', 'A bag was taken from the bench', pg_temp.gid('cs1'),
  format(', p_space_id => %L, p_activity_id => %L, p_parties => %L', pg_temp.id('space_a1'), pg_temp.lk('org_a', 'activity', 'lap_swim'),
         '[{"role":"witness","name":"Wendy Witness","phone":"555-0100"},{"role":"involved","name":"Ian Involved","email":"ian@example.test","is_minor":true}]')))::uuid);
select isnt(pg_temp.gid('i1'), null, 'staff A1 reports an incident with a space, an activity and two people');
select results_eq(format('select kind, status, location_id, space_id, reported_by_person_id, incident_type_id, severity_id, summary, events_capped from public.incidents where id = %L', pg_temp.gid('i1')),
  format('values (%L::text, %L::text, %L::uuid, %L::uuid, %L::uuid, %L::uuid, %L::uuid, %L::text, false)', 'incident', 'submitted', pg_temp.id('loc_a1'), pg_temp.id('space_a1'),
         pg_temp.id('p_staff_a1'), pg_temp.lk('org_a', 'incident_type', 'theft'), pg_temp.lk('org_a', 'severity', 'high'), 'A bag was taken from the bench'),
  'the reporter reads it back: kind incident, submitted, their own person as reporter');
select results_eq(format('select position::int, role, name, phone, email, is_minor from public.incident_parties where incident_id = %L order by position', pg_temp.gid('i1')),
  $$values (1, 'witness'::text, 'Wendy Witness'::text, '555-0100'::text, null::text, false), (2, 'involved', 'Ian Involved', null, 'ian@example.test', true)$$,
  'the people, in the order entered');
select is(pg_temp.f(pg_temp.inc_sql('loc_a1', 'theft', 'high', 'A bag was taken from the bench', pg_temp.gid('cs1')))::uuid, pg_temp.gid('i1'), 'a retry with the same submission id returns the same report');
select is(pg_temp.f(pg_temp.acc_sql('loc_a1', pg_temp.det(), pg_temp.gid('cs1'))), '22023 that submission id was already used', 'the same id for another kind of report is refused');
select pg_temp.act_as('postgres');
select is((select count(*) from public.incidents where reported_by_person_id = pg_temp.id('p_staff_a1')), 1::bigint, 'one report only');
select is((select count(*) from public.incident_parties where incident_id = pg_temp.gid('i1')), 2::bigint, 'and its people once');
select results_eq(format('select type, entity_table, entity_id, location_id from public.outbox_events where entity_id = %L', pg_temp.gid('i1')),
  format('values (%L::text, %L::text, %L::uuid, %L::uuid)', 'incident.submitted', 'incidents', pg_temp.gid('i1'), pg_temp.id('loc_a1')),
  'exactly one incident.submitted event');
select is((select array_agg(k order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k where e.entity_id = pg_temp.gid('i1')),
  array['anchor_at', 'incident_id', 'incident_type_id', 'location_id', 'severity_id', 'space_id', 'status'], 'its payload: ids, the time and the status only');
select is((select payload ->> 'anchor_at' is not null and payload ->> 'severity_id' = pg_temp.lk('org_a', 'severity', 'high')::text and payload ->> 'status' = 'submitted'
           from public.outbox_events where entity_id = pg_temp.gid('i1')), true, 'anchor_at set, severity id, status submitted');
select is((select count(*) from public.outbox_events where payload::text ~* 'bag|wendy|ian'), 0::bigint, 'no summary or name in any event');
select is((select count(*) from public.incident_history where incident_id = pg_temp.gid('i1')), 0::bigint, 'no history yet');

-- input checks (staff A1)
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'high', 'x', null)), '22023 a report needs a submission id', 'a submission id is required');
select is(pg_temp.fd(format('select public.submit_incident(%L, now() + interval %L, %L, %L, %L, gen_random_uuid())', pg_temp.id('loc_a1'), '10 minutes',
  pg_temp.lk('org_a', 'incident_type', 'theft'), pg_temp.lk('org_a', 'severity', 'low'), 'x')), '22023 the time it happened is in the future', 'not more than 5 minutes ahead');
select is(pg_temp.fd(format('select public.submit_incident(%L, now() + interval %L, %L, %L, %L, gen_random_uuid())', pg_temp.id('loc_a1'), '4 minutes',
  pg_temp.lk('org_a', 'incident_type', 'theft'), pg_temp.lk('org_a', 'severity', 'low'), 'clock skew')) ~ '^ok', true, 'twin: 4 minutes ahead (a phone clock) is fine');
select is(pg_temp.fd(format('select public.submit_incident(%L, now() - interval %L, %L, %L, %L, gen_random_uuid())', pg_temp.id('loc_a1'), '367 days',
  pg_temp.lk('org_a', 'incident_type', 'theft'), pg_temp.lk('org_a', 'severity', 'low'), 'x')), '22023 the time it happened is more than a year ago', 'not older than a year');
select is(pg_temp.fd(format('select public.submit_incident(%L, null, %L, %L, %L, gen_random_uuid())', pg_temp.id('loc_a1'),
  pg_temp.lk('org_a', 'incident_type', 'theft'), pg_temp.lk('org_a', 'severity', 'low'), 'x')), '22023 a report needs the time it happened', 'the time is required');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'high', '  ', gen_random_uuid())), '22023 a summary needs 1 to 4000 characters', 'a blank summary is refused');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'high', repeat('x', 4001), gen_random_uuid())), '22023 a summary needs 1 to 4000 characters', 'so is one over 4000');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'no_such', 'high', 'x', gen_random_uuid())), '22023 choose a type', 'a type is required');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'no_such', 'x', gen_random_uuid())), '22023 choose a severity', 'a severity is required');
select is(pg_temp.fd(format('select public.submit_incident(%L, now(), %L, %L, %L, gen_random_uuid())', pg_temp.id('loc_a1'),
  pg_temp.lk('org_a', 'severity', 'low'), pg_temp.lk('org_a', 'severity', 'low'), 'x')), '22023 unknown incident type', 'a severity is not a type');
select is(pg_temp.fd(format('select public.submit_incident(%L, now(), %L, %L, %L, gen_random_uuid())', pg_temp.id('loc_a1'),
  pg_temp.lk('org_b', 'incident_type', 'theft'), pg_temp.lk('org_a', 'severity', 'low'), 'x')), '22023 unknown incident type', 'another organization''s type is unknown');
select is(pg_temp.fd(format('select public.submit_incident(%L, now(), %L, %L, %L, gen_random_uuid())', pg_temp.id('loc_a1'),
  pg_temp.gid('lk2'), pg_temp.lk('org_a', 'severity', 'low'), 'x')), '22023 unknown incident type', 'an archived type is refused');
select is(pg_temp.fd(format('select public.submit_incident(%L, now(), %L, %L, %L, gen_random_uuid())', pg_temp.id('loc_a1'),
  pg_temp.lk('org_a', 'incident_type', 'theft'), pg_temp.lk('org_b', 'severity', 'low'), 'x')), '22023 unknown severity', 'another organization''s severity is unknown');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(), format(', p_activity_id => %L', pg_temp.lk('org_a', 'severity', 'low')))),
  '22023 unknown activity', 'a severity is not an activity');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(), format(', p_space_id => %L', pg_temp.id('space_a2')))),
  '22023 unknown space at this location', 'a space of another location is refused');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(),
  format(', p_parties => %L', (select jsonb_agg(jsonb_build_object('role', 'witness', 'name', 'W' || g)) from generate_series(1, 21) g)))),
  '22023 some people are not valid [at most 20 people]', 'at most 20 people');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(), format(', p_parties => %L', '[{"role":"victim","name":"V"}]'))),
  '22023 some people are not valid [person 1: role is witness or involved]', 'a role is witness or involved');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(), format(', p_parties => %L', '[{"role":"witness","name":"V","dob":"2001-01-01"}]'))),
  '22023 some people are not valid [person 1: unknown property]', 'nothing else is stored about a person (no free fields)');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(), format(', p_parties => %L', '[{"role":"witness","name":"V","email":"not an email"}]'))),
  '22023 some people are not valid [person 1: an email address is not valid]', 'an email address is checked');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(), format(', p_parties => %L', '[{"role":"witness","name":"V","is_minor":"yes"}]'))),
  '22023 some people are not valid [person 1: is_minor is true or false]', 'is_minor is a boolean');
select pg_temp.act_as('postgres');

-- an incident form (published, at A1) and a checklist form
insert into public.form_templates (id, organization_id, location_id, kind, name) values
  (pg_temp.id('ft_inc'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incident', 'Incident extras'),
  (pg_temp.id('ft_inc_a2'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'incident', 'A2 extras'),
  (pg_temp.id('ft_chk'), pg_temp.id('org_a'), null, 'checklist', 'A checklist');
insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at) values
  (pg_temp.id('fv_inc'), pg_temp.id('org_a'), pg_temp.id('ft_inc'), 1, '[{"key":"police_called","label":"Police called","type":"yes_no","required":true}]', 'published', now()),
  (pg_temp.id('fv_inc_a2'), pg_temp.id('org_a'), pg_temp.id('ft_inc_a2'), 1, '[{"key":"x","label":"X","type":"yes_no"}]', 'published', now()),
  (pg_temp.id('fv_chk'), pg_temp.id('org_a'), pg_temp.id('ft_chk'), 1, '[{"key":"x","label":"X","type":"yes_no"}]', 'published', now());
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('form_template_versions', format('id = %L', pg_temp.id('fv_inc'))), 1::bigint, 'staff A1 (forms none, incidents edit) reads the published incident form of A1');
select is(pg_temp.cnt('form_template_versions', format('id = %L', pg_temp.id('fv_inc_a2'))), 0::bigint, 'but not the one of A2');
insert into ids values ('i_form', pg_temp.f(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'With a form', gen_random_uuid(),
  format(', p_form_version_id => %L, p_answers => %L', pg_temp.id('fv_inc'), '{"police_called":true}')))::uuid);
select is((select answers from public.incidents where id = pg_temp.gid('i_form')), '{"police_called": true}'::jsonb, 'a report with a form keeps the exact version and the answers');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(), format(', p_form_version_id => %L, p_answers => %L', pg_temp.id('fv_inc'), '{}'))),
  '22023 some answers are not valid [police_called: an answer is required]', 'answers are checked against the form');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(), format(', p_form_version_id => %L', pg_temp.id('fv_inc')))),
  '22023 send a form and its answers together', 'a form needs answers');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(), format(', p_answers => %L', '{}'))),
  '22023 send a form and its answers together', 'answers need a form');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(), format(', p_form_version_id => %L, p_answers => %L', pg_temp.id('fv_chk'), '{}'))),
  '22023 unknown incident form at this location', 'a checklist form is not an incident form');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid(), format(', p_form_version_id => %L, p_answers => %L', pg_temp.id('fv_inc_a2'), '{}'))),
  '22023 unknown incident form at this location', 'nor is another location''s form');

-- who may report
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid())), '42501 not allowed', 'staff A2 cannot report at A1');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid())), '42501 not allowed', 'staff B1 cannot report at A1');
select pg_temp.act_as('u_disabled_a');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid())), '42501 not allowed', 'a disabled account cannot report');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid())), '42501 not allowed', 'nor can a user without an account');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid())), '42501 not allowed', 'an admin at aal1 cannot report');
select pg_temp.act_as('anon');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid())) ~ '^42501', true, 'anon cannot call submit_incident');
select pg_temp.act_as('service_role');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid())), '42501 not signed in', 'the server key without a user cannot report');
select pg_temp.act_as('u_staff_a2');
insert into ids values ('i_a2', pg_temp.f(pg_temp.inc_sql('loc_a2', 'facility_problem', 'medium', 'Door does not lock', gen_random_uuid()))::uuid);
select isnt(pg_temp.gid('i_a2'), null, 'twin: staff A2 reports at A2');
select pg_temp.act_as('postgres');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incidents', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid())), '42501 not allowed', 'incidents turned off at A1: staff A1 cannot report there');
select is(pg_temp.cnt('incidents', format('id = %L', pg_temp.gid('i1'))), 0::bigint, 'and no longer sees their report there');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1') and module_key = 'incidents';
select pg_temp.fill('incident_submit', 'u_staff_a1');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'x', gen_random_uuid())), 'PT429 slow down', 'reports have a write limit (incident_submit, 20 per 10 minutes)');
select is(pg_temp.f(pg_temp.inc_sql('loc_a1', 'theft', 'high', 'A bag was taken from the bench', pg_temp.gid('cs1')))::uuid, pg_temp.gid('i1'),
  'a retry of an earlier report still answers while the limit is reached (it writes nothing)');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 3. Reads: kind incident
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
insert into ids values ('i_mgr', pg_temp.f(pg_temp.inc_sql('loc_a1', 'security_concern', 'low', 'Door propped open', gen_random_uuid(),
  format(', p_parties => %L', '[{"role":"witness","name":"Mo Witness"}]')))::uuid);
select isnt(pg_temp.gid('i_mgr'), null, 'manager A1 reports an incident too');
select pg_temp.act_as('postgres');
create temp table rd (who text, aal text, expect text, note text);
-- expect: staff A1's report i1 / its people / the manager's report / its people / A2 report / org B reports
insert into rd values
  ('u_staff_a1',    'aal2', '1/2/0/0/0', 'staff A1 (incidents edit): only their own report and its people'),
  ('u_manager_a1',  'aal2', '1/2/1/1/0', 'manager A1 (incidents admin at A1): every report at A1, nothing at A2'),
  ('u_locadmin_a1', 'aal2', '1/2/1/1/0', 'location admin A1: every report at A1'),
  ('u_orgadmin_a',  'aal2', '1/2/1/1/1', 'org admin A: every report in org A'),
  ('u_staff_a2',    'aal2', '0/0/0/0/1', 'staff A2: only their own report at A2'),
  ('u_orgadmin_b',  'aal2', '0/0/0/0/0', 'org admin B: nothing of org A'),
  ('u_platform',    'aal2', '1/2/1/1/1', 'platform admin: all'),
  ('u_orgadmin_a',  'aal1', '0/0/0/0/0', 'org admin A at aal1: nothing'),
  ('u_disabled_a',  'aal2', '0/0/0/0/0', 'disabled account: nothing'),
  ('anon',          'aal2', '-1/-1/-1/-1/-1', 'anon: no privilege'),
  ('service_role',  'aal2', '-1/-1/-1/-1/-1', 'service_role: no privilege (it uses the worker functions)');
grant all on rd to public;
create function pg_temp.rd_now() returns text language sql as $$
  select pg_temp.cnt('incidents', format('id = %L', pg_temp.gid('i1'))) || '/' ||
         pg_temp.cnt('incident_parties', format('incident_id = %L', pg_temp.gid('i1'))) || '/' ||
         pg_temp.cnt('incidents', format('id = %L', pg_temp.gid('i_mgr'))) || '/' ||
         pg_temp.cnt('incident_parties', format('incident_id = %L', pg_temp.gid('i_mgr'))) || '/' ||
         pg_temp.cnt('incidents', format('id = %L', pg_temp.gid('i_a2'))) $$;
grant execute on function pg_temp.rd_now() to public;
create temp table rd_got (who text, aal text, got text);
grant all on rd_got to public;
do $$
declare r record;
begin
  for r in select * from rd loop
    perform pg_temp.act_as(r.who, r.aal);
    insert into rd_got values (r.who, r.aal, pg_temp.rd_now());
  end loop;
  perform pg_temp.act_as('postgres');
end $$;
select is((select g.got from rd_got g where g.who = r.who and g.aal = r.aal), r.expect, 'incident reads: ' || r.note) from rd r;
select pg_temp.act_as('u_staff_b1');
insert into ids values ('i_b', pg_temp.f(pg_temp.inc_sql('loc_b1', 'theft', 'low', 'B theft', gen_random_uuid()))::uuid);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('incidents', format('organization_id = %L', pg_temp.id('org_b'))), 0::bigint, 'org admin A reads no org B report');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 4. Review, status changes and notes
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'in_review')), '42501 not allowed', 'the reporter (incidents edit) cannot review');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'in_review')), '42501 not allowed', 'staff A2 cannot review an A1 report');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'in_review')), '42501 not allowed', 'org admin B cannot review an org A report');
select is(pg_temp.fd(format('select public.add_incident_note(%L, %L)', pg_temp.gid('i1'), 'n')), '42501 not allowed', 'nor note on one');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'resolved')), '22023 that change is not allowed [submitted -> resolved]', 'a report is reviewed before it is resolved');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'done')), '22023 invalid status', 'unknown status');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'submitted')), '22023 the report already has that status', 'same status');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L, %L)', pg_temp.gid('i1'), 'in_review', repeat('n', 2001))), '22023 a note can have at most 2,000 characters', 'a note is at most 2000 characters');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L, %L)', pg_temp.gid('i1'), 'in_review', 'Checking the camera')), 'ok', 'the manager reviews it, with a note');
select is(pg_temp.fd(format('select public.add_incident_note(%L, %L)', pg_temp.gid('i1'), 'Internal: talk to the night lead')), 'ok', 'and adds an internal note');
select is(pg_temp.fd(format('select public.add_incident_note(%L, %L)', pg_temp.gid('i1'), '   ')), '22023 a note needs 1 to 2000 characters', 'a blank note is refused');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(format('select public.add_incident_note(%L, %L)', pg_temp.gid('i1'), 'Correction: it was the blue bag')), 'ok', 'the reporter adds a correction to their own incident');
select is(pg_temp.fd(format('select public.add_incident_note(%L, %L)', pg_temp.gid('i_mgr'), 'x')), '42501 not allowed', 'but not to someone else''s');
select bag_eq(format('select kind, from_status, to_status, body from public.incident_history where incident_id = %L', pg_temp.gid('i1')),
  $$values ('review'::text, 'submitted'::text, 'in_review'::text, 'Checking the camera'::text), ('note', null, null, 'Correction: it was the blue bag')$$,
  'the reporter reads the review (with its note) and their own note, not the internal note');
select is((select status from public.incidents where id = pg_temp.gid('i1')), 'in_review', 'and sees the status');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('incident_history', format('incident_id = %L', pg_temp.gid('i1'))), 3::bigint, 'the manager reads all three history rows');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'archived')), '22023 that change is not allowed [in_review -> archived]', 'only a resolved report is archived');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L, %L)', pg_temp.gid('i1'), 'resolved', 'Bag returned')), 'ok', 'resolve');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L, %L)', pg_temp.gid('i1'), 'in_review', 'Owner called back')), 'ok', 'reopen: resolved -> in review');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'resolved')), 'ok', 'resolve again');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'archived')), 'ok', 'archive');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'in_review')), '22023 that change is not allowed [archived -> in_review]', 'an archived report stays archived');
select is(pg_temp.fd(format('select public.add_incident_note(%L, %L)', pg_temp.gid('i1'), 'late')), '22023 this report is archived', 'and takes no notes');
select pg_temp.act_as('postgres');
select bag_eq(format('select kind, from_status, to_status, actor_person_id from public.incident_history where incident_id = %L and kind <> %L', pg_temp.gid('i1'), 'note'),
  format('values (%L::text, %L::text, %L::text, %L::uuid), (%L, %L, %L, %L), (%L, %L, %L, %L), (%L, %L, %L, %L), (%L, %L, %L, %L)',
    'review', 'submitted', 'in_review', pg_temp.id('p_manager_a1'), 'status_change', 'in_review', 'resolved', pg_temp.id('p_manager_a1'),
    'status_change', 'resolved', 'in_review', pg_temp.id('p_manager_a1'), 'status_change', 'in_review', 'resolved', pg_temp.id('p_manager_a1'),
    'status_change', 'resolved', 'archived', pg_temp.id('p_manager_a1')),
  'every change is in the history: one review, then status changes, all by the manager');
select results_eq(format('select status, status_changed_by_person_id from public.incidents where id = %L', pg_temp.gid('i1')),
  format('values (%L::text, %L::uuid)', 'archived', pg_temp.id('p_manager_a1')), 'the report says who changed it last');
select is((select count(*) from public.outbox_events where type = 'incident.reviewed' and payload ->> 'incident_id' = pg_temp.gid('i1')::text), 5::bigint,
  'one incident.reviewed event per change (5)');
select is((select string_agg(payload ->> 'status', ',' order by payload ->> 'status') from public.outbox_events where type = 'incident.reviewed' and payload ->> 'incident_id' = pg_temp.gid('i1')::text),
  'archived,in_review,in_review,resolved,resolved', 'each carries the new status (in review twice, resolved twice, archived once)');
select is((select count(*) from public.outbox_events e join public.incident_history h on h.id = e.entity_id
           where e.type = 'incident.reviewed' and e.entity_table = 'incident_history' and h.incident_id = pg_temp.gid('i1')), 5::bigint,
  'each points at its history row');
select is((select count(*) from public.outbox_events where payload::text ~* 'camera|bag returned|night lead'), 0::bigint, 'no note text in any event');

-- ===========================================================================
-- 5. Immutability, append-only, audit, no maintenance link
-- ===========================================================================
select is(pg_temp.fd(format('update public.incidents set summary = %L where id = %L', 'edited', pg_temp.gid('i_mgr'))),
  '23514 incidents.summary cannot be changed', 'the facts never change, not even for the owner (summary)');
select is(pg_temp.fd(format('update public.incidents set occurred_at = now() where id = %L', pg_temp.gid('i_mgr'))),
  '23514 incidents.occurred_at cannot be changed', '(occurred_at)');
select is(pg_temp.fd(format('update public.incidents set severity_id = %L where id = %L', pg_temp.lk('org_a', 'severity', 'critical'), pg_temp.gid('i_mgr'))),
  '23514 incidents.severity_id cannot be changed', '(severity)');
select is(pg_temp.fd(format('update public.incident_parties set name = %L where incident_id = %L', 'X', pg_temp.gid('i_mgr'))),
  '42501 incident_parties is append-only (UPDATE blocked)', 'people are append-only (update)');
select is(pg_temp.fd(format('delete from public.incident_parties where incident_id = %L', pg_temp.gid('i_mgr'))),
  '42501 incident_parties is append-only (DELETE blocked)', '(delete)');
select is(pg_temp.fd(format('update public.incident_history set body = %L where incident_id = %L', 'X', pg_temp.gid('i1'))),
  '42501 incident_history is append-only (UPDATE blocked)', 'history is append-only (update)');
select is(pg_temp.fd(format('delete from public.incident_history where incident_id = %L', pg_temp.gid('i1'))),
  '42501 incident_history is append-only (DELETE blocked)', '(delete)');
select is(pg_temp.fd('truncate public.incident_history'), '42501 incident_history is append-only (TRUNCATE blocked)', '(truncate)');
select is(pg_temp.fd(format('insert into public.incidents (organization_id, location_id, kind, occurred_at, reported_by_person_id, incident_type_id, severity_id, summary, client_submission_id) values (%L, %L, %L, now(), %L, %L, %L, %L, gen_random_uuid())',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incident', pg_temp.id('p_staff_a1'), pg_temp.lk('org_a', 'severity', 'low'), pg_temp.lk('org_a', 'severity', 'low'), 'x')),
  '23514 a choice of the wrong kind', 'a severity cannot be stored as the type (trigger, every role)');
select is(pg_temp.f(format('insert into public.incidents (organization_id, location_id, kind, occurred_at, reported_by_person_id, summary, client_submission_id) values (%L, %L, %L, now(), %L, %L, gen_random_uuid())',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incident', pg_temp.id('p_staff_a1'), 'x')),
  '23514 new row for relation "incidents" violates check constraint "incidents_incident_needs_type"', 'an incident needs a type and a severity (CHECK)');
select is(pg_temp.f(format('insert into public.incidents (organization_id, location_id, kind, occurred_at, reported_by_person_id, incident_type_id, severity_id, summary, client_submission_id) values (%L, %L, %L, now() + interval %L, %L, %L, %L, %L, gen_random_uuid())',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incident', '1 hour', pg_temp.id('p_staff_a1'), pg_temp.lk('org_a', 'incident_type', 'theft'), pg_temp.lk('org_a', 'severity', 'low'), 'x')),
  '23514 new row for relation "incidents" violates check constraint "incidents_not_future"', 'never in the future (CHECK)');
select is(pg_temp.fd(format('insert into public.incident_sensitive_details (organization_id, location_id, incident_id, injured_name, is_minor, body_parts, injury_types, treatment_level, description) values (%L, %L, %L, %L, false, %L, %L, %L, %L)',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('i_mgr'), 'N', '{head}', '{cut}', 'none', 'd')) ~ '^23503', true,
  'an incident (not an accident) can never have injury details (foreign key on kind)');
select is((select count(*) from public.audit_log where table_name = 'incidents' and row_id = pg_temp.gid('i1')::text and action = 'insert'
           and new_row ->> 'summary' = '[redacted]' and new_row ->> 'kind' = 'incident'), 1::bigint, 'the audit log has the report with its summary redacted');
select is((select count(*) from public.audit_log where table_name = 'incident_parties' and new_row ->> 'name' <> '[redacted]'), 0::bigint, 'people''s names are redacted');
select is((select count(*) from public.audit_log where table_name = 'incident_history' and new_row ->> 'body' <> '[redacted]'), 0::bigint, 'history notes are redacted');
select is((select count(*) from public.audit_log where table_name like 'incident%' and (coalesce(new_row, old_row))::text ~* 'bag was|wendy|camera|blue bag'), 0::bigint,
  'no summary, name or note text anywhere in the audit log');
select is((select count(*) from pg_attribute a join pg_class c on c.oid = a.attrelid
           where c.relnamespace = 'public'::regnamespace and c.relname like 'incident%' and a.attnum > 0 and not a.attisdropped
             and (a.attname ~* 'maint|work_?order|request')), 0::bigint, 'no incident table has a maintenance or work-order column');
select is((select count(*) from pg_constraint k join pg_class c on c.oid = k.conrelid join pg_class p on p.oid = k.confrelid
           where k.contype = 'f' and c.relname like 'incident%' and p.relname not in ('organizations', 'locations', 'spaces', 'people', 'incidents', 'incident_lookups', 'form_template_versions',
                                                                                           'incident_photos')),
  0::bigint, 'incident tables point only at organizations, locations, spaces, people, choices, forms and their own photos (20261214000100)');
select results_eq($$select r.key, d.module_key, d.level::text from public.role_default_permissions d join public.roles r on r.id = d.role_id
                    where r.organization_id is null and r.key in ('staff', 'manager', 'admin') and d.module_key in ('incidents', 'accidents') order by 2, 1$$,
  $$values ('admin'::text, 'accidents'::text, 'admin'::text), ('manager', 'accidents', 'edit'), ('staff', 'accidents', 'edit'),
           ('admin', 'incidents', 'admin'), ('manager', 'incidents', 'admin'), ('staff', 'incidents', 'edit')$$,
  'seeded defaults (staff / manager / admin): incidents edit / admin / admin, accidents edit / edit / admin (manager edit since 20261209000200)');
-- deleting an organization (as the owner) takes its reports and their append-only rows with it
select pg_temp.act_as('u_manager_a1');
select pg_temp.act_as('postgres');
select is(pg_temp.fd(format('delete from public.organizations where id = %L', pg_temp.id('org_b'))), 'ok', 'deleting organization B (owner) works');
select is((select count(*) from public.incidents where organization_id = pg_temp.id('org_b')) + (select count(*) from public.incident_parties where organization_id = pg_temp.id('org_b'))
          + (select count(*) from public.incident_lookups where organization_id = pg_temp.id('org_b')), 0::bigint, 'with its reports, people and choices');
select cmp_ok((select count(*) from public.incidents where organization_id = pg_temp.id('org_a')), '>', 0::bigint, 'twin: org A''s reports are untouched');

select * from finish();
rollback;
