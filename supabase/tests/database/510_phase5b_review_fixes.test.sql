-- Phase 5b review fixes (20261212000200_equipment_and_maintenance_review_fixes): M1 the out-of-service reason (audit redaction,
-- booking_space_warnings without equipment view or with equipment off), M2 the shared caps (15 work order events per person per
-- hour below the location's 60, open_missed_checklist_work_orders for what a cap held back, maintenance.requested only for urgent
-- requests, admin_attention counting capped urgent requests), L1 add_work_order_update's submission id, L2 monthly plans from an
-- anchor (Jan 31 -> Feb 28 -> Mar 31), L4 no asset on a form for every location.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(91);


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

-- Assets (owner): a pump in A1's pool (out of service), a heater at A2.
insert into public.assets (id, organization_id, location_id, space_id, category_id, name) values
  (pg_temp.id('pump'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.cat('org_a', 'pool_mechanical'), 'Pool pump'),
  (pg_temp.id('a2_heater'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('space_a2'), pg_temp.cat('org_a', 'hvac'), 'A2 heater');
-- wcnt: work orders of a run (owner's rights).
create function pg_temp.wcnt(p_run uuid) returns bigint language sql stable security definer set search_path = ''
as $f$ select count(*) from public.work_orders w where w.source_checklist_run_id = p_run $f$;
grant execute on function pg_temp.wcnt(uuid) to public;
-- submit: the SQL of an on-the-spot submit_checklist_run of form ft_<form> at A1 with every item in p_fail failed.
create function pg_temp.submit(p_form text, p_fail text[]) returns text language sql stable as $f$
  select format('public.submit_checklist_run(%L, null, %L, %L, null, %L)',
                (select coalesce(jsonb_object_agg(k, 'fail'), '{}'::jsonb) from unnest(p_fail) k), pg_temp.id('ft_' || p_form), pg_temp.id('loc_a1'),
                gen_random_uuid())
$f$;
grant execute on function pg_temp.submit(text, text[]) to public;
-- a form ft_flood at A1: 20 pass_fail items i1..i20, every one flagged fail_creates_work_order
select pg_temp.mkform('flood', 'org_a', 'loc_a1', 'checklist',
  (select jsonb_agg(jsonb_build_object('key', 'i' || g, 'label', 'Item ' || g, 'type', 'pass_fail', 'fail_creates_work_order', true) order by g)
   from generate_series(1, 20) g));
-- a form ft_one at A1: one flagged item (with the pump) and one without the flag
select pg_temp.mkform('one', 'org_a', 'loc_a1', 'checklist', format('[
  {"key":"pump_ok","label":"Pump running","type":"pass_fail","fail_creates_work_order":true,"asset_id":"%s"},
  {"key":"floor_dry","label":"Floor dry","type":"pass_fail"}]', pg_temp.id('pump'))::jsonb);
create function pg_temp.items(n int) returns text[] language sql immutable as $f$ select array(select 'i' || g from generate_series(1, n) g) $f$;
grant execute on function pg_temp.items(int) to public;

-- ===========================================================================
-- M1. The out-of-service reason: redacted in the audit log; booking_space_warnings gives it only to
--     equipment viewers, and nothing at all while equipment is off at the location
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.set_asset_status(%L, %L, %L)', pg_temp.id('pump'), 'out_of_service', 'Seal leaking near Sam')), '',
  'manager A1 marks the pump out of service with a reason');
select pg_temp.act_as('postgres');
select cmp_ok((select count(*) from public.audit_log a where a.table_name = 'assets' and a.row_id = pg_temp.id('pump')::text), '>=', 1::bigint,
  'the change is in the audit log');
select is((select count(*) from public.audit_log a where a.table_name = 'assets' and a.row_id = pg_temp.id('pump')::text
           and (coalesce(a.new_row::text, '') ilike '%seal leaking%' or coalesce(a.old_row::text, '') ilike '%seal leaking%')), 0::bigint,
  'but never the reason (assets.out_of_service_reason is redacted)');
create function pg_temp.warn(p_space text) returns text language plpgsql as $f$
declare r text;
begin
  select coalesce(string_agg(w.asset_name || ':' || coalesce(w.out_of_service_reason, 'no reason'), ', ' order by w.asset_name), '')
    into r from public.booking_space_warnings(pg_temp.id('loc_a1'), pg_temp.id(p_space), now() + interval '1 day', now() + interval '25 hours') w;
  return r;
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.warn(text) to public;
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.warn('space_a1'), 'Pool pump:Seal leaking near Sam', 'staff A1 (equipment view) sees the asset and the reason');
select pg_temp.act_as('postgres');
insert into public.user_permissions (id, organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('up_noequip'), pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'equipment', 'none');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.warn('space_a1'), 'Pool pump:no reason', 'without equipment view, staff A1 still gets the warning (the asset name) but no reason');
select is(pg_temp.warn('space_a1_lane'), 'Pool pump:no reason', 'also for a child space (the pump is in its parent)');
select pg_temp.act_as('postgres');
delete from public.user_permissions where id = pg_temp.id('up_noequip');
select pg_temp.module('loc_a1', 'equipment', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.warn('space_a1'), '', 'with equipment off at A1: no rows at all');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.warn('space_a1'), '', 'not even for the org admin');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'equipment', true);
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.warn('space_a1'), 'ERR 42501 not allowed', 'staff A2 (no facility_schedule at A1) is still refused');
select pg_temp.act_as('postgres');
update public.assets set status = 'in_service', out_of_service_reason = null where id = pg_temp.id('pump');
select pg_temp.reset_limits();

