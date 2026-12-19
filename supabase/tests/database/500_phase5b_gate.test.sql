-- Phase 5b gate (20261212000100_equipment_and_maintenance): a failed checklist item marked fail_creates_work_order opens
-- exactly one work order per (run, item), even when the handler or the whole worker runs twice; an item without the flag
-- opens none; a field with both flags gives one task and one work order; the per-run and per-location caps; the form field
-- rules (pass_fail only, checklists only, an asset of the form's organization and location); preventive plans
-- (maintenance admin) and the idempotent sweep open_preventive_work_orders.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(83);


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
delete from public.work_order_updates;
delete from public.work_orders;
delete from public.maintenance_requests;
delete from public.maintenance_plans;
delete from public.assets;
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

-- BEGIN P5B SETUP: byte-identical in every Phase 5b file (480-500). Helpers.
-- v: the value of an expression as text ('' for null / void), or 'ERR <sqlstate> <message>'.
create function pg_temp.v(p_sql text) returns text language plpgsql as $f$
declare r text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.v(text) to public;
create function pg_temp.reset_limits() returns void language sql as $f$ delete from private.rate_limit_counters $f$;
-- fill: use up a person's write limit for an action in the current window (owner only; the next call is refused).
create function pg_temp.fill(p_action text, p_user text) returns bigint language sql as $f$
  select count(public.consume_rate_limit('write.' || p_action, pg_temp.id(p_user)::text, w.max_hits, w.window_seconds))
  from private.write_limits() w cross join generate_series(1, w.max_hits) where w.action = p_action $f$;
-- ocnt: rows of public.<table> matching a where clause, with the owner's rights.
create function pg_temp.ocnt(p_table text, p_where text default 'true') returns bigint language plpgsql security definer
set search_path = '' as $f$
declare n bigint;
begin
  execute format('select count(*) from public.%I where %s', p_table, p_where) into n;
  return n;
end $f$;
grant execute on function pg_temp.ocnt(text, text) to public;
-- oval: the value of an expression with the owner's rights, as text ('' for null).
create function pg_temp.oval(p_sql text) returns text language plpgsql security definer set search_path = '' as $f$
declare r text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
end $f$;
grant execute on function pg_temp.oval(text) to public;
-- evs: outbox events of a type about an entity (owner's rights).
create function pg_temp.evs(p_type text, p_entity uuid) returns bigint language sql stable security definer set search_path = ''
as $f$ select count(*) from public.outbox_events e where e.type = p_type and e.entity_id = p_entity $f$;
grant execute on function pg_temp.evs(text, uuid) to public;
-- ev: the id of the latest event of a type about an entity (owner's rights).
create function pg_temp.ev(p_type text, p_entity uuid) returns uuid language sql stable security definer set search_path = ''
as $f$ select e.id from public.outbox_events e where e.type = p_type and e.entity_id = p_entity order by e.created_at desc, e.id limit 1 $f$;
grant execute on function pg_temp.ev(text, uuid) to public;
-- cat: the id of an asset category by organization and key.
create function pg_temp.cat(p_org text, p_key text) returns uuid language sql stable security definer set search_path = ''
as $f$ select c.id from public.asset_categories c where c.organization_id = pg_temp.id(p_org) and c.key = p_key $f$;
grant execute on function pg_temp.cat(text, text) to public;
-- today_a1: today's date at A1 (America/New_York).
create function pg_temp.today_a1() returns date language sql stable
as $f$ select (now() at time zone 'America/New_York')::date $f$;
grant execute on function pg_temp.today_a1() to public;
-- module: turn a module on or off at a location (owner).
create function pg_temp.module(p_loc text, p_module text, p_on boolean) returns void language sql as $f$
  insert into public.location_modules (organization_id, location_id, module_key, enabled)
  select l.organization_id, l.id, p_module, p_on from public.locations l where l.id = pg_temp.id(p_loc)
  on conflict (location_id, module_key) do update set enabled = excluded.enabled $f$;
create temp table ids (k text primary key, id uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $f$ select id from ids where k = p_k $f$;
grant execute on function pg_temp.gid(text) to public;
-- keep: remember the uuid an expression returns under a name, and return it as text (or the error).
create function pg_temp.keep(p_k text, p_sql text) returns text language plpgsql as $f$
declare r text;
begin
  r := pg_temp.v(p_sql);
  if r ~ '^[0-9a-f-]{36}$' then
    insert into ids values (p_k, r::uuid) on conflict (k) do update set id = excluded.id;
  end if;
  return r;
end $f$;
grant execute on function pg_temp.keep(text, text) to public;
-- END P5B SETUP

-- f: the value of a scalar statement as text ('null' for NULL), or 'SQLSTATE message [DETAIL]' when it fails.
create function pg_temp.fd(p_sql text) returns text language plpgsql as $f$
declare r text; v_detail text;
begin
  execute p_sql into r;
  return coalesce(r, 'null');
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail;
  return sqlstate || ' ' || sqlerrm || coalesce(' [' || nullif(v_detail, '') || ']', '');
end $f$;
grant execute on function pg_temp.fd(text) to public;
-- A published form made with the owner's rights: template id('ft_<key>'), version 1 id('fv_<key>').
create function pg_temp.mkform(p_key text, p_org text, p_loc text, p_kind text, p_fields jsonb) returns void language sql as $f$
  insert into public.form_templates (id, organization_id, location_id, kind, name)
  values (pg_temp.id('ft_' || p_key), pg_temp.id(p_org), case when p_loc is not null then pg_temp.id(p_loc) end, p_kind, 'Form ' || p_key);
  insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at)
  values (pg_temp.id('fv_' || p_key), pg_temp.id(p_org), pg_temp.id('ft_' || p_key), 1, p_fields, 'published', now());
$f$;
-- The simulated worker (service_role): the task handler of src/domains/workflows and the work order handler of
-- src/domains/maintenance, each with its ledger row. One call drains what is due.
create function pg_temp.run_worker(p_worker text, p_ignore_ledger boolean default false) returns int language plpgsql as $f$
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
      if ev.type = 'checklist.item_failed_maintenance' and not ('work_orders' = any (done)) then
        perform public.create_work_order_from_checklist_event(ev.id);
        perform public.record_outbox_handler(ev.id, 'work_orders');
      end if;
      perform public.complete_outbox_event(ev.id, p_worker);
    end loop;
    exit when got = 0;
  end loop;
  return handled;
end $f$;
grant execute on function pg_temp.run_worker(text, boolean) to public;
-- the work order handler alone, as service_role, for one event
create function pg_temp.handle(p_event uuid) returns text language plpgsql as $f$
declare r text;
begin
  r := public.create_work_order_from_checklist_event(p_event)::text;
  return coalesce(r, 'null');
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.handle(uuid) to public;

-- Assets (owner): a pump in A1's pool, a heater at A2, a heater at B1.
insert into public.assets (id, organization_id, location_id, space_id, category_id, name) values
  (pg_temp.id('pump'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.cat('org_a', 'pool_mechanical'), 'Pool pump'),
  (pg_temp.id('a2_heater'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('space_a2'), pg_temp.cat('org_a', 'hvac'), 'A2 heater'),
  (pg_temp.id('b_heater'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('space_b1'), pg_temp.cat('org_b', 'hvac'), 'B heater');

-- ===========================================================================
-- 1. Form fields: fail_creates_work_order and asset_id (pass_fail, checklists, an asset of the form's organization)
-- ===========================================================================
insert into public.form_templates (id, organization_id, location_id, kind, name) values
  (pg_temp.id('ft_draft'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Draft pool check'),
  (pg_temp.id('ft_orgwide'), pg_temp.id('org_a'), null, 'checklist', 'Org-wide check'),
  (pg_temp.id('ft_inc'), pg_temp.id('org_a'), null, 'incident', 'Incident form');
create function pg_temp.draft(p_template text, p_fields text) returns text language sql as $f$
  select pg_temp.fd(format('select public.save_form_draft(%L, %L)', pg_temp.id(p_template), p_fields)) $f$;
grant execute on function pg_temp.draft(text, text) to public;
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.draft('ft_draft', '[{"key":"ok","label":"OK","type":"yes_no","fail_creates_work_order":true}]'),
  '22023 invalid form fields [field 1: fail_creates_work_order is only for pass_fail fields (true or false)]',
  'fail_creates_work_order is only for pass_fail fields');
select is(pg_temp.draft('ft_draft', '[{"key":"ok","label":"OK","type":"pass_fail","fail_creates_work_order":"yes"}]'),
  '22023 invalid form fields [field 1: fail_creates_work_order is only for pass_fail fields (true or false)]', 'and is true or false');
select is(pg_temp.draft('ft_draft', format('[{"key":"ok","label":"OK","type":"pass_fail","asset_id":"%s"}]', pg_temp.id('pump'))),
  '22023 invalid form fields [field 1: asset_id goes with fail_creates_work_order and is an asset id]', 'asset_id needs fail_creates_work_order');
select is(pg_temp.draft('ft_draft', '[{"key":"ok","label":"OK","type":"pass_fail","fail_creates_work_order":true,"asset_id":"pump"}]'),
  '22023 invalid form fields [field 1: asset_id goes with fail_creates_work_order and is an asset id]', 'asset_id is an id');
select is(pg_temp.draft('ft_draft', format('[{"key":"ok","label":"OK","type":"pass_fail","fail_creates_work_order":true,"asset_id":"%s"}]', pg_temp.id('b_heater'))),
  '22023 invalid form fields [field 1: unknown asset]', 'an asset of another organization is refused');
select is(pg_temp.draft('ft_draft', format('[{"key":"ok","label":"OK","type":"pass_fail","fail_creates_work_order":true,"asset_id":"%s"}]', pg_temp.id('a2_heater'))),
  '22023 invalid form fields [field 1: unknown asset]', 'an asset at another location than the form''s is refused');
select is(pg_temp.draft('ft_draft', format('[{"key":"ok","label":"OK","type":"pass_fail","fail_creates_work_order":true,"asset_id":"%s"}]', gen_random_uuid())),
  '22023 invalid form fields [field 1: unknown asset]', 'an unknown asset is refused');
select is(pg_temp.draft('ft_inc', '[{"key":"ok","label":"OK","type":"pass_fail","fail_creates_work_order":true}]'),
  '22023 invalid form fields [field 1: only a checklist can open work orders]', 'an incident form cannot open work orders');
select is(pg_temp.draft('ft_orgwide', format('[{"key":"ok","label":"OK","type":"pass_fail","fail_creates_work_order":true,"asset_id":"%s"}]', pg_temp.id('a2_heater'))),
  '22023 invalid form fields [field 1: a form for every location cannot name an asset]',
  'an organization-wide checklist cannot name an asset (20261212000200, L4)');
select matches(pg_temp.draft('ft_draft', format('[{"key":"ok","label":"Pump OK","type":"pass_fail","fail_creates_work_order":true,"fail_creates_task":true,"asset_id":"%s"}]',
  pg_temp.id('pump'))), '^[0-9a-f-]{36}$', 'twin: the pump of the form''s location, with both flags, saves');
select pg_temp.act_as('postgres');
update public.assets set status = 'retired' where id = pg_temp.id('pump');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select public.publish_form_draft(%L)', pg_temp.id('ft_draft'))), '22023 invalid form fields [field 1: unknown asset]',
  'publishing is refused once the asset was retired since the draft was saved');
select pg_temp.act_as('postgres');
update public.assets set status = 'in_service' where id = pg_temp.id('pump');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.fd(format('select public.publish_form_draft(%L)', pg_temp.id('ft_draft'))), '^[0-9a-f-]{36}$', 'and allowed again once it is back');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- 2. The gate: a failed item marked fail_creates_work_order makes exactly one work order
--   pump_ok:     pass_fail, fail_creates_work_order, asset pump
--   floor_dry:   pass_fail, no flag
--   rail_secure: pass_fail, fail_creates_task and fail_creates_work_order (no asset)
-- ===========================================================================
select pg_temp.mkform('gate', 'org_a', 'loc_a1', 'checklist', format('[
  {"key":"pump_ok","label":"Pump running quietly","type":"pass_fail","fail_creates_work_order":true,"asset_id":"%s"},
  {"key":"floor_dry","label":"Floor dry","type":"pass_fail"},
  {"key":"rail_secure","label":"Rail secure","type":"pass_fail","fail_creates_task":true,"fail_creates_work_order":true}]', pg_temp.id('pump'))::jsonb);
insert into public.task_templates (id, organization_id, location_id, title, default_priority, due_offset_minutes, assign_to) values
  (pg_temp.id('tpl_fix'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Fix the failed check', 'high', 60, 'none');
insert into public.workflow_rules (id, organization_id, location_id, name, event_type, condition, task_template_id) values
  (pg_temp.id('rule_fail'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Failed check -> fix it', 'checklist.item_failed', '{}', pg_temp.id('tpl_fix'));
update public.workflow_rules set enabled = true where id = pg_temp.id('rule_fail');
select ok(not ('checklist.item_failed_maintenance' = any (private.workflow_trigger_types())),
  'checklist.item_failed_maintenance is not a workflow trigger (it opens work orders, not tasks)');

insert into ids values ('cs1', gen_random_uuid());
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('run1', format('public.submit_checklist_run(%L, null, %L, %L, null, %L)', '{"pump_ok":"fail","floor_dry":"fail","rail_secure":"fail"}',
  pg_temp.id('ft_gate'), pg_temp.id('loc_a1'), pg_temp.gid('cs1'))), '^[0-9a-f-]{36}$', 'staff A1 submits the check with all three items failed');
select is(pg_temp.evs('checklist.item_failed_maintenance', pg_temp.gid('run1')), 2::bigint,
  'two checklist.item_failed_maintenance events: pump_ok and rail_secure (floor_dry has no flag)');
select is(pg_temp.evs('checklist.item_failed', pg_temp.gid('run1')), 1::bigint, 'and one checklist.item_failed: rail_secure');
select is(pg_temp.oval(format($q$(select string_agg(e.payload ->> 'item_key' || '=' || coalesce(e.payload ->> 'asset_id', 'none'), ',' order by e.payload ->> 'item_key')
                                  from public.outbox_events e where e.type = 'checklist.item_failed_maintenance' and e.entity_id = %L)$q$, pg_temp.gid('run1'))),
  'pump_ok=' || pg_temp.id('pump') || ',rail_secure=none', 'each names its item and the field''s asset (or none)');
select is(pg_temp.oval(format($q$(select string_agg(distinct k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k
                                  where e.type = 'checklist.item_failed_maintenance' and e.entity_id = %L)$q$, pg_temp.gid('run1'))),
  'anchor_at,asset_id,item_key,location_id,run_id,space_id', 'the payload: run_id, location_id, space_id, item_key, asset_id, anchor_at (no answer, no label)');
select is(pg_temp.v(format('public.submit_checklist_run(%L, null, %L, %L, null, %L)', '{"pump_ok":"fail","floor_dry":"fail","rail_secure":"fail"}',
  pg_temp.id('ft_gate'), pg_temp.id('loc_a1'), pg_temp.gid('cs1'))), pg_temp.gid('run1')::text, 'an offline retry gives the same run back');
select is(pg_temp.evs('checklist.item_failed_maintenance', pg_temp.gid('run1')), 2::bigint, 'and emits nothing more');
select is(pg_temp.ocnt('work_orders'), 0::bigint, 'no work order before the worker runs (work orders come from events, never inline)');

select pg_temp.act_as('service_role');
select cmp_ok(pg_temp.run_worker('w1'), '>=', 4, 'the worker drains the events');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('work_orders', format('source_checklist_run_id = %L', pg_temp.gid('run1'))), 2::bigint, 'exactly two work orders: one per flagged failed item');
select is(pg_temp.ocnt('work_orders', format('source_checklist_run_id = %L and source_item_key = %L', pg_temp.gid('run1'), 'floor_dry')), 0::bigint,
  'none for floor_dry (no flag)');
select is((select w.title || '|' || w.source || '|' || (w.asset_id = pg_temp.id('pump')) || '|' || (w.space_id = pg_temp.id('space_a1')) || '|'
                  || coalesce(w.assigned_person_id::text, 'nobody') || '|' || w.status || '|' || coalesce(w.created_by_person_id::text, 'system')
           from public.work_orders w where w.source_checklist_run_id = pg_temp.gid('run1') and w.source_item_key = 'pump_ok'),
  'Pump running quietly|checklist|true|true|nobody|open|system',
  'the pump work order: titled with the field''s label, for its asset, in the asset''s space, unassigned, open, made by the system');
select is((select count(*) from public.work_order_updates u join public.work_orders w on w.id = u.work_order_id
           where w.source_checklist_run_id = pg_temp.gid('run1') and u.kind = 'created'), 2::bigint, 'each with its created history row');
select is(pg_temp.ocnt('tasks'), 1::bigint, 'a field with both flags: one task (from checklist.item_failed) ...');
select is(pg_temp.ocnt('work_orders', format('source_checklist_run_id = %L and source_item_key = %L', pg_temp.gid('run1'), 'rail_secure')), 1::bigint,
  '... and one work order (from checklist.item_failed_maintenance)');
insert into ids select 'wo_pump', w.id from public.work_orders w where w.source_checklist_run_id = pg_temp.gid('run1') and w.source_item_key = 'pump_ok';
insert into ids select 'ev_pump', e.id from public.outbox_events e
  where e.type = 'checklist.item_failed_maintenance' and e.entity_id = pg_temp.gid('run1') and e.payload ->> 'item_key' = 'pump_ok';
create temp table snap as select (select count(*) from public.work_orders) as wo, (select count(*) from public.work_order_updates) as upd,
  (select count(*) from public.outbox_events) as evs;
grant select on snap to public;
select pg_temp.act_as('service_role');
select is(pg_temp.handle(pg_temp.gid('ev_pump')), pg_temp.gid('wo_pump')::text, 'the handler run again gives the same work order back');
select is(pg_temp.handle(pg_temp.gid('ev_pump')), pg_temp.gid('wo_pump')::text, 'and again');
select pg_temp.act_as('postgres');
select is((select count(*) from public.work_orders) || ' ' || (select count(*) from public.work_order_updates) || ' ' || (select count(*) from public.outbox_events),
  (select wo || ' ' || upd || ' ' || evs from snap), 'it created nothing new: no work order, no history row, no event');
update public.outbox_events set status = 'pending', processed_at = null, attempts = 0, next_attempt_at = now() where entity_id = pg_temp.gid('run1');
select pg_temp.act_as('service_role');
select cmp_ok(pg_temp.run_worker('w2', true), '>=', 4, 'the whole worker runs again over the same events, with no ledger (a crash before it was written)');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('work_orders', format('source_checklist_run_id = %L', pg_temp.gid('run1'))), 2::bigint, 'still exactly two work orders');

-- A forged or stale event makes nothing.
insert into public.outbox_events (id, organization_id, location_id, type, entity_table, entity_id, correlation_id, payload) values
  (pg_temp.id('ev_floor'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist.item_failed_maintenance', 'checklist_runs', pg_temp.gid('run1'),
   pg_temp.id('ev_floor'), jsonb_build_object('run_id', pg_temp.gid('run1'), 'item_key', 'floor_dry')),
  (pg_temp.id('ev_wrong_org'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), 'checklist.item_failed_maintenance', 'checklist_runs', pg_temp.gid('run1'),
   pg_temp.id('ev_wrong_org'), jsonb_build_object('run_id', pg_temp.gid('run1'), 'item_key', 'pump_ok')),
  (pg_temp.id('ev_other_type'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist.item_failed', 'checklist_runs', pg_temp.gid('run1'),
   pg_temp.id('ev_other_type'), jsonb_build_object('run_id', pg_temp.gid('run1'), 'item_key', 'floor_dry'));
select pg_temp.act_as('service_role');
select is(pg_temp.handle(pg_temp.id('ev_floor')), 'null', 'an event for an item without the flag makes nothing');
select is(pg_temp.handle(pg_temp.id('ev_wrong_org')), 'null', 'an event of another organization than the run''s makes nothing');
select is(pg_temp.handle(pg_temp.id('ev_other_type')), 'null', 'an event of another type makes nothing');
select is(pg_temp.handle(gen_random_uuid()), 'null', 'an unknown event makes nothing');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('work_orders', format('source_checklist_run_id = %L', pg_temp.gid('run1'))), 2::bigint, 'still two');

-- A run with only floor_dry failed (no flag) and one with everything passed: no event, no work order.
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('run2', format('public.submit_checklist_run(%L, null, %L, %L, null, %L)', '{"pump_ok":"pass","floor_dry":"fail","rail_secure":"pass"}',
  pg_temp.id('ft_gate'), pg_temp.id('loc_a1'), gen_random_uuid())), '^[0-9a-f-]{36}$', 'staff A1 submits with only floor_dry failed');
select is(pg_temp.evs('checklist.item_failed_maintenance', pg_temp.gid('run2')), 0::bigint, 'an item without the flag emits no work order event');

-- Maintenance switched off at A1: the event is still written, the handler makes nothing.
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'maintenance', false);
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('run3', format('public.submit_checklist_run(%L, null, %L, %L, null, %L)', '{"pump_ok":"fail","floor_dry":"pass","rail_secure":"pass"}',
  pg_temp.id('ft_gate'), pg_temp.id('loc_a1'), gen_random_uuid())), '^[0-9a-f-]{36}$', 'with maintenance off at A1, staff A1 fails the pump');
select pg_temp.act_as('service_role');
select is(pg_temp.handle(pg_temp.ev('checklist.item_failed_maintenance', pg_temp.gid('run3'))), 'null', 'the handler makes no work order there');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'maintenance', true);
-- An asset archived since publish: the work order is made without it.
update public.assets set archived_at = now() where id = pg_temp.id('pump');
select pg_temp.act_as('service_role');
select matches(pg_temp.handle(pg_temp.ev('checklist.item_failed_maintenance', pg_temp.gid('run3'))), '^[0-9a-f-]{36}$',
  'back on, the same event makes its work order');
select pg_temp.act_as('postgres');
select is((select coalesce(w.asset_id::text, 'none') from public.work_orders w where w.source_checklist_run_id = pg_temp.gid('run3')), 'none',
  'without the pump, which was archived in between');
update public.assets set archived_at = null where id = pg_temp.id('pump');

-- At most 20 work order events per run.
select pg_temp.mkform('many', 'org_a', 'loc_a1', 'checklist',
  (select jsonb_agg(jsonb_build_object('key', 'i' || g, 'label', 'Item ' || g, 'type', 'pass_fail', 'fail_creates_work_order', true) order by g)
   from generate_series(1, 25) g));
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('run_many', format('public.submit_checklist_run(%L, null, %L, %L, null, %L)',
  (select jsonb_object_agg('i' || g, 'fail') from generate_series(1, 25) g), pg_temp.id('ft_many'), pg_temp.id('loc_a1'), gen_random_uuid())), '^[0-9a-f-]{36}$',
  'staff A1 fails 25 flagged items in one run');
select is(pg_temp.evs('checklist.item_failed_maintenance', pg_temp.gid('run_many')), 15::bigint,
  'at most 15 work order events per person per hour (20261212000200), below the 20 per run');
select is(pg_temp.oval(format('(select events_capped from public.checklist_runs where id = %L)', pg_temp.gid('run_many'))), 'true', 'and the run is marked events_capped');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select count(public.consume_rate_limit('checklists.item_failed_maintenance', pg_temp.id('org_a')::text || ':' || pg_temp.id('loc_a1')::text, 60, 3600))
from generate_series(1, 60);
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('run_cap', format('public.submit_checklist_run(%L, null, %L, %L, null, %L)', '{"pump_ok":"fail","floor_dry":"pass","rail_secure":"pass"}',
  pg_temp.id('ft_gate'), pg_temp.id('loc_a1'), gen_random_uuid())), '^[0-9a-f-]{36}$', 'over the location''s hourly cap of 60 the run still saves');
select is(pg_temp.evs('checklist.item_failed_maintenance', pg_temp.gid('run_cap')) || ' ' || pg_temp.oval(format('(select events_capped from public.checklist_runs where id = %L)', pg_temp.gid('run_cap'))),
  '0 true', 'with no work order event, marked events_capped');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- 3. Preventive plans: maintenance admin; the daily sweep is idempotent
-- ===========================================================================
create function pg_temp.plan(p_asset text, p_title text, p_count int, p_unit text, p_next date, p_assignee text default null, p_id uuid default null)
returns text language sql stable as $f$
  select format('public.save_maintenance_plan(%L::uuid, %L, %s, %L, %L::date, %L::uuid, %L, %L::uuid)', pg_temp.id(p_asset), p_title, p_count, p_unit, p_next,
                case when p_assignee is not null then pg_temp.id(p_assignee) end, 'normal', p_id)
$f$;
grant execute on function pg_temp.plan(text, text, int, text, date, text, uuid) to public;
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(pg_temp.plan('pump', 'Check the pump', 1, 'month', pg_temp.today_a1())), '^ERR 42501', 'staff A1 cannot make a plan');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.v(pg_temp.plan('pump', 'Check the pump', 1, 'month', pg_temp.today_a1())), '^ERR 42501', 'org admin B cannot make one for org A''s asset');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.plan('a2_heater', 'Check the heater', 1, 'month', pg_temp.today_a1())), '^ERR 42501', 'manager A1 cannot plan for an asset at A2');
select matches(pg_temp.v(pg_temp.plan('pump', 'Check the pump', 0, 'month', pg_temp.today_a1())), '^ERR 22023', 'an interval of 0 is refused');
select matches(pg_temp.v(pg_temp.plan('pump', 'Check the pump', 366, 'day', pg_temp.today_a1())), '^ERR 22023', 'an interval over 365 is refused');
select matches(pg_temp.v(pg_temp.plan('pump', 'Check the pump', 1, 'year', pg_temp.today_a1())), '^ERR 22023', 'an unknown unit is refused');
select matches(pg_temp.v(pg_temp.plan('pump', 'Check the pump', 1, 'month', pg_temp.today_a1() + 2000)), '^ERR 22023', 'a first due date more than 5 years ahead is refused');
select matches(pg_temp.v(pg_temp.plan('pump', 'Check the pump', 1, 'month', pg_temp.today_a1(), 'p_staff_a2')), '^ERR 22023 that person cannot',
  'a default owner who cannot take work orders at A1 is refused');
