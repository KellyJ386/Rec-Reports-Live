-- THE PHASE 4b GATE, event half (docs/plans/phase-4.md): a workflow rule on incident.submitted plus one matching
-- incident gives exactly one task, also when the event is retried or replayed or the report is resent; incident.reviewed
-- works the same way. accident.* events can never drive a workflow rule and never make a task. The hourly caps per
-- location, and the recipients the notification worker gets. The worker runs in SQL as service_role, like 340.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(48);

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

create function pg_temp.val(p_expr text) returns text language plpgsql as $$
declare v text;
begin
  execute 'select (' || p_expr || ')::text' into v;
  return coalesce(v, 'null');
exception when others then return 'ERR ' || sqlstate;
end $$;
grant execute on function pg_temp.val(text) to public;
-- The simulated worker (the task handler of src/domains/workflows, in SQL, as service_role). One call drains what is due.
--   p_ignore_ledger: behave as if no ledger row had been written (a crash between the effect and its ledger row)
create function pg_temp.run_worker(p_worker text, p_ignore_ledger boolean default false) returns int
language plpgsql as $$
declare
  ev public.outbox_events;
  done text[];
  r record;
  got int;
  rounds int := 0;
  handled int := 0;
begin
  loop
    rounds := rounds + 1;
    exit when rounds > 10;
    got := 0;
    for ev in select * from public.claim_outbox_events(p_worker, 50, 60) loop
      got := got + 1;
      handled := handled + 1;
      done := case when p_ignore_ledger then '{}'::text[] else coalesce(array(select h from public.outbox_handlers_done(ev.id) h), '{}'::text[]) end;
      if not ('tasks' = any (done)) then
        for r in select * from public.match_workflow_rules(ev.id) loop
          perform public.create_task_from_event(ev.id, r.rule_id);
        end loop;
        perform public.record_outbox_handler(ev.id, 'tasks');
      end if;
      perform public.complete_outbox_event(ev.id, p_worker);
    end loop;
    exit when got = 0;
  end loop;
  return handled;
end $$;
grant execute on function pg_temp.run_worker(text, boolean) to public;
create function pg_temp.fp() returns text language sql as $$
  select (select md5(coalesce(string_agg(id::text, ',' order by id), '')) || ':' || count(*) from public.tasks) || ' ' ||
         (select md5(coalesce(string_agg(id::text, ',' order by id), '')) || ':' || count(*) from public.task_events) || ' ' ||
         (select md5(coalesce(string_agg(id::text, ',' order by id), '')) || ':' || count(*) from public.outbox_events) $$;
grant execute on function pg_temp.fp() to public;
create temp table gs (k text primary key, v text);
grant all on gs to public;