-- ===========================================================================
-- M2a. checklist.item_failed_maintenance: 15 per person per hour, below the location's 60
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('flood1', pg_temp.submit('flood', pg_temp.items(20))), '^[0-9a-f-]{36}$', 'staff A1 fails 20 flagged items in one run');
select is(pg_temp.evs('checklist.item_failed_maintenance', pg_temp.gid('flood1')), 15::bigint, 'only 15 work order events go out (the person''s hourly cap)');
select is(pg_temp.oval(format('(select events_capped from public.checklist_runs where id = %L)', pg_temp.gid('flood1'))), 'true',
  'and the run says events_capped');
select matches(pg_temp.keep('flood2', pg_temp.submit('flood', pg_temp.items(3))), '^[0-9a-f-]{36}$', 'staff A1 fails 3 more in another run');
select is(pg_temp.evs('checklist.item_failed_maintenance', pg_temp.gid('flood2')) || ' ' ||
          pg_temp.oval(format('(select events_capped from public.checklist_runs where id = %L)', pg_temp.gid('flood2'))),
  '0 true', 'none of them: staff A1 is over their cap this hour (the run still saves, events_capped)');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('mgr1', pg_temp.submit('one', array['pump_ok', 'floor_dry'])), '^[0-9a-f-]{36}$', 'manager A1 fails the pump check');
select is(pg_temp.evs('checklist.item_failed_maintenance', pg_temp.gid('mgr1')) || ' ' ||
          pg_temp.oval(format('(select events_capped from public.checklist_runs where id = %L)', pg_temp.gid('mgr1'))),
  '1 false', 'manager A1''s item goes out: staff A1 could not use up the location''s cap');
-- So far the location has spent 16 (15 + 1): staff A1's held-back items spent none of it. 43 more leave exactly one.
select pg_temp.act_as('postgres');
select count(public.consume_rate_limit('checklists.item_failed_maintenance', pg_temp.id('org_a')::text || ':' || pg_temp.id('loc_a1')::text, 60, 3600))
from generate_series(1, 43);
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('mgr2', pg_temp.submit('one', array['pump_ok'])), '^[0-9a-f-]{36}$', 'manager A1 fails the pump check again');
select is(pg_temp.evs('checklist.item_failed_maintenance', pg_temp.gid('mgr2')), 1::bigint,
  'it is the 60th of the location this hour: an item held back by the person cap spent nothing of the location''s');