select matches(pg_temp.keep('plan_m', pg_temp.plan('pump', 'Monthly pump check', 1, 'month', pg_temp.today_a1())), '^[0-9a-f-]{36}$',
  'manager A1 plans a monthly pump check, due today');
select matches(pg_temp.keep('plan_w', pg_temp.plan('pump', 'Weekly strainer clean', 1, 'week', pg_temp.today_a1() - 15, 'p_staff_a1')), '^[0-9a-f-]{36}$',
  'and a weekly strainer clean, owned by staff A1, last due 15 days ago (two weeks missed)');
select matches(pg_temp.keep('plan_later', pg_temp.plan('pump', 'Yearly service', 12, 'month', pg_temp.today_a1() + 30)), '^[0-9a-f-]{36}$',
  'and a yearly service, due in 30 days');
select is(pg_temp.cnt('maintenance_plans'), 3::bigint, 'manager A1 reads the three plans');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('maintenance_plans'), 0::bigint, 'staff A1 reads none');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.plan('pump', 'Yearly pump service', 12, 'month', pg_temp.today_a1() + 30, null, pg_temp.gid('plan_later'))),
  pg_temp.gid('plan_later')::text, 'manager A1 renames the yearly plan');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v('public.open_preventive_work_orders()'), '^ERR 42501', 'a signed-in user cannot run the sweep');

