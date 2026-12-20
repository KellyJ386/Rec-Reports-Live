-- THE PHASE 4a GATE (docs/plans/phase-4.md): a workflow rule on checklist.item_failed plus one failed item marked
-- fail_creates_task gives exactly one task, also when the event is retried or replayed; an item without fail_creates_task
-- gives no event and no task. The worker runs in SQL as service_role through the real service functions, like 120.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(34);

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


create function pg_temp.val(p_expr text) returns text language plpgsql as $$
declare v text;
begin
  execute 'select (' || p_expr || ')::text' into v;
  return coalesce(v, 'null');
exception when others then return 'ERR ' || sqlstate;
end $$;
grant execute on function pg_temp.val(text) to public;

-- The simulated worker (the task handler of src/domains/workflows, in SQL, as service_role). One call drains what is due.
--   p_fail: report a failure (fail_outbox_event) right after the task handler of a checklist.item_failed event
--   p_ignore_ledger: behave as if no ledger row had been written (a crash between the effect and its ledger row)
create function pg_temp.run_worker(p_worker text, p_fail boolean default false, p_ignore_ledger boolean default false) returns int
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
      if p_fail and ev.type = 'checklist.item_failed' then
        perform public.fail_outbox_event(ev.id, p_worker, 'notify handler failed');
        continue;
      end if;
      perform public.complete_outbox_event(ev.id, p_worker);
    end loop;
    exit when got = 0;
  end loop;
  return handled;
end $$;
grant execute on function pg_temp.run_worker(text, boolean, boolean) to public;
create function pg_temp.fp() returns text language sql as $$
  select (select md5(coalesce(string_agg(id::text, ',' order by id), '')) || ':' || count(*) from public.tasks) || ' ' ||
         (select md5(coalesce(string_agg(id::text, ',' order by id), '')) || ':' || count(*) from public.task_events) || ' ' ||
         (select md5(coalesce(string_agg(id::text, ',' order by id), '')) || ':' || count(*) from public.outbox_events) $$;
grant execute on function pg_temp.fp() to public;
create temp table gs (k text primary key, v text);
grant all on gs to public;

-- ---------------------------------------------------------------------------
-- Setup (owner): a pool checklist at A1, a task template and a rule on checklist.item_failed at A1.
--   rail_secure: pass_fail, fail_creates_task;  floor_dry: pass_fail without it;  exit_clear: pass_fail, fail_creates_task
-- ---------------------------------------------------------------------------
select pg_temp.mkform('gate', 'org_a', 'loc_a1', 'checklist', '[
  {"key":"rail_secure","label":"Rail secure","type":"pass_fail","fail_creates_task":true,"required":true},
  {"key":"floor_dry","label":"Floor dry","type":"pass_fail","required":true},
  {"key":"exit_clear","label":"Exit clear","type":"pass_fail","fail_creates_task":true}]');