select matches(pg_temp.keep('mgr3', pg_temp.submit('one', array['pump_ok'])), '^[0-9a-f-]{36}$', 'and once more');
select is(pg_temp.evs('checklist.item_failed_maintenance', pg_temp.gid('mgr3')) || ' ' ||
          pg_temp.oval(format('(select events_capped from public.checklist_runs where id = %L)', pg_temp.gid('mgr3'))),
  '0 true', 'the 61st: over the location''s cap, events_capped');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- M2b. open_missed_checklist_work_orders: the work orders a cap held back (service_role, hourly)
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v('public.open_missed_checklist_work_orders()'), '^ERR 42501', 'a signed-in user cannot run the recovery');
select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_missed_checklist_work_orders(0)'), 'ERR 22023 invalid limit', 'a limit of 0 is refused');
select is(pg_temp.v('public.open_missed_checklist_work_orders(1)'), '1', 'with a limit of 1 it opens one work order');
select is(pg_temp.wcnt(pg_temp.gid('flood1')) + pg_temp.wcnt(pg_temp.gid('flood2')) + pg_temp.wcnt(pg_temp.gid('mgr3')), 1::bigint,
  'for one item of a capped run');
select is(pg_temp.v('public.open_missed_checklist_work_orders()'), '23',
  'then the other 23: the rest of the 20 of the first flood run, the 3 of the second, the 1 of manager A1''s capped run');
select is(pg_temp.wcnt(pg_temp.gid('flood1')) || ' ' || pg_temp.wcnt(pg_temp.gid('flood2')) || ' ' || pg_temp.wcnt(pg_temp.gid('mgr3')) || ' ' ||
          pg_temp.wcnt(pg_temp.gid('mgr1')) || ' ' || pg_temp.wcnt(pg_temp.gid('mgr2')),
  '20 3 1 0 0', 'every flagged failed item of a capped run has its work order; runs that were not capped wait for their events');
select is(pg_temp.ocnt('work_orders', format('source_checklist_run_id = %L and source_item_key = %L', pg_temp.gid('mgr3'), 'floor_dry')), 0::bigint,
  'an item without the flag gets none');
select pg_temp.act_as('postgres');
select is((select w.title || '|' || w.source || '|' || (w.asset_id = pg_temp.id('pump')) || '|' || coalesce(w.assigned_person_id::text, 'nobody')
           from public.work_orders w where w.source_checklist_run_id = pg_temp.gid('mgr3')),
  'Pump running|checklist|true|nobody', 'made like the event handler makes it: the label, the field''s asset, unassigned');
select is((select count(*) from public.work_order_updates u join public.work_orders w on w.id = u.work_order_id
           where w.source_checklist_run_id in (pg_temp.gid('flood1'), pg_temp.gid('flood2'), pg_temp.gid('mgr3')) and u.kind = 'created'), 24::bigint,
  'each with its created history row');
select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_missed_checklist_work_orders()'), '0', 'run again: nothing more');
select pg_temp.act_as('service_role');
select cmp_ok(pg_temp.run_worker('w1'), '>=', 17, 'the worker then drains the events that did go out');
select is(pg_temp.wcnt(pg_temp.gid('flood1')) || ' ' || pg_temp.wcnt(pg_temp.gid('mgr1')) || ' ' || pg_temp.wcnt(pg_temp.gid('mgr2')),
  '20 1 1', 'no second work order for an item the recovery opened first; the uncapped runs get theirs from their events');
-- Older than 48 hours, maintenance off, an archived location: left alone.
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('old', pg_temp.submit('one', array['pump_ok'])), '^[0-9a-f-]{36}$', 'staff A1 fails the pump check (a fresh hour)');
select pg_temp.act_as('postgres');
set session_replication_role = replica;
update public.checklist_runs set events_capped = true, completed_at = now() - interval '49 hours' where id = pg_temp.gid('old');
delete from public.outbox_events where entity_id = pg_temp.gid('old');
set session_replication_role = origin;
select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_missed_checklist_work_orders()') || ' ' || pg_temp.wcnt(pg_temp.gid('old')), '0 0',
  'a capped run completed more than 48 hours ago is left alone');
