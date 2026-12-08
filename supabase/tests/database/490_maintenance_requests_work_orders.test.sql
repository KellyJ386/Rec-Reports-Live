-- Phase 5b maintenance (20261212000100_equipment_and_maintenance): problem reports (maintenance edit, idempotent on the
-- submission id, per-person write limit, the location's hourly cap), triage (decline with a reason, accept by opening a
-- work order), one owner per work order (an active member with maintenance edit at the location), the owner's updates,
-- admin changes and cancel, append-only history, the events and the worker functions for notifications, admin_attention's
-- two maintenance counts, and the wall between incidents / accidents and maintenance.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(126);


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

-- Assets of this file (owner): a pump in A1's pool, a heater at B1.
insert into public.assets (id, organization_id, location_id, space_id, category_id, name) values
  (pg_temp.id('pump'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), pg_temp.cat('org_a', 'pool_mechanical'), 'Pool pump'),
  (pg_temp.id('b_heater'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('space_b1'), pg_temp.cat('org_b', 'hvac'), 'B heater');
-- rq: the SQL of a report_maintenance_problem call.
create function pg_temp.rq(p_loc text, p_summary text, p_cs uuid, p_urgency text default 'normal', p_space text default null,
                           p_asset text default null)
returns text language sql stable as $f$
  select format('public.report_maintenance_problem(%L::uuid, %L, %L::uuid, %L, %L::uuid, %L::uuid)', pg_temp.id(p_loc), p_summary, p_cs,
                p_urgency, case when p_space is not null then pg_temp.id(p_space) end, case when p_asset is not null then pg_temp.id(p_asset) end)
$f$;
grant execute on function pg_temp.rq(text, text, uuid, text, text, text) to public;
-- wo: a work order's columns as text (owner's rights).
create function pg_temp.wo(p_id uuid, p_cols text) returns text language plpgsql security definer set search_path = '' as $f$
declare r text;
begin
  execute format('select (%s)::text from public.work_orders w where w.id = %L', p_cols, p_id) into r;
  return coalesce(r, '');