insert into public.task_templates (id, organization_id, location_id, title, default_priority, due_offset_minutes, assign_to) values
  (pg_temp.id('tpl_fix'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Fix the failed check', 'high', 60, 'none'),
  (pg_temp.id('tpl_done'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Never made', 'normal', null, 'none');
insert into public.workflow_rules (id, organization_id, location_id, name, event_type, condition, task_template_id) values
  (pg_temp.id('rule_fail'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Failed check -> fix it', 'checklist.item_failed', '{}', pg_temp.id('tpl_fix')),
  (pg_temp.id('rule_other'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Only for an item no form has', 'checklist.item_failed',
   '{"all":[{"field":"item_key","op":"eq","value":"no_such_item"}]}', pg_temp.id('tpl_done'));
update public.workflow_rules set enabled = true where id in (pg_temp.id('rule_fail'), pg_temp.id('rule_other'));
select is(private.workflow_trigger_types() @> array['checklist.item_failed', 'checklist.completed'], true, 'checklist.item_failed and checklist.completed are workflow triggers');

-- ---------------------------------------------------------------------------
-- Scenario 1: one failed item marked fail_creates_task (and one failed item without it)
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
insert into ids values ('cs1', gen_random_uuid());
insert into ids values ('run1', pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, %L, %L)',
  '{"rail_secure":"fail","floor_dry":"fail","exit_clear":"pass"}', pg_temp.id('ft_gate'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.gid('cs1')))::uuid);
select isnt(pg_temp.gid('run1'), null, 'staff A1 submits the pool check: rail_secure fail (makes a task), floor_dry fail (does not)');
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.gid('run1')), 1::bigint,
  'exactly one checklist.item_failed event: rail_secure; floor_dry has no fail_creates_task, so no event');
select is((select payload ->> 'item_key' from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.gid('run1')), 'rail_secure', 'for rail_secure');
insert into gs select 'e1', id::text from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.gid('run1');
select is((select count(*) from public.tasks), 0::bigint, 'no task before the worker runs (tasks come from events, never inline)');

-- Test-only grant (rolled back with the test): since 20261221000100 service_role has no table privilege (580), but the
-- assertions below read rows while acting as the worker. Every function service_role can run is
-- SECURITY DEFINER (580), so this grant cannot make a worker call pass that would fail for real.
select pg_temp.act_as('postgres');
grant select on public.tasks to service_role;
select pg_temp.act_as('service_role');
select is((select count(*) from public.match_workflow_rules((select v::uuid from gs where k = 'e1'))), 1::bigint,
  'the event matches exactly the one rule (the item_key condition of the other rule does not match)');
select cmp_ok(pg_temp.run_worker('w1'), '>=', 2, 'the worker handles the checklist events (and the task.created that follows)');
select pg_temp.act_as('postgres');
select is((select count(*) from public.tasks), 1::bigint, 'THE GATE: one failed item marked fail_creates_task gives exactly one task');
select results_eq($$select t.title, t.priority, t.status, t.location_id, t.space_id, t.due_at, t.source_rule_id, t.task_template_id, t.created_by_person_id from public.tasks t$$,
  $$select 'Fix the failed check'::text, 'high'::text, 'open'::text, pg_temp.id('loc_a1'), pg_temp.id('space_a1'),
           (select completed_at + interval '60 minutes' from public.checklist_runs where id = pg_temp.gid('run1')),
           pg_temp.id('rule_fail'), pg_temp.id('tpl_fix'), null::uuid$$,
  'the task: from the template, at the run''s location and space, due 60 minutes after the check was done, made by the system');
select is((select source_event_id::text from public.tasks), (select v from gs where k = 'e1'), 'its source is the item_failed event (the idempotency key)');
select is((select count(*) from public.outbox_events where status <> 'done'), 0::bigint, 'every event is done');
insert into gs values ('f1', pg_temp.fp());

-- retried: replay with the ledger intact, then with the ledger lost, then direct calls
update public.outbox_events set status = 'pending', processed_at = null, attempts = 0, next_attempt_at = now() where type like 'checklist.%';
select pg_temp.act_as('service_role');
select cmp_ok(pg_temp.run_worker('w2'), '>=', 2, 'replay 1 (ledger intact): the worker handled the events again');
select pg_temp.act_as('postgres');
select is(pg_temp.fp(), (select v from gs where k = 'f1'), 'replay 1: tasks, task history and events unchanged, same ids');
delete from public.outbox_event_handlers;
update public.outbox_events set status = 'pending', processed_at = null, attempts = 0, next_attempt_at = now() where type like 'checklist.%' or type = 'task.created';
select pg_temp.act_as('service_role');
select cmp_ok(pg_temp.run_worker('w3', false, true), '>=', 3, 'replay 2 (ledger lost): every handler ran again');
select pg_temp.act_as('postgres');
select is(pg_temp.fp(), (select v from gs where k = 'f1'), 'replay 2: still exactly one task, same ids (unique (source_event_id, task_template_id))');
select pg_temp.act_as('service_role');
select is(public.create_task_from_event((select v::uuid from gs where k = 'e1'), pg_temp.id('rule_fail')), (select id from public.tasks), 'create_task_from_event again returns the same task');
select is(public.create_task_from_event((select v::uuid from gs where k = 'e1'), pg_temp.id('rule_other')), null, 'the non-matching rule creates nothing');
select pg_temp.act_as('postgres');
select is(pg_temp.fp(), (select v from gs where k = 'f1'), 'nothing added by the direct calls');

-- the submission itself retried (an offline resend with the same submission id): no new run, event or task
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, %L, %L)',
  '{"rail_secure":"fail","floor_dry":"fail","exit_clear":"pass"}', pg_temp.id('ft_gate'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.gid('cs1')))::uuid,
  pg_temp.gid('run1'), 'the app resends the same submission: same run');
select pg_temp.act_as('service_role');
select pg_temp.run_worker('w4');
select pg_temp.act_as('postgres');
select is(pg_temp.fp(), (select v from gs where k = 'f1'), 'and no new event or task');

-- ---------------------------------------------------------------------------
-- Scenario 2: failure and retry of the event
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
insert into ids values ('run2', pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())',
  '{"rail_secure":"fail","floor_dry":"pass","exit_clear":"pass"}', pg_temp.id('ft_gate'), pg_temp.id('loc_a1')))::uuid);
select pg_temp.act_as('postgres');
insert into gs select 'e2', id::text from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.gid('run2');
select pg_temp.act_as('service_role');
select pg_temp.run_worker('w5', true);
select pg_temp.act_as('postgres');
select results_eq($$select status, attempts from public.outbox_events where id = (select v::uuid from gs where k = 'e2')$$, $$select 'pending'::text, 1$$,
  'a second check fails rail_secure; its event fails after the task handler and waits for a retry');