select pg_temp.act_as('postgres');
set session_replication_role = replica;
update public.checklist_runs set completed_at = now() - interval '47 hours' where id = pg_temp.gid('old');
set session_replication_role = origin;
select pg_temp.module('loc_a1', 'maintenance', false);
select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_missed_checklist_work_orders()') || ' ' || pg_temp.wcnt(pg_temp.gid('old')), '0 0',
  'with maintenance off at A1, nothing is opened there');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'maintenance', true);
select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_missed_checklist_work_orders()'), '1', 'back on, within 48 hours: the sweep opens one work order');
select is(pg_temp.wcnt(pg_temp.gid('old')), 1::bigint, 'the capped run''s');
select pg_temp.act_as_service('u_orgadmin_a');
select matches(pg_temp.v('public.open_missed_checklist_work_orders()'), '^ERR 42501', 'service_role carrying a user JWT is refused');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- M2c. maintenance.requested: only urgent requests spend the location's cap; admin_attention counts every urgent one
-- ===========================================================================
create function pg_temp.rq(p_cs uuid, p_urgency text) returns text language sql stable as $f$
  select format('public.report_maintenance_problem(%L::uuid, %L, %L::uuid, %L)', pg_temp.id('loc_a1'), 'Something is wrong', p_cs, p_urgency)
$f$;
grant execute on function pg_temp.rq(uuid, text) to public;
select pg_temp.act_as('postgres');
select count(public.consume_rate_limit('maintenance.requested', pg_temp.id('org_a')::text || ':' || pg_temp.id('loc_a1')::text, 30, 3600))
from generate_series(1, 29);
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('rq_low', pg_temp.rq(gen_random_uuid(), 'low')), '^[0-9a-f-]{36}$', 'staff A1 reports a low problem');
select matches(pg_temp.keep('rq_n1', pg_temp.rq(gen_random_uuid(), 'normal')), '^[0-9a-f-]{36}$', 'and two normal ones');
select matches(pg_temp.keep('rq_n2', pg_temp.rq(gen_random_uuid(), 'normal')), '^[0-9a-f-]{36}$', '(the second)');
select is((select string_agg(pg_temp.evs('maintenance.requested', pg_temp.gid(k)) || ':' ||
                             pg_temp.oval(format('(select events_capped from public.maintenance_requests where id = %L)', pg_temp.gid(k))), ' ' order by k)
           from unnest(array['rq_low', 'rq_n1', 'rq_n2']) k),
  '0:false 0:false 0:false', 'none of them emits maintenance.requested, and none is events_capped');
select matches(pg_temp.keep('rq_u1', pg_temp.rq(gen_random_uuid(), 'urgent')), '^[0-9a-f-]{36}$', 'staff A1 reports an urgent problem');
select is(pg_temp.evs('maintenance.requested', pg_temp.gid('rq_u1')), 1::bigint,
  'it goes out as the 30th of the hour: the three ordinary reports spent none of the cap');
select matches(pg_temp.keep('rq_u2', pg_temp.rq(gen_random_uuid(), 'urgent')), '^[0-9a-f-]{36}$', 'another urgent one');
select is(pg_temp.evs('maintenance.requested', pg_temp.gid('rq_u2')) || ':' ||
          pg_temp.oval(format('(select events_capped from public.maintenance_requests where id = %L)', pg_temp.gid('rq_u2'))),
  '0:true', 'over the cap: saved without the event, events_capped');
select pg_temp.act_as('u_manager_a1');
select is((select a.open_urgent_requests from public.admin_attention(pg_temp.id('loc_a1')) a), 2::bigint,
  'admin_attention counts both new urgent requests, the capped one included');