end $f$;
grant execute on function pg_temp.wo(uuid, text) to public;
-- rcp: the recipients a worker function gives for an event, as 'person:reason' sorted (as service_role).
create function pg_temp.rcp(p_fn text, p_event uuid) returns text language plpgsql as $f$
declare r text;
begin
  execute format('select coalesce(string_agg(x.person_id::text || '':'' || x.reason, '','' order by x.person_id), '''') from public.%I(%L) x', p_fn, p_event)
    into r;
  return r;
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.rcp(text, uuid) to public;
-- who: 'person:reason' for a fixture person.
create function pg_temp.who(p_person text, p_reason text) returns text language sql immutable
as $f$ select pg_temp.id(p_person)::text || ':' || p_reason $f$;
grant execute on function pg_temp.who(text, text) to public;
insert into ids values ('cs1', gen_random_uuid()), ('cs2', gen_random_uuid()), ('cs3', gen_random_uuid()), ('cs4', gen_random_uuid()),
  ('cs5', gen_random_uuid()), ('cs6', gen_random_uuid());

-- ===========================================================================
-- 1. Reporting a problem: maintenance edit, idempotent on the submission id, one event
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('r1', pg_temp.rq('loc_a1', 'The pump is loud', pg_temp.gid('cs1'), 'urgent', null, 'pump')), '^[0-9a-f-]{36}$',
  'staff A1 (maintenance edit) reports a loud pump, urgent');
select is(pg_temp.v(pg_temp.rq('loc_a1', 'The pump is loud', pg_temp.gid('cs1'), 'urgent', null, 'pump')), pg_temp.gid('r1')::text,
  'sending it again with the same submission id gives the same request back');
select is(pg_temp.ocnt('maintenance_requests', format('reported_by_person_id = %L', pg_temp.id('p_staff_a1'))), 1::bigint, 'and writes nothing more');
select is(pg_temp.evs('maintenance.requested', pg_temp.gid('r1')), 1::bigint, 'exactly one maintenance.requested event');
select is(pg_temp.oval(format($q$(select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k
                                  where e.type = 'maintenance.requested' and e.entity_id = %L)$q$, pg_temp.gid('r1'))),
  'anchor_at,asset_id,location_id,request_id,space_id,urgency', 'its payload: ids, the urgency and a time (never the summary)');
select is(pg_temp.oval(format('(select space_id = %L from public.maintenance_requests where id = %L)', pg_temp.id('space_a1'), pg_temp.gid('r1'))), 'true',
  'without a space, the request takes the asset''s space');
select matches(pg_temp.v(pg_temp.rq('loc_a1', 'Loud', null)), '^ERR 22023 a report needs a submission id', 'a submission id is required');
select matches(pg_temp.v(pg_temp.rq('loc_a1', '   ', gen_random_uuid())), '^ERR 22023', 'a blank summary is refused');
select matches(pg_temp.v(pg_temp.rq('loc_a1', repeat('x', 2001), gen_random_uuid())), '^ERR 22023', 'a summary over 2000 characters is refused');
select matches(pg_temp.v(pg_temp.rq('loc_a1', 'Loud', gen_random_uuid(), 'critical')), '^ERR 22023', 'an unknown urgency is refused');
select matches(pg_temp.v(pg_temp.rq('loc_a1', 'Loud', gen_random_uuid(), 'normal', null, 'b_heater')), '^ERR 22023 unknown asset at this location',
  'an asset of another organization is refused');
select matches(pg_temp.v(pg_temp.rq('loc_a1', 'Loud', gen_random_uuid(), 'normal', 'space_a2')), '^ERR 22023 unknown space at this location',
  'a space of another location is refused');
select matches(pg_temp.v(pg_temp.rq('loc_a2', 'Loud', gen_random_uuid())), '^ERR 42501', 'staff A1 cannot report at A2');
select pg_temp.act_as('u_staff_b1');
select matches(pg_temp.v(pg_temp.rq('loc_a1', 'Loud', gen_random_uuid())), '^ERR 42501', 'staff B1 cannot report at A1');
select pg_temp.act_as('u_platform');
select matches(pg_temp.v(pg_temp.rq('loc_a1', 'Loud', gen_random_uuid())), '^ERR 42501', 'a platform admin (no person in the organization) cannot report');
select pg_temp.act_as('u_disabled_a');
select matches(pg_temp.v(pg_temp.rq('loc_a1', 'Loud', gen_random_uuid())), '^ERR 42501', 'a disabled account cannot report');
select pg_temp.act_as('anon');
select matches(pg_temp.v(pg_temp.rq('loc_a1', 'Loud', gen_random_uuid())), '^ERR 42501 permission denied', 'anon cannot call it');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('r2', pg_temp.rq('loc_a1', 'Lane rope frayed', pg_temp.gid('cs2'))), '^[0-9a-f-]{36}$', 'manager A1 reports too');

-- Who reads requests
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('maintenance_requests'), 1::bigint, 'staff A1 reads their own request only, not the manager''s');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('maintenance_requests'), 2::bigint, 'manager A1 (maintenance admin) reads every request at A1');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('maintenance_requests'), 0::bigint, 'staff A2 reads none');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('maintenance_requests'), 0::bigint, 'org admin B reads none of org A');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.affected(format('update public.maintenance_requests set urgency = %L where id = %L', 'low', pg_temp.gid('r1'))), -1::bigint,
  'no direct writes, not even to your own request');

-- Write limit and the location's hourly cap
select pg_temp.act_as('postgres');
select pg_temp.fill('maintenance_report', 'u_staff_a1');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(pg_temp.rq('loc_a1', 'Again', gen_random_uuid())), '^ERR PT429', 'over the per-person write limit: PT429');
select is(pg_temp.v(pg_temp.rq('loc_a1', 'The pump is loud', pg_temp.gid('cs1'), 'urgent', null, 'pump')), pg_temp.gid('r1')::text,
  'a retry of an earlier report still answers (it writes nothing)');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select count(public.consume_rate_limit('maintenance.requested', pg_temp.id('org_a')::text || ':' || pg_temp.id('loc_a1')::text, 30, 3600))
from generate_series(1, 30);
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('r_capped', pg_temp.rq('loc_a1', 'Over the cap', pg_temp.gid('cs3'), 'urgent')), '^[0-9a-f-]{36}$',
  'over the location''s hourly cap an urgent request still saves (only urgent ones spend the cap, since 20261212000200)');
select is(pg_temp.oval(format('(select events_capped from public.maintenance_requests where id = %L)', pg_temp.gid('r_capped'))) || ' ' ||
          pg_temp.evs('maintenance.requested', pg_temp.gid('r_capped')), 'true 0', 'marked events_capped, with no event');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- 2. Triage: decline with a reason, or accept by opening the work order (maintenance admin)
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(format('public.decline_maintenance_request(%L, %L)', pg_temp.gid('r2'), 'No')), '^ERR 42501', 'staff A1 cannot decline');
select pg_temp.act_as('u_orgadmin_b');
select matches(pg_temp.v(format('public.decline_maintenance_request(%L, %L)', pg_temp.gid('r2'), 'No')), '^ERR 42501', 'org admin B cannot decline in org A');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(format('public.decline_maintenance_request(%L, %L)', pg_temp.gid('r_capped'), ' ')), '^ERR 22023', 'a reason is required');
select is(pg_temp.v(format('public.decline_maintenance_request(%L, %L)', pg_temp.gid('r_capped'), 'Already fixed this morning')), '',
  'manager A1 declines a request with a reason');
select matches(pg_temp.v(format('public.decline_maintenance_request(%L, %L)', pg_temp.gid('r_capped'), 'Again')), '^ERR 22023 this request was already handled',
  'a handled request cannot be declined again');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('maintenance_requests', 'status = ''declined'' and decline_reason = ''Already fixed this morning'''), 1::bigint,
  'its reporter reads the reason');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('w1', format('public.create_work_order_from_request(%L, %L, null, %L, %L)', pg_temp.gid('r1'), 'Replace the pump bearing',
  pg_temp.today_a1() + 3, pg_temp.id('p_staff_a1'))), '^[0-9a-f-]{36}$', 'manager A1 accepts the pump request by opening a work order for staff A1');