select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_preventive_work_orders()'), '2', 'the sweep opens 2 work orders: the monthly and the weekly plan (the yearly one is not due)');
select pg_temp.act_as('postgres');
select is((select string_agg(w.title || '|' || (w.plan_due_on - pg_temp.today_a1()) || '|' || (w.due_on = w.plan_due_on) || '|' || coalesce(w.assigned_person_id = pg_temp.id('p_staff_a1'), false),
                             ',' order by w.title)
           from public.work_orders w where w.source = 'preventive'),
  'Monthly pump check|0|true|false,Weekly strainer clean|-15|true|true',
  'one per plan, for its due date (the weekly one for the oldest missed date only), the weekly one owned by staff A1');
select is((select (p.next_due_on - pg_temp.today_a1())::text from public.maintenance_plans p where p.id = pg_temp.gid('plan_w')), '6',
  'the weekly plan moves to the first date of its series after today (15 days ago + 3 weeks)');
select is((select p.next_due_on = (pg_temp.today_a1() + interval '1 month')::date from public.maintenance_plans p where p.id = pg_temp.gid('plan_m')), true,
  'the monthly plan moves a month on');
select is(pg_temp.ocnt('outbox_events', format('type = ''work_order.assigned'' and entity_id in (select id from public.work_orders where maintenance_plan_id = %L)',
  pg_temp.gid('plan_w'))), 1::bigint, 'the owned one emits work_order.assigned');