select pg_temp.act_as('postgres');
select pg_temp.fill('maintenance_report', 'u_staff_a1');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(pg_temp.rq(gen_random_uuid(), 'normal')), '^ERR PT429', 'the per-person write limit still holds for ordinary reports');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- L1. add_work_order_update: an optional submission id, replayed like a problem report
-- ===========================================================================
select is((select string_agg(p.oid::regprocedure::text, ', ') from pg_proc p where p.proname = 'add_work_order_update'),
  'add_work_order_update(uuid,text,text,text,uuid)', 'one add_work_order_update, with the submission id last');
select ok(has_function_privilege('authenticated', 'public.add_work_order_update(uuid,text,text,text,uuid)', 'execute')
          and has_function_privilege('service_role', 'public.add_work_order_update(uuid,text,text,text,uuid)', 'execute')
          and not has_function_privilege('anon', 'public.add_work_order_update(uuid,text,text,text,uuid)', 'execute'),
  'granted as before: authenticated and service_role, not anon');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('wo1', format('public.create_work_order(%L, %L, %L, null, null, null, null, %L)', pg_temp.id('loc_a1'), 'Fix the gate', 'normal',
  pg_temp.id('p_staff_a1'))), '^[0-9a-f-]{36}$', 'manager A1 gives staff A1 a work order');
select matches(pg_temp.keep('wo2', format('public.create_work_order(%L, %L, %L, null, null, null, null, %L)', pg_temp.id('loc_a1'), 'Fix the lights', 'normal',
  pg_temp.id('p_staff_a1'))), '^[0-9a-f-]{36}$', 'and another');
insert into ids values ('ucs1', gen_random_uuid()), ('ucs2', gen_random_uuid());
create function pg_temp.upd(p_wo text, p_note text, p_status text, p_cs uuid) returns text language sql stable as $f$
  select format('public.add_work_order_update(%L, %L, %L, null, %L::uuid)', pg_temp.gid(p_wo), p_note, p_status, p_cs)
$f$;
grant execute on function pg_temp.upd(text, text, text, uuid) to public;
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('u1', pg_temp.upd('wo1', 'Ordered a hinge', null, pg_temp.gid('ucs1'))), '^[0-9a-f-]{36}$', 'staff A1 adds a note with a submission id');
select is(pg_temp.v(pg_temp.upd('wo1', 'Ordered a hinge', null, pg_temp.gid('ucs1'))), pg_temp.gid('u1')::text,
  'sending it again gives the same history row back');
select is(pg_temp.ocnt('work_order_updates', format('work_order_id = %L and kind = %L', pg_temp.gid('wo1'), 'update')), 1::bigint, 'and writes nothing more');
select is(pg_temp.v(pg_temp.upd('wo2', 'Ordered a hinge', null, pg_temp.gid('ucs1'))), 'ERR 22023 that submission id was already used',
  'the same id for another work order is refused');
select matches(pg_temp.keep('u2', pg_temp.upd('wo1', null, 'done', pg_temp.gid('ucs2'))), '^[0-9a-f-]{36}$', 'staff A1 finishes it, with a new id');
select is(pg_temp.v(pg_temp.upd('wo1', null, 'done', pg_temp.gid('ucs2'))), pg_temp.gid('u2')::text, 'a retry of the finish answers the same');
select is(pg_temp.evs('work_order.completed', pg_temp.gid('wo1')), 1::bigint, 'one work_order.completed');
select pg_temp.act_as('postgres');
select pg_temp.fill('work_order_update', 'u_staff_a1');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.upd('wo1', 'Ordered a hinge', null, pg_temp.gid('ucs1'))), pg_temp.gid('u1')::text,
  'a retry still answers over the write limit (it writes nothing)');
select matches(pg_temp.v(pg_temp.upd('wo1', 'Another', null, gen_random_uuid())), '^ERR PT429', 'while a new note is refused');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.upd('wo1', 'Checked it', null, pg_temp.gid('ucs1'))), '^[0-9a-f-]{36}$',
  'another person may use the same id (unique per author): manager A1''s note is written');