select is(pg_temp.oval(format('(select status || '' '' || (work_order_id = %L) from public.maintenance_requests where id = %L)', pg_temp.gid('w1'), pg_temp.gid('r1'))),
  'accepted true', 'the request is accepted and points at its work order');
select is(pg_temp.wo(pg_temp.gid('w1'), $q$w.source || ' ' || w.priority || ' ' || w.status || ' ' || (w.asset_id = pg_temp.id('pump')) || ' '
                                          || (w.space_id = pg_temp.id('space_a1')) || ' ' || coalesce(w.description, 'none')$q$),
  'request urgent open true true none', 'the work order: from the request, priority from its urgency, its asset and space, no description (the summary is never copied)');
select is(pg_temp.evs('work_order.assigned', pg_temp.gid('w1')), 1::bigint, 'one work_order.assigned event');
select is(pg_temp.oval(format($q$(select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k
                                  where e.type = 'work_order.assigned' and e.entity_id = %L)$q$, pg_temp.gid('w1'))),
  'anchor_at,assigned_person_id,due_on,location_id,source,work_order_id', 'its payload: ids, the source and dates only');
select is(pg_temp.ocnt('work_order_updates', format('work_order_id = %L', pg_temp.gid('w1'))), 2::bigint, 'the history: created and assigned');
select matches(pg_temp.v(format('public.create_work_order_from_request(%L, %L)', pg_temp.gid('r1'), 'Again')), '^ERR 22023 this request was already handled',
  'an accepted request cannot be accepted again');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(format('public.create_work_order_from_request(%L, %L)', pg_temp.gid('r2'), 'Mine')), '^ERR 42501', 'staff A1 cannot accept a request');

-- ===========================================================================
-- 3. One owner: an active member with maintenance >= edit at the location
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(format('public.create_work_order(%L, %L, %L, null, null, null, null, %L)', pg_temp.id('loc_a1'), 'Owner A2', 'normal', pg_temp.id('p_staff_a2'))),
  '^ERR 22023 that person cannot take work orders at this location', 'staff A2 (not at A1) cannot own a work order at A1');
select matches(pg_temp.v(format('public.create_work_order(%L, %L, %L, null, null, null, null, %L)', pg_temp.id('loc_a1'), 'Owner B', 'normal', pg_temp.id('p_staff_b1'))),
  '^ERR 22023 that person cannot', 'a person of another organization cannot');