select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_preventive_work_orders()'), '0', 'run again: nothing is due, nothing opens');
select pg_temp.act_as('postgres');
update public.maintenance_plans set next_due_on = pg_temp.today_a1() where id = pg_temp.gid('plan_m');
select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_preventive_work_orders()'), '0', 'a plan due again on a date it already opened (a run that crashed before moving it) opens nothing new');
select pg_temp.act_as('postgres');
select is(pg_temp.ocnt('work_orders', 'source = ''preventive'''), 2::bigint, 'still two preventive work orders');
select is((select p.next_due_on > pg_temp.today_a1() from public.maintenance_plans p where p.id = pg_temp.gid('plan_m')), true, 'and the plan moved on anyway');

-- Skipped: an archived plan, a retired asset, maintenance off at the location; an owner who left is not given the work order.
update public.maintenance_plans set next_due_on = pg_temp.today_a1() - 1 where id in (pg_temp.gid('plan_m'), pg_temp.gid('plan_w'));
select pg_temp.module('loc_a1', 'maintenance', false);
select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_preventive_work_orders()'), '0', 'with maintenance off at A1 the sweep skips its plans');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'maintenance', true);
update public.assets set status = 'retired' where id = pg_temp.id('pump');
select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_preventive_work_orders()'), '0', 'the plans of a retired asset are skipped');
select pg_temp.act_as('postgres');
update public.assets set status = 'in_service' where id = pg_temp.id('pump');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(format('public.archive_maintenance_plan(%L)', pg_temp.gid('plan_m'))), '^$', 'manager A1 archives the monthly plan');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(format('public.archive_maintenance_plan(%L)', pg_temp.gid('plan_w'))), '^ERR 42501', 'staff A1 cannot archive a plan');
select pg_temp.act_as('postgres');
update public.role_assignments set location_id = pg_temp.id('loc_a2') where id = pg_temp.id('ra_staff_a1');
select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_preventive_work_orders(1)'), '1', 'the sweep opens the weekly plan only (the monthly one is archived), one plan per run at most');
select pg_temp.act_as('postgres');
select is((select coalesce(w.assigned_person_id::text, 'nobody') from public.work_orders w where w.maintenance_plan_id = pg_temp.gid('plan_w') and w.plan_due_on = pg_temp.today_a1() - 1),
  'nobody', 'staff A1 moved to A2, so the work order at A1 is not given to them');
update public.role_assignments set location_id = pg_temp.id('loc_a1') where id = pg_temp.id('ra_staff_a1');
select is(pg_temp.ocnt('work_orders', format('maintenance_plan_id = %L', pg_temp.gid('plan_m'))), 1::bigint, 'the archived plan opened nothing more');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(format('public.archive_maintenance_plan(%L, false)', pg_temp.gid('plan_m'))), '^$', 'manager A1 restores it');
select matches(pg_temp.v(pg_temp.plan('pump', 'Wrong asset', 1, 'month', pg_temp.today_a1(), null, pg_temp.gid('plan_m'))), '^[0-9a-f-]{36}$',
  'and changes its title');
select pg_temp.act_as('postgres');
insert into public.assets (id, organization_id, location_id, space_id, category_id, name) values
  (pg_temp.id('pump2'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.cat('org_a', 'pool_mechanical'), 'Spare pump');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.plan('pump2', 'Moved plan', 1, 'month', pg_temp.today_a1(), null, pg_temp.gid('plan_m'))), '^ERR 22023 the asset of a plan cannot change',
  'a plan''s asset cannot change');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