select is((select count(*) from public.tasks where source_event_id = (select v::uuid from gs where k = 'e2')), 1::bigint, 'its one task exists after the failed attempt');
update public.outbox_events set next_attempt_at = now() where id = (select v::uuid from gs where k = 'e2');
select pg_temp.act_as('service_role');
select pg_temp.run_worker('w6');
select pg_temp.act_as('postgres');
select results_eq($$select status, attempts from public.outbox_events where id = (select v::uuid from gs where k = 'e2')$$, $$select 'done'::text, 2$$, 'the retry finishes it (attempt 2)');
select is((select count(*) from public.tasks where source_event_id = (select v::uuid from gs where k = 'e2')), 1::bigint, 'still exactly one task for that event after the retry');
select is((select count(*) from public.tasks), 2::bigint, 'two failed checks marked fail_creates_task, two tasks in all');

-- ---------------------------------------------------------------------------
-- Scenario 3: a failed item WITHOUT fail_creates_task gives no event and no task
-- ---------------------------------------------------------------------------
insert into gs values ('f3', pg_temp.fp());
select pg_temp.act_as('u_staff_a1');
insert into ids values ('run3', pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())',
  '{"rail_secure":"pass","floor_dry":"fail"}', pg_temp.id('ft_gate'), pg_temp.id('loc_a1')))::uuid);
select pg_temp.act_as('postgres');
select is((select failed_keys from public.checklist_runs where id = pg_temp.gid('run3')), '{floor_dry}'::text[], 'floor_dry failed and is recorded on the run');
select is((select count(*) from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.gid('run3')), 0::bigint, 'but no checklist.item_failed event');
select is((select count(*) from public.outbox_events where type = 'checklist.completed' and entity_id = pg_temp.gid('run3')), 1::bigint, 'only checklist.completed');
select pg_temp.act_as('service_role');
select pg_temp.run_worker('w7');
select pg_temp.act_as('postgres');
select is((select count(*) from public.tasks), 2::bigint, 'and no task (there is no rule on checklist.completed)');

-- ---------------------------------------------------------------------------
-- Scenario 4: two failed items marked fail_creates_task: one event and one task each
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
insert into ids values ('run4', pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())',
  '{"rail_secure":"fail","floor_dry":"pass","exit_clear":"fail"}', pg_temp.id('ft_gate'), pg_temp.id('loc_a1')))::uuid);
select pg_temp.act_as('service_role');
select pg_temp.run_worker('w8');
select pg_temp.run_worker('w9', false, true);
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.gid('run4')), 2::bigint, 'two flagged failures: two item_failed events');
select is((select count(*) from public.tasks t join public.outbox_events e on e.id = t.source_event_id where e.entity_id = pg_temp.gid('run4')), 2::bigint,
  'exactly one task per event (two), even after a replay without the ledger');
select is((select count(*) from (select source_event_id from public.tasks group by 1 having count(*) > 1) d), 0::bigint, 'no event has two tasks');

-- ---------------------------------------------------------------------------
-- Scenario 5: another organization's rule never fires; an archived or disabled rule never fires
-- ---------------------------------------------------------------------------
insert into public.task_templates (id, organization_id, location_id, title, assign_to) values (pg_temp.id('tpl_b'), pg_temp.id('org_b'), null, 'Org B task', 'none');
insert into public.workflow_rules (id, organization_id, location_id, name, event_type, condition, task_template_id)
values (pg_temp.id('rule_b'), pg_temp.id('org_b'), null, 'B any failed check', 'checklist.item_failed', '{}', pg_temp.id('tpl_b'));
update public.workflow_rules set enabled = true where id = pg_temp.id('rule_b');
update public.workflow_rules set enabled = false where id = pg_temp.id('rule_fail');
insert into gs values ('f5', pg_temp.fp());
select pg_temp.act_as('u_staff_a1');
insert into ids values ('run5', pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())',
  '{"rail_secure":"fail","floor_dry":"pass"}', pg_temp.id('ft_gate'), pg_temp.id('loc_a1')))::uuid);
select pg_temp.act_as('service_role');
select pg_temp.run_worker('w10');
select pg_temp.act_as('postgres');
select is((select count(*) from public.tasks where organization_id = pg_temp.id('org_b')), 0::bigint, 'an org B rule never fires on an org A check');
select is((select count(*) from public.tasks t join public.outbox_events e on e.id = t.source_event_id where e.entity_id = pg_temp.gid('run5')), 0::bigint,
  'a disabled rule makes no task');

select * from finish();
rollback;