-- ---------------------------------------------------------------------------
-- 1. Which events may drive a workflow rule
-- ---------------------------------------------------------------------------
select is(private.workflow_trigger_types() @> array['incident.submitted', 'incident.reviewed'], true, 'incident.submitted and incident.reviewed are workflow triggers');
select is((select count(*) from unnest(private.workflow_trigger_types()) t where t like 'accident.%'), 0::bigint, 'no accident.* event is a workflow trigger');
insert into public.task_templates (id, organization_id, location_id, title, default_priority, due_offset_minutes, assign_to) values
  (pg_temp.id('tpl_follow'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Follow up the high-severity incident', 'high', 120, 'none'),
  (pg_temp.id('tpl_closed'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'File the closed incident', 'normal', 1440, 'none'),
  (pg_temp.id('tpl_any'), pg_temp.id('org_a'), null, 'Any event at all', 'normal', null, 'none');
select is(pg_temp.f(format('insert into public.workflow_rules (organization_id, location_id, name, event_type, condition, task_template_id) values (%L, %L, %L, %L, %L, %L)',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Accident -> task', 'accident.submitted', '{}', pg_temp.id('tpl_follow'))),
  '23514 new row for relation "workflow_rules" violates check constraint "workflow_rules_event_type_check"', 'a rule on accident.submitted is refused, even for the owner (CHECK)');
select is(pg_temp.f(format('insert into public.workflow_rules (organization_id, location_id, name, event_type, condition, task_template_id) values (%L, %L, %L, %L, %L, %L)',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Accident reviewed -> task', 'accident.reviewed', '{}', pg_temp.id('tpl_follow'))) ~ '^23514', true, 'so is one on accident.reviewed');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f(format('insert into public.workflow_rules (organization_id, location_id, name, event_type, condition, task_template_id) values (%L, %L, %L, %L, %L, %L)',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Accident -> task', 'accident.submitted', '{}', pg_temp.id('tpl_follow'))) ~ '^23514', true, 'and for the manager (tasks admin) through the API');
select pg_temp.act_as('postgres');
insert into public.workflow_rules (id, organization_id, location_id, name, event_type, condition, task_template_id) values
  (pg_temp.id('rule_high'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'High severity -> follow up', 'incident.submitted',
   jsonb_build_object('all', jsonb_build_array(jsonb_build_object('field', 'severity_id', 'op', 'eq', 'value', pg_temp.lk('org_a', 'severity', 'high')))), pg_temp.id('tpl_follow')),
  (pg_temp.id('rule_closed'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Resolved -> file it', 'incident.reviewed',
   '{"all":[{"field":"status","op":"eq","value":"resolved"}]}', pg_temp.id('tpl_closed'));
update public.workflow_rules set enabled = true where id in (pg_temp.id('rule_high'), pg_temp.id('rule_closed'));

-- ---------------------------------------------------------------------------
-- 2. THE GATE (incidents): one incident.submitted + a matching rule = exactly one task, also on retry
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
insert into ids values ('cs1', gen_random_uuid());
insert into ids values ('i1', pg_temp.f(pg_temp.inc_sql('loc_a1', 'security_concern', 'high', 'Stranger in the locker room', pg_temp.gid('cs1'),
  format(', p_space_id => %L', pg_temp.id('space_a1'))))::uuid);
select isnt(pg_temp.gid('i1'), null, 'staff A1 reports a high-severity incident');
select pg_temp.act_as('postgres');
insert into gs select 'e1', id::text from public.outbox_events where type = 'incident.submitted' and entity_id = pg_temp.gid('i1');
select is((select count(*) from gs where k = 'e1'), 1::bigint, 'exactly one incident.submitted event');
select is((select count(*) from public.tasks), 0::bigint, 'no task before the worker runs (tasks come from events, never inline)');
-- Test-only grant (rolled back with the test): since 20261221000100 service_role has no table privilege (580), but the
-- assertions below read rows while acting as the worker. Every function service_role can run is
-- SECURITY DEFINER (580), so this grant cannot make a worker call pass that would fail for real.
select pg_temp.act_as('postgres');
grant select on public.tasks, public.outbox_events to service_role;
select pg_temp.act_as('service_role');
select is((select count(*) from public.match_workflow_rules((select v::uuid from gs where k = 'e1'))), 1::bigint, 'the event matches the high-severity rule only');
select cmp_ok(pg_temp.run_worker('w1'), '>=', 2, 'the worker handles it (and the task.created that follows)');
select pg_temp.act_as('postgres');
select is((select count(*) from public.tasks), 1::bigint, 'THE GATE: one incident.submitted and one matching rule give exactly one task');
select results_eq($$select t.title, t.priority, t.location_id, t.space_id, t.source_rule_id, t.task_template_id, t.created_by_person_id from public.tasks t$$,
  $$select 'Follow up the high-severity incident'::text, 'high'::text, pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.id('rule_high'), pg_temp.id('tpl_follow'), null::uuid$$,
  'the task: from the template, at the incident''s location and space, made by the system');
select is((select due_at = (select created_at + interval '120 minutes' from public.incidents where id = pg_temp.gid('i1')) from public.tasks), true,
  'due 120 minutes after the report was submitted (anchor_at)');
select is((select source_event_id::text from public.tasks), (select v from gs where k = 'e1'), 'its source is the incident.submitted event (the idempotency key)');
insert into gs values ('f1', pg_temp.fp());
update public.outbox_events set status = 'pending', processed_at = null, attempts = 0, next_attempt_at = now() where type like 'incident.%';
select pg_temp.act_as('service_role');
select cmp_ok(pg_temp.run_worker('w2'), '>=', 1, 'replay 1 (ledger intact)');
select pg_temp.act_as('postgres');
select is(pg_temp.fp(), (select v from gs where k = 'f1'), 'replay 1: tasks, task history and events unchanged');
delete from public.outbox_event_handlers;
update public.outbox_events set status = 'pending', processed_at = null, attempts = 0, next_attempt_at = now() where type like 'incident.%' or type = 'task.created';
select pg_temp.act_as('service_role');
select cmp_ok(pg_temp.run_worker('w3', true), '>=', 2, 'replay 2 (ledger lost): every handler ran again');
select is(public.create_task_from_event((select v::uuid from gs where k = 'e1'), pg_temp.id('rule_high')), (select id from public.tasks), 'create_task_from_event again returns the same task');
select pg_temp.act_as('postgres');
select is(pg_temp.fp(), (select v from gs where k = 'f1'), 'replay 2: still exactly one task, same ids');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(pg_temp.inc_sql('loc_a1', 'security_concern', 'high', 'Stranger in the locker room', pg_temp.gid('cs1')))::uuid, pg_temp.gid('i1'),
  'the app resends the same report (same submission id): same report');
select pg_temp.act_as('service_role');
select pg_temp.run_worker('w4');
select pg_temp.act_as('postgres');
select is(pg_temp.fp(), (select v from gs where k = 'f1'), 'and no new event or task');

-- a low-severity incident does not match the rule
select pg_temp.act_as('u_staff_a1');
insert into ids values ('i_low', pg_temp.f(pg_temp.inc_sql('loc_a1', 'theft', 'low', 'Missing towel', gen_random_uuid()))::uuid);
select pg_temp.act_as('service_role');
select pg_temp.run_worker('w5');
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events where type = 'incident.submitted' and entity_id = pg_temp.gid('i_low')), 1::bigint, 'a low-severity incident emits its event');
select is((select count(*) from public.tasks), 1::bigint, 'but the condition (severity_id = high) does not match: no task');

-- incident.reviewed: a rule on status = resolved
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('i1'), 'in_review')), 'ok', 'the manager reviews it');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L, %L)', pg_temp.gid('i1'), 'resolved', 'Police took a report')), 'ok', 'and resolves it');
select pg_temp.act_as('service_role');
select pg_temp.run_worker('w6');
select pg_temp.run_worker('w7', true);
select pg_temp.act_as('postgres');
select is((select count(*) from public.tasks where task_template_id = pg_temp.id('tpl_closed')), 1::bigint,
  'incident.reviewed: in review makes no task, resolved makes exactly one (also after a replay without the ledger)');