select matches(pg_temp.v(format('public.create_work_order(%L, %L, %L, null, null, null, null, %L)', pg_temp.id('loc_a1'), 'Owner none', 'normal', pg_temp.id('p_unassigned_a'))),
  '^ERR 22023 that person cannot', 'a person with no role cannot');
select matches(pg_temp.v(format('public.create_work_order(%L, %L, %L, null, null, null, null, %L)', pg_temp.id('loc_a1'), 'Owner disabled', 'normal', pg_temp.id('p_disabled_a'))),
  '^ERR 22023 that person cannot', 'a person whose account is disabled cannot');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level)
values (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'maintenance', 'view');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(format('public.create_work_order(%L, %L, %L, null, null, null, null, %L)', pg_temp.id('loc_a1'), 'Owner view', 'normal', pg_temp.id('p_staff_a1'))),
  '^ERR 22023 that person cannot', 'staff A1 with maintenance view only at A1 cannot');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('work_orders'), 0::bigint, 'and with maintenance view, staff A1 does not even read the work order they own');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_staff_a1') and module_key = 'maintenance';
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('w2', format('public.create_work_order(%L, %L, %L, %L, %L, null, %L)', pg_temp.id('loc_a1'), 'Paint the deck', 'low', 'Blue paint',
  pg_temp.id('pump'), pg_temp.today_a1() - 1)), '^[0-9a-f-]{36}$', 'twin: manager A1 makes an unassigned work order by hand, due yesterday');
select is(pg_temp.wo(pg_temp.gid('w2'), $q$w.source || ' ' || coalesce(w.assigned_person_id::text, 'nobody') || ' ' || w.description$q$), 'manual nobody Blue paint',
  'a manual work order, with nobody owning it');
select is(pg_temp.evs('work_order.assigned', pg_temp.gid('w2')), 0::bigint, 'no owner, no work_order.assigned');
select matches(pg_temp.v(format('public.create_work_order(%L, %L, %L)', pg_temp.id('loc_a1'), 'Bad priority', 'whenever')), '^ERR 22023 choose a priority',
  'an unknown priority is refused');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(format('public.create_work_order(%L, %L)', pg_temp.id('loc_a1'), 'Mine')), '^ERR 42501', 'staff A1 cannot make a work order');

-- Who reads work orders and their history
select is(pg_temp.cnt('work_orders'), 1::bigint, 'staff A1 reads the work order they own, not the unassigned one');
select is(pg_temp.cnt('work_order_updates'), 2::bigint, 'and its history');
select is(pg_temp.cnt('maintenance_plans'), 0::bigint, 'staff A1 reads no maintenance plan');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('work_orders'), 2::bigint, 'manager A1 reads both');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('work_orders') + pg_temp.cnt('work_order_updates'), 0::bigint, 'staff A2 reads none');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('work_orders') + pg_temp.cnt('work_order_updates'), 0::bigint, 'org admin B reads none of org A');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('work_orders'), -1::bigint, 'service_role reads no work order table');

-- ===========================================================================
-- 4. The owner works it: notes, status (open / in progress / on hold / done), parts used
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(format('public.add_work_order_update(%L, %L, %L)', pg_temp.gid('w1'), 'Ordered a bearing', 'in_progress')), '^[0-9a-f-]{36}$',
  'staff A1 (the owner) starts it with a note');
select matches(pg_temp.v(format('public.add_work_order_update(%L, null, %L)', pg_temp.gid('w1'), 'on_hold')), '^[0-9a-f-]{36}$', 'puts it on hold');
select matches(pg_temp.v(format('public.add_work_order_update(%L, null, %L)', pg_temp.gid('w1'), 'cancelled')), '^ERR 22023',
  'but cannot cancel it');
select matches(pg_temp.v(format('public.add_work_order_update(%L)', pg_temp.gid('w1'))), '^ERR 22023 add a note, a status or the parts used',
  'an empty update is refused');
select matches(pg_temp.v(format('public.add_work_order_update(%L, null, %L)', pg_temp.gid('w1'), 'on_hold')), '^ERR 22023',
  'so is the same status with nothing else');