select is(pg_temp.ocnt('work_order_updates', format('work_order_id = %L and client_submission_id = %L', pg_temp.gid('wo1'), pg_temp.gid('ucs1'))), 2::bigint,
  'one row per author');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(pg_temp.upd('wo2', 'No id', null, null)), '^[0-9a-f-]{36}$', 'without an id it works as before');
select matches(pg_temp.v(pg_temp.upd('wo2', 'No id', null, null)), '^[0-9a-f-]{36}$', 'and a second call is a second note');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.cancel_work_order(%L)', pg_temp.gid('wo2'))), '', 'manager A1 cancels the second work order');
insert into ids values ('ucs3', gen_random_uuid());
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(pg_temp.upd('wo2', 'Too late', null, pg_temp.gid('ucs3'))), '^ERR 22023 this work order is cancelled', 'a new note on a cancelled one is refused');
select pg_temp.act_as('postgres');
select matches(pg_temp.fd(format($q$insert into public.work_order_updates (organization_id, location_id, work_order_id, kind, to_status, client_submission_id)
                               values (%L, %L, %L, 'created', 'open', gen_random_uuid()) returning 'x'$q$, pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('wo1'))),
  '^23514 new row for relation "work_order_updates" violates check constraint "work_order_updates_submission_only_update"',
  'only an update row carries a submission id (CHECK)');

-- ===========================================================================
-- L2. Plans step from their anchor: Jan 31 -> Feb 28 -> Mar 31
-- ===========================================================================
select is(private.plan_due_after('2027-01-31', 1, 'month', '2027-01-31'), '2027-02-28'::date, 'monthly from Jan 31, after Jan 31: Feb 28');
select is(private.plan_due_after('2027-01-31', 1, 'month', '2027-02-28'), '2027-03-31'::date, 'after Feb 28: Mar 31 (not Mar 28)');
select is(private.plan_due_after('2027-01-31', 1, 'month', '2027-03-31'), '2027-04-30'::date, 'after Mar 31: Apr 30');
select is(private.plan_due_after('2028-01-31', 1, 'month', '2028-01-31'), '2028-02-29'::date, 'a leap year: Feb 29');
select is(private.plan_due_after('2027-01-31', 2, 'month', '2027-02-10'), '2027-03-31'::date, 'every 2 months from Jan 31: Mar 31');
select is(private.plan_due_after('2000-01-31', 1, 'month', '2027-06-15'), '2027-06-30'::date, 'an anchor years back: one step to the right date');
select is(private.plan_due_after('2027-01-01', 1, 'week', '2027-01-20'), '2027-01-22'::date, 'weekly: unchanged (Jan 1 + 3 weeks)');
select is(private.plan_due_after('2027-05-01', 1, 'month', '2027-01-20'), '2027-05-01'::date, 'an anchor after the date is itself');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('plan', format('public.save_maintenance_plan(%L, %L, 1, %L, %L::date)', pg_temp.id('pump'), 'Monthly pump check', 'month',
  pg_temp.today_a1() + 10)), '^[0-9a-f-]{36}$', 'manager A1 plans a monthly pump check');
select is(pg_temp.oval(format('(select anchor_on = next_due_on from public.maintenance_plans where id = %L)', pg_temp.gid('plan'))), 'true',
  'a new plan''s anchor is its first due date');
select pg_temp.act_as('postgres');
update public.maintenance_plans set anchor_on = '2025-01-31', next_due_on = pg_temp.today_a1() - 1 where id = pg_temp.gid('plan');
select pg_temp.act_as('service_role');
select is(pg_temp.v('public.open_preventive_work_orders()'), '1', 'the sweep opens the plan''s work order');
select pg_temp.act_as('postgres');
select is((select p.next_due_on from public.maintenance_plans p where p.id = pg_temp.gid('plan')),
          (select min(d) from (select ('2025-01-31'::date + make_interval(months => k))::date d from generate_series(0, 120) k) x where d > pg_temp.today_a1()),
  'and moves it to the first date of its series after today, counted from the anchor');