-- ---------------------------------------------------------------------------
-- 3. Accidents never feed the task engine
-- ---------------------------------------------------------------------------
-- An org-wide rule on incident.submitted with no condition would match any incident at any location.
insert into public.workflow_rules (id, organization_id, location_id, name, event_type, condition, task_template_id)
values (pg_temp.id('rule_any'), pg_temp.id('org_a'), null, 'Every incident', 'incident.submitted', '{}', pg_temp.id('tpl_any'));
update public.workflow_rules set enabled = true where id = pg_temp.id('rule_any');
insert into gs values ('f3', (select count(*)::text from public.tasks));
select pg_temp.act_as('u_staff_a1');
insert into ids values ('a1', pg_temp.f(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid(), format(', p_severity_id => %L', pg_temp.lk('org_a', 'severity', 'high'))))::uuid);
select isnt(pg_temp.gid('a1'), null, 'staff A1 reports a high-severity accident');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('a1'), 'in_review')), 'ok', 'the accidents admin reviews the accident');
select is(pg_temp.fd(format('select public.transition_incident(%L, %L)', pg_temp.gid('a1'), 'resolved')), 'ok', 'and resolves it');
select pg_temp.act_as('postgres');
select is((select string_agg(type, ',' order by type) from public.outbox_events where payload ->> 'incident_id' = pg_temp.gid('a1')::text),
  'accident.reviewed,accident.reviewed,accident.submitted', 'the accident emits accident.submitted and accident.reviewed only (never incident.*)');
select pg_temp.act_as('service_role');
select is((select count(*) from public.outbox_events e, public.match_workflow_rules(e.id) m where e.payload ->> 'incident_id' = pg_temp.gid('a1')::text), 0::bigint,
  'no rule matches an accident event (not the high-severity rule, not the resolved rule, not the catch-all rule)');
select pg_temp.run_worker('w8');
select pg_temp.run_worker('w9', true);
select pg_temp.act_as('postgres');
select is((select count(*)::text from public.tasks), (select v from gs where k = 'f3'), 'the worker made no task for the accident, also on replay');
select is((select count(*) from public.outbox_events where payload ->> 'incident_id' = pg_temp.gid('a1')::text and status = 'done'), 3::bigint, 'its events are done (handled, nothing to do)');
select is((select count(*) from public.tasks t join public.outbox_events e on e.id = t.source_event_id where e.type like 'accident.%'), 0::bigint, 'no task anywhere comes from an accident event');