select matches(pg_temp.v(format('public.add_work_order_update(%L, null, null, %L)', pg_temp.gid('w1'), repeat('p', 501))), '^ERR 22023',
  'parts used over 500 characters are refused');
select matches(pg_temp.v(format('public.add_work_order_update(%L, %L)', pg_temp.gid('w2'), 'Not mine')), '^ERR 42501',
  'staff A1 cannot add to a work order they do not own');
select matches(pg_temp.v(format('public.add_work_order_update(%L, %L, %L, %L)', pg_temp.gid('w1'), 'Bearing replaced', 'done', '1 bearing 6203')), '^[0-9a-f-]{36}$',
  'staff A1 finishes it with the parts used');
select is(pg_temp.wo(pg_temp.gid('w1'), $q$w.status || ' ' || (w.completed_at is not null) || ' ' || (w.completed_by_person_id = pg_temp.id('p_staff_a1'))$q$),
  'done true true', 'done, with when and by whom');
select is(pg_temp.evs('work_order.completed', pg_temp.gid('w1')), 1::bigint, 'one work_order.completed event');
select is(pg_temp.oval(format($q$(select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k
                                  where e.type = 'work_order.completed' and e.entity_id = %L)$q$, pg_temp.gid('w1'))),
  'anchor_at,completed_at,location_id,source,source_request_id,work_order_id', 'its payload: ids, the source and times only');
select matches(pg_temp.v(format('public.add_work_order_update(%L, %L, %L)', pg_temp.gid('w1'), 'Still leaking', 'open')), '^[0-9a-f-]{36}$', 'reopened');
select is(pg_temp.wo(pg_temp.gid('w1'), $q$w.status || ' ' || coalesce(w.completed_at::text, 'none')$q$), 'open none', 'which clears the completion');
select matches(pg_temp.v(format('public.add_work_order_update(%L, null, %L)', pg_temp.gid('w1'), 'done')), '^[0-9a-f-]{36}$', 'done again');
select is(pg_temp.evs('work_order.completed', pg_temp.gid('w1')), 1::bigint, 'work_order.completed is emitted once per work order');
select is(pg_temp.ocnt('work_order_updates', format('work_order_id = %L and kind = ''update''', pg_temp.gid('w1'))), 5::bigint, 'five history rows of updates');
select is(pg_temp.affected(format('delete from public.work_order_updates where work_order_id = %L', pg_temp.gid('w1'))), -1::bigint,
  'the owner cannot delete history');
select pg_temp.act_as('postgres');
select is(pg_temp.try(format('update public.work_order_updates set note = %L where work_order_id = %L', 'rewritten', pg_temp.gid('w1'))), '42501',
  'history is append-only, even for the table owner');
select pg_temp.act_as('u_staff_a2');
select matches(pg_temp.v(format('public.add_work_order_update(%L, %L)', pg_temp.gid('w1'), 'Hi')), '^ERR 42501', 'staff A2 cannot add to it');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(format('public.add_work_order_update(%L, %L)', pg_temp.gid('w2'), 'Paint ordered')), '^[0-9a-f-]{36}$',
  'manager A1 (maintenance admin) adds a note to any work order at A1');

-- update_work_order: an admin changes fields, owner and status
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(format('public.update_work_order(%L, %L, null, %L, null, %L, %L)', pg_temp.gid('w1'), 'x', 'low', pg_temp.id('p_staff_a1'), 'done')),
  '^ERR 42501', 'staff A1 (owner, not admin) cannot use update_work_order');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.update_work_order(%L, %L, null, %L, %L, %L, %L)', pg_temp.gid('w2'), 'Paint the deck', 'high', pg_temp.today_a1() - 1,
  pg_temp.id('p_staff_a1'), 'open')), '', 'manager A1 gives the deck work order to staff A1 and raises its priority');
select is(pg_temp.evs('work_order.assigned', pg_temp.gid('w2')), 1::bigint, 'staff A1 gets work_order.assigned');
select is(pg_temp.ocnt('work_order_updates', format('work_order_id = %L and kind = ''assigned''', pg_temp.gid('w2'))), 1::bigint, 'an assigned row in its history');
select matches(pg_temp.v(format('public.update_work_order(%L, %L, null, %L, null, null, %L)', pg_temp.gid('w2'), 'Paint the deck', 'high', 'cancelled')),
  '^ERR 22023', 'update_work_order does not cancel');