select is((select extract(day from p.next_due_on)::int
                  = extract(day from (date_trunc('month', p.next_due_on) + interval '1 month - 1 day'))::int
           from public.maintenance_plans p where p.id = pg_temp.gid('plan')), true,
  'which is the last day of its month (the anchor is a 31st)');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.save_maintenance_plan(%L, %L, 1, %L, (select next_due_on from public.maintenance_plans where id = %L), null, %L, %L)',
  pg_temp.id('pump'), 'Monthly pump check (renamed)', 'month', pg_temp.gid('plan'), 'normal', pg_temp.gid('plan'))), pg_temp.gid('plan')::text,
  'manager A1 renames the plan (the same next due date, as the edit form sends it)');
select is(pg_temp.oval(format('(select anchor_on from public.maintenance_plans where id = %L)', pg_temp.gid('plan'))), '2025-01-31',
  'the anchor stays: a rename does not move the series');
select is(pg_temp.v(format('public.save_maintenance_plan(%L, %L, 1, %L, %L::date, null, %L, %L)', pg_temp.id('pump'), 'Monthly pump check', 'month',
  pg_temp.today_a1() + 20, 'normal', pg_temp.gid('plan'))), pg_temp.gid('plan')::text, 'manager A1 moves the next due date');
select is(pg_temp.oval(format('(select anchor_on = %L::date from public.maintenance_plans where id = %L)', pg_temp.today_a1() + 20, pg_temp.gid('plan'))), 'true',
  'a new next due date starts a new series there');
select pg_temp.act_as('postgres');
insert into public.maintenance_plans (id, organization_id, location_id, asset_id, title, interval_count, interval_unit, next_due_on)
values (pg_temp.id('plan_raw'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('pump'), 'Raw', 1, 'month', '2027-01-31');
select is((select anchor_on from public.maintenance_plans where id = pg_temp.id('plan_raw')), '2027-01-31'::date,
  'a row inserted without an anchor takes its next due date');
select is((select count(*) from public.maintenance_plans where anchor_on is null), 0::bigint, 'no plan is without an anchor');

-- ===========================================================================
-- L4. A form for every location names no asset
-- ===========================================================================
insert into public.form_templates (id, organization_id, location_id, kind, name) values
  (pg_temp.id('ft_orgwide'), pg_temp.id('org_a'), null, 'checklist', 'Org-wide check'),
  (pg_temp.id('ft_a1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'A1 check');
create function pg_temp.draft(p_template text, p_fields text) returns text language sql as $f$
  select pg_temp.fd(format('select public.save_form_draft(%L, %L)', pg_temp.id(p_template), p_fields)) $f$;
grant execute on function pg_temp.draft(text, text) to public;
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.draft('ft_orgwide', format('[{"key":"ok","label":"OK","type":"pass_fail","fail_creates_work_order":true,"asset_id":"%s"}]', pg_temp.id('pump'))),
  '22023 invalid form fields [field 1: a form for every location cannot name an asset]', 'an organization-wide checklist cannot name an asset');
select matches(pg_temp.draft('ft_orgwide', '[{"key":"ok","label":"OK","type":"pass_fail","fail_creates_work_order":true}]'), '^[0-9a-f-]{36}$',
  'twin: it may still open work orders, without an asset');
select matches(pg_temp.draft('ft_a1', format('[{"key":"ok","label":"OK","type":"pass_fail","fail_creates_work_order":true,"asset_id":"%s"}]', pg_temp.id('pump'))),
  '^[0-9a-f-]{36}$', 'twin: a checklist of A1 may name the pump');
select pg_temp.act_as('postgres');
update public.form_template_versions set fields = format('[{"key":"ok","label":"OK","type":"pass_fail","fail_creates_work_order":true,"asset_id":"%s"}]', pg_temp.id('pump'))::jsonb
where template_id = pg_temp.id('ft_orgwide') and status = 'draft';
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select public.publish_form_draft(%L)', pg_temp.id('ft_orgwide'))),
  '22023 invalid form fields [field 1: a form for every location cannot name an asset]', 'a draft saved before this fix is refused at publish');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