-- ---------------------------------------------------------------------------
-- 4. Hourly event caps per location (the report always saves)
-- ---------------------------------------------------------------------------
select pg_temp.fill_loc('incidents.incident_submitted', 'loc_a1', 60);
select pg_temp.act_as('u_manager_a1');
insert into ids values ('i_cap', pg_temp.f(pg_temp.inc_sql('loc_a1', 'theft', 'high', 'Over the cap', gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select results_eq(format('select events_capped, (select count(*) from public.outbox_events e where e.entity_id = i.id) from public.incidents i where i.id = %L', pg_temp.gid('i_cap')),
  $$values (true, 0::bigint)$$, 'incident.submitted over 60 per location per hour: the report saves without the event and says events_capped');
select pg_temp.act_as('u_staff_a2');
insert into ids values ('i_a2', pg_temp.f(pg_temp.inc_sql('loc_a2', 'theft', 'high', 'At A2', gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select results_eq(format('select events_capped, (select count(*) from public.outbox_events e where e.entity_id = i.id) from public.incidents i where i.id = %L', pg_temp.gid('i_a2')),
  $$values (false, 1::bigint)$$, 'twin: A2 has its own counter; its event goes out');
-- a1 (above) already counted once this hour at A1; 28 more make 29
select pg_temp.fill_loc('incidents.accident_submitted', 'loc_a1', 28);
select pg_temp.act_as('u_orgadmin_a');
insert into ids values ('a_30', pg_temp.f(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid()))::uuid);
insert into ids values ('a_31', pg_temp.f(pg_temp.acc_sql('loc_a1', pg_temp.det(), gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select results_eq(format('select i.id = %L, events_capped, (select count(*) from public.outbox_events e where e.entity_id = i.id) from public.incidents i where i.id in (%L, %L) order by 1 desc',
  pg_temp.gid('a_30'), pg_temp.gid('a_30'), pg_temp.gid('a_31')),
  $$values (true, false, 1::bigint), (false, true, 0::bigint)$$, 'accident.submitted: the 30th of the hour goes out, the 31st saves without it (events_capped)');
select is((select count(*) from public.incident_sensitive_details where incident_id = pg_temp.gid('a_31')), 1::bigint, 'the capped accident still has its details');
select is(pg_temp.f('select private.max_incident_submitted_per_hour() || ''/'' || private.max_accident_submitted_per_hour()'), '60/30', 'caps: 60 incidents, 30 accidents per location per hour');

-- ---------------------------------------------------------------------------
-- 5. Recipients (the app wires notifications from these)
-- ---------------------------------------------------------------------------
select pg_temp.act_as('service_role');
select bag_eq(format('select person_id, reason from public.worker_incident_event_recipients(%L)', (select v from gs where k = 'e1')),
  format('values (%L::uuid, %L::text), (%L, %L), (%L, %L)', pg_temp.id('p_orgadmin_a'), 'incident_submitted', pg_temp.id('p_locadmin_a1'), 'incident_submitted',
         pg_temp.id('p_manager_a1'), 'incident_submitted'),
  'incident.submitted: the incidents admins at A1 (org admin, location admin, manager); not the reporter, not staff, not the disabled account');
select bag_eq(format('select person_id, reason from public.worker_incident_event_recipients((select id from public.outbox_events where type = %L and entity_id = %L))', 'accident.submitted', pg_temp.gid('a1')),
  format('values (%L::uuid, %L::text), (%L, %L)', pg_temp.id('p_orgadmin_a'), 'accident_submitted', pg_temp.id('p_locadmin_a1'), 'accident_submitted'),
  'accident.submitted: the accidents admins at A1 only (not the manager, who has view)');
select bag_eq(format('select person_id, reason from public.worker_incident_event_recipients((select id from public.outbox_events where type = %L and payload ->> %L = %L limit 1))', 'accident.reviewed', 'incident_id', pg_temp.gid('a1')),
  format('values (%L::uuid, %L::text)', pg_temp.id('p_locadmin_a1'), 'accident_reviewed'),
  'accident.reviewed: the accidents admins at A1 except the one who made the change');
select is((select count(*) from public.outbox_events e, public.worker_incident_event_recipients(e.id) r where e.type = 'incident.reviewed'), 0::bigint,
  'incident.reviewed notifies nobody (workflow rules follow it up)');
select is((select count(*) from public.worker_incident_for_event((select v::uuid from gs where k = 'e1'))), 1::bigint, 'the worker reads where and when an incident event happened');
select pg_temp.act_as('postgres');
update public.accounts set disabled_at = now() where person_id = pg_temp.id('p_locadmin_a1');
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_incident_event_recipients((select v::uuid from gs where k = 'e1')) r where r.person_id = pg_temp.id('p_locadmin_a1')), 0::bigint,
  'a disabled account gets nothing');
select pg_temp.act_as_service('u_orgadmin_a');
select is(pg_temp.val(format('(select count(*) from public.worker_incident_event_recipients(%L))', (select v from gs where k = 'e1'))), 'ERR 42501', 'the worker functions refuse a user JWT');
select is(pg_temp.val(format('(select count(*) from public.worker_incident_for_event(%L))', (select v from gs where k = 'e1'))), 'ERR 42501', '(both)');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.val(format('(select count(*) from public.worker_incident_event_recipients(%L))', (select v from gs where k = 'e1'))), 'ERR 42501', 'and a signed-in user cannot call them');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