select matches(pg_temp.v(format('public.update_work_order(%L, %L, null, %L, null, %L, %L)', pg_temp.gid('w2'), 'Paint the deck', 'high', pg_temp.id('p_staff_a2'), 'open')),
  '^ERR 22023 that person cannot', 'nor gives it to someone who cannot own it');

-- cancel_work_order
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(format('public.cancel_work_order(%L)', pg_temp.gid('w2'))), '^ERR 42501', 'staff A1 cannot cancel');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(format('public.cancel_work_order(%L)', pg_temp.gid('w1'))), '^ERR 22023 this work order is done', 'a done work order cannot be cancelled');
select matches(pg_temp.keep('w_cancel', format('public.create_work_order(%L, %L)', pg_temp.id('loc_a1'), 'To cancel')), '^[0-9a-f-]{36}$', 'a work order to cancel');
select is(pg_temp.v(format('public.cancel_work_order(%L, %L)', pg_temp.gid('w_cancel'), 'Not needed')), '', 'manager A1 cancels it with a note');
select is(pg_temp.wo(pg_temp.gid('w_cancel'), $q$w.status || ' ' || (w.cancelled_by_person_id = pg_temp.id('p_manager_a1'))$q$), 'cancelled true', 'cancelled, by whom');
select matches(pg_temp.v(format('public.add_work_order_update(%L, %L)', pg_temp.gid('w_cancel'), 'Late note')), '^ERR 22023 this work order is cancelled',
  'a cancelled work order takes no update');
select matches(pg_temp.v(format('public.update_work_order(%L, %L, null, %L, null, null, %L)', pg_temp.gid('w_cancel'), 'Revived', 'normal', 'open')),
  '^ERR 22023 this work order is cancelled', 'and cannot be revived');
select matches(pg_temp.v(format('public.cancel_work_order(%L)', pg_temp.gid('w_cancel'))), '^ERR 22023', 'nor cancelled twice');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- 5. Notifications: worker functions for recipients and titles
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('r3', pg_temp.rq('loc_a1', 'Pump leaking water', pg_temp.gid('cs4'), 'urgent', 'space_a1')), '^[0-9a-f-]{36}$', 'staff A1 reports an urgent leak');
select matches(pg_temp.keep('r4', pg_temp.rq('loc_a1', 'Squeaky door', pg_temp.gid('cs5'), 'normal')), '^[0-9a-f-]{36}$', 'and a normal squeaky door');
select pg_temp.act_as('service_role');
select is(pg_temp.rcp('worker_maintenance_request_recipients', pg_temp.ev('maintenance.requested', pg_temp.gid('r3'))),
  (select string_agg(x, ',' order by x) from unnest(array[pg_temp.who('p_orgadmin_a', 'maintenance_admin'), pg_temp.who('p_locadmin_a1', 'maintenance_admin'),
                                                          pg_temp.who('p_manager_a1', 'maintenance_admin')]) x),
  'an urgent new request: the maintenance admins at A1 (org admin, location admin, manager), not the reporter');
select is(pg_temp.evs('maintenance.requested', pg_temp.gid('r4')), 0::bigint,
  'a normal request emits no event, so it notifies nobody (only urgent ones do, since 20261212000200)');
select is(pg_temp.v(format('(select location_name || ''|'' || coalesce(space_name, ''-'') || ''|'' || urgency from public.worker_maintenance_request_for_event(%L))',
  pg_temp.ev('maintenance.requested', pg_temp.gid('r3')))), 'A1 Arena|A1 Main Pool|urgent', 'the title lookup: place and urgency (it has no summary column)');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('w3', format('public.create_work_order_from_request(%L, %L, null, null, %L)', pg_temp.gid('r3'), 'Fix the pump leak', pg_temp.id('p_manager_a1'))),
  '^[0-9a-f-]{36}$', 'manager A1 accepts the leak and owns the work order');
select pg_temp.act_as('service_role');
select is(pg_temp.rcp('worker_maintenance_request_recipients', pg_temp.ev('maintenance.requested', pg_temp.gid('r3'))), '',
  'once handled, the urgent request notifies nobody any more');
select is(pg_temp.rcp('worker_work_order_recipients', pg_temp.ev('work_order.assigned', pg_temp.gid('w3'))), pg_temp.who('p_manager_a1', 'assignee'),
  'work_order.assigned: the owner');
select is(pg_temp.v(format('(select title || ''|'' || location_name || ''|'' || coalesce(asset_name, ''-'') from public.worker_work_order_for_event(%L))',
  pg_temp.ev('work_order.assigned', pg_temp.gid('w3')))), 'Fix the pump leak|A1 Arena|-', 'the title lookup: the work order''s title and place');
select is(pg_temp.rcp('worker_work_order_recipients', pg_temp.ev('work_order.assigned', pg_temp.gid('w1'))), '',
  'an assigned event for a work order that is done notifies nobody');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(format('public.add_work_order_update(%L, null, %L)', pg_temp.gid('w3'), 'done')), '^[0-9a-f-]{36}$', 'manager A1 finishes the leak');
select pg_temp.act_as('service_role');
select is(pg_temp.rcp('worker_work_order_recipients', pg_temp.ev('work_order.completed', pg_temp.gid('w3'))), pg_temp.who('p_staff_a1', 'requester'),
  'work_order.completed: the person who reported the request');
select is(pg_temp.rcp('worker_work_order_recipients', pg_temp.ev('work_order.completed', pg_temp.gid('w1'))), '',
  'not when the reporter finished it themself');
select is(pg_temp.rcp('worker_work_order_recipients', pg_temp.ev('maintenance.requested', pg_temp.gid('r3'))), '',
  'a request event gives no work order recipients');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'maintenance', false);
select pg_temp.act_as('service_role');
select is(pg_temp.rcp('worker_work_order_recipients', pg_temp.ev('work_order.completed', pg_temp.gid('w3'))), '',
  'with maintenance off at A1, nobody is told');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(pg_temp.rq('loc_a1', 'Off', gen_random_uuid())), '^ERR 42501', 'and staff A1 cannot report there');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'maintenance', true);

-- ===========================================================================
-- 6. admin_attention: open urgent requests and overdue work orders (maintenance admin only)
-- ===========================================================================
create function pg_temp.matt(p_loc text) returns text language plpgsql as $f$
declare r text;
begin
  select coalesce(a.open_urgent_requests::text, 'null') || ',' || coalesce(a.overdue_work_orders::text, 'null') into r
  from public.admin_attention(pg_temp.id(p_loc)) a;
  return r;
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.matt(text) to public;
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('r5', pg_temp.rq('loc_a1', 'Smoke from the boiler', pg_temp.gid('cs6'), 'urgent')), '^[0-9a-f-]{36}$', 'another urgent report');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.matt('loc_a1'), '1,1', 'manager A1: 1 open urgent request (the boiler) and 1 overdue work order (the deck, due yesterday)');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.matt('loc_a1'), 'null,null', 'staff A1 (maintenance edit, not admin): both null');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.matt('loc_a2'), '0,0', 'org admin A at A2: 0 and 0');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.matt('loc_b1'), '0,0', 'org admin B at B1: nothing of org A');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'maintenance', false);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.matt('loc_a1'), 'null,null', 'with maintenance off at A1 both are null, also for the org admin');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'maintenance', true);

-- ===========================================================================
-- 7. The wall: incidents and accidents never create, link to or show requests or work orders
-- ===========================================================================
create temp table wall_incident (t text primary key);
insert into wall_incident values ('incidents'), ('incident_parties'), ('incident_sensitive_details'), ('incident_history'), ('incident_lookups');
create temp table wall_maint (t text primary key);
insert into wall_maint values ('maintenance_requests'), ('work_orders'), ('work_order_updates'), ('maintenance_plans'), ('assets'), ('asset_categories');
create temp view fk_edges as
  select c.conrelid::regclass::text as child, c.confrelid::regclass::text as parent
  from pg_constraint c where c.contype = 'f' and c.connamespace = 'public'::regnamespace;
select is((with recursive reach (t) as (
             select t from wall_incident
             union select e.parent from fk_edges e join reach r on e.child = r.t)
           select coalesce(string_agg(t, ', ' order by t), '') from reach where t in (select t from wall_maint)),
  '', 'no foreign key path leads from an incident table to a maintenance table');
select is((with recursive reach (t) as (
             select t from wall_maint
             union select e.parent from fk_edges e join reach r on e.child = r.t)
           select coalesce(string_agg(t, ', ' order by t), '') from reach where t in (select t from wall_incident)),
  '', 'no foreign key path leads from a maintenance table to an incident table');
select ok((with recursive reach (t) as (
             select t from wall_maint
             union select e.parent from fk_edges e join reach r on e.child = r.t)
           select bool_and(x in (select t from reach)) from unnest(array['checklist_runs', 'spaces', 'people', 'organizations']) x),
  'twin: the same walk does reach the tables maintenance does point at (checklist runs, spaces, people, organizations)');
select is((select coalesce(string_agg(c.relname || '.' || a.attname, ', ' order by c.relname, a.attname), '')
           from pg_attribute a join pg_class c on c.oid = a.attrelid
           where c.relnamespace = 'public'::regnamespace and a.attnum > 0 and not a.attisdropped
             and ((c.relname in (select t from wall_maint) and a.attname ~ '(incident|accident)')
                  or (c.relname in (select t from wall_incident) and a.attname ~ '(work_order|maintenance|asset)'))),
  '', 'no column of either side names the other');
select is((select coalesce(string_agg(p.oid::regprocedure::text, ', ' order by p.oid::regprocedure::text), '')
           from pg_proc p
           where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
             and p.proname ~ '(incident|accident)' and p.prosrc ~* '(maintenance_request|work_order|maintenance_plan|public\.assets)'),
  '', 'no incidents-domain function mentions maintenance requests, work orders, plans or assets');
select is((select coalesce(string_agg(p.oid::regprocedure::text, ', ' order by p.oid::regprocedure::text), '')
           from pg_proc p
           where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
             and p.proname ~ '(maintenance|work_order|asset)' and p.prosrc ~* '(incident|accident)'),
  '', 'and no maintenance function mentions incidents or accidents');
select ok(not (private.workflow_trigger_types() && array['maintenance.requested', 'work_order.assigned', 'work_order.completed', 'asset.out_of_service',
                                                        'asset.back_in_service', 'checklist.item_failed_maintenance']),
  'no maintenance or equipment event is a workflow trigger');

-- ===========================================================================
-- 8. Audit: staff free text is redacted (request summaries and decline reasons, descriptions, notes, parts used)
-- ===========================================================================
select is((select string_agg(c.relname || '.' || r.col, ', ' order by c.relname, r.col)
           from pg_trigger g join pg_class c on c.oid = g.tgrelid
           cross join lateral (select x.col, x.i from unnest(string_to_array(encode(g.tgargs, 'escape'), E'\\000')) with ordinality x (col, i)) r
           where g.tgname = 'zz_audit' and not g.tgisinternal and r.col <> '' and r.i > 1
             and c.relname in ('asset_categories', 'assets', 'maintenance_requests', 'maintenance_plans', 'work_orders', 'work_order_updates')),
  'assets.out_of_service_reason, maintenance_requests.decline_reason, maintenance_requests.summary, work_order_updates.note, work_order_updates.parts_used, work_orders.description',
  'the audit triggers of the Phase 5b tables redact exactly the free-text columns (the out-of-service reason since 20261212000200)');
select is((select count(*) from pg_trigger g join pg_class c on c.oid = g.tgrelid
           where g.tgname in ('zz_audit', 'zz_audit_no_truncate') and not g.tgisinternal
             and c.relname in ('asset_categories', 'assets', 'maintenance_requests', 'maintenance_plans', 'work_orders', 'work_order_updates')),
  12::bigint, 'every Phase 5b table has the audit and no-truncate triggers');
select cmp_ok((select count(*) from public.audit_log a where a.table_name = 'maintenance_requests' and a.row_id = pg_temp.gid('r1')::text), '>=', 2::bigint,
  'the pump request has audit rows (its report and its acceptance)');
select is((select count(*) from public.audit_log a where a.table_name = 'maintenance_requests' and a.row_id = pg_temp.gid('r1')::text
           and (coalesce(a.new_row::text, '') ilike '%pump is loud%' or coalesce(a.old_row::text, '') ilike '%pump is loud%')), 0::bigint,
  'none of them holds its summary');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
