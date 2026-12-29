-- RinkReports add-on, Rec Reports half (20261228000100, ADR-0010): two locks before a link, pending until RinkReports confirms,
-- one-time passes that fail used twice, late, on another phone, for another link or after access is lost, only counts and
-- known kinds from the job, one event per alert and one work order per chosen alert, and nothing left when it is off.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(104);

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

-- 'ok', the value as text, or 'ERR <sqlstate>' (security invoker: grants and RLS apply).
create function pg_temp.v(p_expr text) returns text language plpgsql as $$
declare r text;
begin
  execute 'select (' || p_expr || ')::text' into r;
  return coalesce(r, 'null');
exception when others then return 'ERR ' || sqlstate;
end $$;
grant execute on function pg_temp.v(text) to public;
-- Values the test keeps (passes): the database keeps only their hashes.
create temp table kept (k text primary key, t text);
grant select, insert, update on kept to public;
create function pg_temp.keep(p_k text, p_expr text) returns text language plpgsql as $$
declare r text;
begin
  execute 'select (' || p_expr || ')::text' into r;
  insert into kept values (p_k, r) on conflict (k) do update set t = excluded.t;
  return case when r ~ '^[A-Za-z0-9_-]{43}$' then 'pass' else coalesce(r, 'null') end;
exception when others then return 'ERR ' || sqlstate;
end $$;
grant execute on function pg_temp.keep(text, text) to public;
create function pg_temp.g(p_k text) returns text language sql stable as $$ select t from kept where k = p_k $$;
grant execute on function pg_temp.g(text) to public;
-- The two secrets of link rl1 and of link rl2 (43 characters of base64url each).
create function pg_temp.s(p_k text) returns text language sql immutable as $$ select rpad(p_k, 43, 'Q') $$;
grant execute on function pg_temp.s(text) to public;
-- The RinkReports server swaps a pass: anon, the link secret it holds, the phone's one-time value.
create function pg_temp.swap(p_link text, p_secret text, p_pass text, p_nonce text) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform pg_temp.act_as('anon');
  r := public.rink_pass_swap(pg_temp.id(p_link), p_secret, p_pass, p_nonce);
  perform pg_temp.act_as('postgres');
  return r;
end $$;
create function pg_temp.alert(p_id text, p_kind text, p_module text default 'refrigeration') returns jsonb language sql stable as
$$ select jsonb_build_object('id', p_id, 'kind', p_kind, 'module', p_module, 'tile', p_module,
                             'at', to_char(now() at time zone 'UTC' - interval '1 minute', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')) $$;
grant execute on function pg_temp.alert(text, text, text) to public;
create function pg_temp.answer(p_link text, p_state text, p_counts jsonb, p_alerts jsonb) returns text language plpgsql as $$
declare r text;
begin
  perform pg_temp.act_as('service_role');
  r := public.worker_rink_link_answer(pg_temp.id(p_link), null, p_state, p_counts,
                                      case when p_counts is null then null else now() end, p_alerts)::text;
  perform pg_temp.act_as('postgres');
  return r;
exception when others then
  perform pg_temp.act_as('postgres');
  return 'ERR ' || sqlstate;
end $$;
-- Read with the owner's rights, whoever is acting.
create function pg_temp.events() returns bigint language sql stable security definer as
$$ select count(*) from public.outbox_events e where e.type = 'rink_alert.received' $$;
create function pg_temp.link_state(p_link text) returns text language sql stable security definer as
$$ select state || coalesce('/' || ended_reason, '') from public.rink_links where id = pg_temp.id(p_link) $$;
grant execute on function pg_temp.events(), pg_temp.link_state(text) to public;

-- ===========================================================================
-- The add-on switch
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.set_rink_addon(pg_temp.id('org_a'), true)$$), 'ERR 42501', 'an organization admin cannot allow the paid add-on');
select is(pg_temp.v($$public.can_link_rink(pg_temp.id('loc_a1'))$$), 'false', 'and cannot link a rink while it is not allowed');
select pg_temp.act_as('u_platform', 'aal1');
select is(pg_temp.v($$public.set_rink_addon(pg_temp.id('org_a'), true)$$), 'ERR 42501', 'a platform admin needs two-step sign-in');
select pg_temp.act_as('u_platform');
select is(pg_temp.v($$public.set_rink_addon(pg_temp.id('org_a'), true)$$), '', 'a platform admin allows it for organization A');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('rink_addon_grants', 'allowed'), 1::bigint, 'organization A''s admin sees it allowed');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('rink_addon_grants'), 0::bigint, 'organization B sees nothing of A');

-- ===========================================================================
-- Linking: two locks (the add-on, then an organization admin with two-step sign-in)
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.v($$public.start_rink_link(pg_temp.id('rl1'), pg_temp.id('loc_a1'), 'rink-1', 'Main rink', pg_temp.s('one_send'), pg_temp.s('one_check'))$$),
  'ERR 42501', 'without two-step sign-in the organization admin cannot link');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v($$public.can_link_rink(pg_temp.id('loc_a1'))$$), 'false', 'a location admin may not link');
select is(pg_temp.v($$public.start_rink_link(pg_temp.id('rl1'), pg_temp.id('loc_a1'), 'rink-1', 'Main rink', pg_temp.s('one_send'), pg_temp.s('one_check'))$$),
  'ERR 42501', 'linking needs rink_modules admin for the whole organization');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.can_link_rink(pg_temp.id('loc_a1'))$$), 'true', 'the organization admin may');
select is(pg_temp.v($$public.start_rink_link(pg_temp.id('rl1'), pg_temp.id('loc_a1'), 'rink-1', 'Main rink', 'short', pg_temp.s('one_check'))$$),
  'ERR 22023', 'a secret of the wrong shape is refused');
select is(pg_temp.v($$public.start_rink_link(pg_temp.id('rl1'), pg_temp.id('loc_a1'), 'rink-1', 'Main rink', pg_temp.s('same'), pg_temp.s('same'))$$),
  'ERR 22023', 'the two directions never share a secret');
select is(pg_temp.v($$public.start_rink_link(pg_temp.id('rl1'), pg_temp.id('loc_a1'), 'rink-1', 'Main rink', pg_temp.s('one_send'), pg_temp.s('one_check'))$$),
  pg_temp.id('rl1')::text, 'the organization admin links A1 to rink-1 (pending)');
select is(pg_temp.link_state('rl1'), 'pending', 'it waits for a RinkReports manager');
select is(pg_temp.v($$public.can_link_rink(pg_temp.id('loc_a1'))$$), 'false', 'A1 has its link');
select is(pg_temp.v($$public.start_rink_link(pg_temp.id('rl9'), pg_temp.id('loc_a1'), 'rink-9', 'Other rink', pg_temp.s('nine_send'), pg_temp.s('nine_check'))$$),
  'ERR P0001', 'one location links to one rink');
select is(pg_temp.v($$public.start_rink_link(pg_temp.id('rl9'), pg_temp.id('loc_a2'), 'rink-1', 'Main rink', pg_temp.s('nine_send'), pg_temp.s('nine_check'))$$),
  'ERR P0001', 'one rink links to one location');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$public.start_rink_link(pg_temp.id('rl2'), pg_temp.id('loc_b1'), 'rink-2', 'B rink', pg_temp.s('two_send'), pg_temp.s('two_check'))$$),
  'ERR P0001', 'organization B cannot link: the add-on is not allowed there');
select is(pg_temp.v($$public.start_rink_link(pg_temp.id('rl2'), pg_temp.id('loc_a2'), 'rink-2', 'B rink', pg_temp.s('two_send'), pg_temp.s('two_check'))$$),
  'ERR 42501', 'nor at a location of organization A');
select pg_temp.act_as('u_platform');
select pg_temp.v($$public.set_rink_addon(pg_temp.id('org_b'), true)$$);
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$public.start_rink_link(pg_temp.id('rl2'), pg_temp.id('loc_b1'), 'rink-2', 'B rink', pg_temp.s('two_send'), pg_temp.s('two_check'))$$),
  pg_temp.id('rl2')::text, 'once allowed, B links B1 to rink-2');
select is(pg_temp.cnt('rink_links'), 1::bigint, 'B''s admin sees only B''s link');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('rink_links'), 1::bigint, 'staff at A1 see A1''s link');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('rink_links'), 0::bigint, 'staff at A2 do not');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log l where l.table_name = 'rink_links'
           and (l.new_row::text ~ 'one_send|one_check' or coalesce(l.old_row::text, '') ~ 'one_send|one_check')), 0::bigint,
  'no secret is in the audit log');

-- ===========================================================================
-- The job: pending until RinkReports confirms
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.issue_rink_pass(pg_temp.id('rl1'), 'ice_operations', 'nonce-staff-0123456789a')$$), 'ERR P0001',
  'no pass while the link is pending');
select pg_temp.act_as('service_role');
select is((select string_agg(state || ' ' || want_counts || ' ' || (send_secret = pg_temp.s('one_send')), ',')
           from public.worker_rink_links_due(50) where link_id = pg_temp.id('rl1')),
  'pending false true', 'the job asks RinkReports about the pending link with its own secret, and wants no counts yet');
select pg_temp.act_as('postgres');
select is(pg_temp.answer('rl1', 'waiting', null, null), '{"events": 0, "new_alerts": 0}', 'RinkReports: still waiting');
select is(pg_temp.link_state('rl1'), 'pending', 'still pending');
select is(pg_temp.answer('rl1', 'confirmed', null, null), '{"events": 0, "new_alerts": 0}', 'RinkReports: a manager there confirmed');
select is(pg_temp.link_state('rl1'), 'active', 'the link is active');
select is(pg_temp.answer('rl2', 'confirmed', null, null), '{"events": 0, "new_alerts": 0}', 'B''s link is confirmed too');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$(select (last_answer_at is not null)::text from public.rink_link_health(pg_temp.id('org_a')))$$), 'true',
  'the admin sees when RinkReports last answered');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$(select count(*) from public.rink_link_health(pg_temp.id('org_a')))$$), '0', 'B reads nothing of A''s link health');

-- ===========================================================================
-- One-time passes
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.issue_rink_pass(pg_temp.id('rl1'), 'https://evil.example', 'nonce-staff-0123456789a')$$), 'ERR 22023',
  'a tile is a name from the fixed list, never an address');
select is(pg_temp.v($$public.issue_rink_pass(pg_temp.id('rl1'), 'ice_operations', 'short')$$), 'ERR 22023', 'the one-time value must be long enough');
select is(pg_temp.keep('p1', $$public.issue_rink_pass(pg_temp.id('rl1'), 'ice_operations', 'nonce-staff-0123456789a')$$), 'pass',
  'staff at A1 get a pass for the Ice operations tile');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.v($$public.issue_rink_pass(pg_temp.id('rl1'), 'ice_operations', 'nonce-staff-0123456789a')$$), 'ERR 42501',
  'another organization gets no pass for A''s rink');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v($$public.issue_rink_pass(pg_temp.id('rl1'), 'ice_operations', 'nonce-staff-0123456789a')$$), 'ERR 42501',
  'nor does staff of another location');
select pg_temp.act_as('postgres');
select is(pg_temp.swap('rl1', pg_temp.s('one_send'), pg_temp.g('p1'), 'nonce-staff-0123456789a'), null,
  'the secret Rec Reports sends does not work in the other direction');
select is(pg_temp.swap('rl2', pg_temp.s('two_check'), pg_temp.g('p1'), 'nonce-staff-0123456789a'), null,
  'another link''s secret does not swap this link''s pass');
select is(pg_temp.swap('rl1', pg_temp.s('one_check'), pg_temp.g('p1'), 'nonce-other-phone-00000'), null,
  'a pass from another phone (the wrong one-time value) is refused');
select is(pg_temp.swap('rl1', pg_temp.s('one_check'), pg_temp.g('p1'), 'nonce-staff-0123456789a'), null,
  'and that try used it up');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.keep('p2', $$public.issue_rink_pass(pg_temp.id('rl1'), 'ice_operations', 'nonce-staff-0123456789a')$$), 'pass', 'a new pass');
select pg_temp.act_as('postgres');
select is((select (r - 'person_ref')::text || ' ' || ((r ->> 'person_ref') ~ '^[0-9a-f-]{36}$')::text
           from pg_temp.swap('rl1', pg_temp.s('one_check'), pg_temp.g('p2'), 'nonce-staff-0123456789a') r),
  '{"aal2": true, "name": "Sam StaffA1", "tile": "ice_operations", "level": "edit", "version": 1} true',
  'RinkReports swaps it for a person reference, the name, the rink level, two-step and the tile: nothing else');
select is((select count(*) from private.rink_person_refs r where r.person_ref::text = pg_temp.id('p_staff_a1')::text), 0::bigint,
  'the person reference is not the person''s id');
select is(pg_temp.swap('rl1', pg_temp.s('one_check'), pg_temp.g('p2'), 'nonce-staff-0123456789a'), null, 'a pass works once');
select pg_temp.act_as('u_staff_a1');
select pg_temp.keep('p3', $$public.issue_rink_pass(pg_temp.id('rl1'), 'refrigeration', 'nonce-staff-0123456789a')$$);
select pg_temp.act_as('postgres');
update private.rink_passes set expires_at = now() - interval '1 second' where pass_hash = sha256(convert_to(pg_temp.g('p3'), 'UTF8'));
select is(pg_temp.swap('rl1', pg_temp.s('one_check'), pg_temp.g('p3'), 'nonce-staff-0123456789a'), null, 'a pass past its 60 seconds is refused');
select pg_temp.act_as('u_staff_a1');
select pg_temp.keep('p4', $$public.issue_rink_pass(pg_temp.id('rl1'), 'refrigeration', 'nonce-staff-0123456789a')$$);
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level)
values (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'rink_modules', 'none');
select is(pg_temp.swap('rl1', pg_temp.s('one_check'), pg_temp.g('p4'), 'nonce-staff-0123456789a'), null,
  'a pass is refused once its person has lost rink access (checked again at the swap)');
select pg_temp.act_as('service_role');
select is((select jsonb_array_length(end_sessions) from public.worker_rink_links_due(50) where link_id = pg_temp.id('rl1')), 1,
  'the job tells RinkReports to end that person''s sessions');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_staff_a1') and module_key = 'rink_modules';
select pg_temp.act_as('u_staff_a1');
select pg_temp.keep('p5', $$public.issue_rink_pass(pg_temp.id('rl1'), 'refrigeration', 'nonce-staff-0123456789a')$$);
select pg_temp.act_as('postgres');
insert into public.location_modules (organization_id, location_id, module_key, enabled)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'rink_modules', false);
select is(pg_temp.swap('rl1', pg_temp.s('one_check'), pg_temp.g('p5'), 'nonce-staff-0123456789a'), null,
  'and refused when RinkReports is switched off at the location');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('rink_links'), 0::bigint, 'switched off, staff see no link');
select is(pg_temp.v($$public.issue_rink_pass(pg_temp.id('rl1'), 'refrigeration', 'nonce-staff-0123456789a')$$), 'ERR 42501', 'and get no pass');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1') and module_key = 'rink_modules';
-- The top rink level: two-step sign-in first, and never more than at the pass's making.
select pg_temp.act_as('u_orgadmin_a');
select pg_temp.keep('p6', $$public.issue_rink_pass(pg_temp.id('rl1'), 'air_quality', 'nonce-admin-0123456789a')$$);
select pg_temp.act_as('postgres');
select is((select r ->> 'level' from pg_temp.swap('rl1', pg_temp.s('one_check'), pg_temp.g('p6'), 'nonce-admin-0123456789a') r), 'admin',
  'the organization admin opens a tile as rink manager');
-- Sign-out ends every session made from the person's passes.
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.end_my_rink_sessions()$$), '', 'staff sign out');
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_rink_links_due(50) d, jsonb_array_elements(d.end_sessions) x
           where d.link_id = pg_temp.id('rl1')), 1::bigint, 'the job passes the sign-out on (one person, the admin keeps theirs)');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- Counts and alerts: only counts, dates and known kinds cross
-- ===========================================================================
select pg_temp.act_as('service_role');
select is((select want_counts from public.worker_rink_links_due(50) where link_id = pg_temp.id('rl1')), true, 'counts are due for the active link');
select pg_temp.act_as('postgres');
select is(pg_temp.answer('rl1', 'confirmed', '[{"module": "refrigeration", "needs_attention": 2, "missed_logs": 1}, {"module": "ice_depth", "needs_attention": 0, "missed_logs": 3}]', null),
  '{"events": 0, "new_alerts": 0}', 'counts for two rink modules');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('rink_link_counts', 'link_id = ' || quote_literal(pg_temp.id('rl1'))), 2::bigint, 'staff at A1 read them');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('rink_link_counts', 'link_id = ' || quote_literal(pg_temp.id('rl1'))), 0::bigint, 'B does not');
select pg_temp.act_as('service_role');
select is((select want_counts from public.worker_rink_links_due(50) where link_id = pg_temp.id('rl1')), false, 'and are not asked again for 14 minutes');
select pg_temp.act_as('postgres');
select is(pg_temp.answer('rl1', 'confirmed', '[{"module": "pool", "needs_attention": 1, "missed_logs": 0}]', null), 'ERR 22023', 'an unknown module is refused');
select is(pg_temp.answer('rl1', 'confirmed', '[{"module": "refrigeration", "needs_attention": 1, "missed_logs": 0, "note": "compressor 3"}]', null),
  'ERR 22023', 'anything more than the three fields is refused (no typed text)');
select is(pg_temp.answer('rl1', 'confirmed', '[{"module": "refrigeration", "needs_attention": 1.5, "missed_logs": 0}]', null), 'ERR 22023', 'whole numbers only');
select is(pg_temp.answer('rl1', 'confirmed', '[{"module": "refrigeration", "needs_attention": 100001, "missed_logs": 0}]', null), 'ERR 22023', 'and at most 100,000');
select is(pg_temp.answer('rl1', 'confirmed', null, jsonb_build_array(pg_temp.alert('a1', 'reading_out_of_range'), pg_temp.alert('a2', 'log_missed', 'ice_depth'))),
  '{"events": 2, "new_alerts": 2}', 'two rink alerts arrive');
select is(pg_temp.events(), 2::bigint, 'each wrote one rink_alert.received event');
select is(pg_temp.answer('rl1', 'confirmed', null, jsonb_build_array(pg_temp.alert('a1', 'reading_out_of_range'), pg_temp.alert('a2', 'log_missed', 'ice_depth'))),
  '{"events": 0, "new_alerts": 0}', 'the same alerts again are not handled twice');
select is(pg_temp.events(), 2::bigint, 'still one event per alert');
select is(pg_temp.answer('rl1', 'confirmed', null, jsonb_build_array(pg_temp.alert('a3', 'fire'))), 'ERR 22023', 'an unknown kind is refused');
select is(pg_temp.answer('rl1', 'confirmed', null, jsonb_build_array(pg_temp.alert('a3', 'alarm') || '{"note": "Ammonia at 40 ppm"}')), 'ERR 22023',
  'an alert with typed text is refused');
select is(pg_temp.answer('rl1', 'confirmed', null, jsonb_build_array(pg_temp.alert('a3', 'alarm') || jsonb_build_object('tile', 'https://evil.example'))),
  'ERR 22023', 'an alert tile is a name from the list');
select is(pg_temp.answer('rl1', 'confirmed', null, jsonb_build_array(pg_temp.alert('a b', 'alarm'))), 'ERR 22023', 'an alert id has the contract''s shape');
select is(pg_temp.answer('rl2', 'confirmed', null, jsonb_build_array(pg_temp.alert('a1', 'log_missed'))), '{"events": 1, "new_alerts": 1}',
  'the same RinkReports id on another link is another alert');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('rink_alerts', 'link_id = ' || quote_literal(pg_temp.id('rl1'))), 2::bigint, 'staff at A1 read A1''s alerts');
select pg_temp.act_as('postgres');
insert into kept select 'ev_a1', a.event_id::text from public.rink_alerts a where a.remote_id = 'a1' and a.link_id = pg_temp.id('rl1');
select pg_temp.act_as('service_role');
select is((select string_agg(x::text, ',' order by x) from public.worker_rink_alert_recipients(pg_temp.g('ev_a1')::uuid) r (x)),
  (select string_agg(x::text, ',' order by x) from unnest(array[pg_temp.id('p_orgadmin_a'), pg_temp.id('p_locadmin_a1'), pg_temp.id('p_manager_a1'), pg_temp.id('p_staff_a1')]) x),
  'the alert goes to the people with rink edit or admin at A1 (not A2, not B, not a disabled account)');
select is((select kind || ' ' || module || ' ' || location_name from public.worker_rink_alert_for_event(pg_temp.g('ev_a1')::uuid)),
  'reading_out_of_range refrigeration A1 Arena', 'its title needs only the kind, the module and the place');
select pg_temp.act_as('postgres');

-- Work orders, for the kinds an admin chose: one per alert.
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.set_rink_alert_work_orders(pg_temp.id('rl1'), '{alarm}')$$), 'ERR 42501', 'staff cannot choose');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.set_rink_alert_work_orders(pg_temp.id('rl1'), '{alarm,nothing}')$$), 'ERR 22023', 'only kinds from the list');
select is(pg_temp.v($$public.set_rink_alert_work_orders(pg_temp.id('rl1'), '{alarm}')$$), '', 'the manager chooses: alarms open a work order');
select pg_temp.act_as('postgres');
select is(pg_temp.answer('rl1', 'confirmed', null, jsonb_build_array(pg_temp.alert('a4', 'alarm'))), '{"events": 1, "new_alerts": 1}', 'an alarm arrives');
insert into kept select 'ev_' || a.remote_id || '_' || a.link_id, a.event_id::text from public.rink_alerts a where a.event_id is not null;
select pg_temp.act_as('service_role');
select is((select count(*) from (select public.create_work_order_from_rink_alert(k.t::uuid) w from kept k
             where k.k like 'ev\_%\_%' order by k.k) x where x.w is not null), 1::bigint,
  'of every alert event so far, only the alarm opens a work order');
select is((select count(distinct public.create_work_order_from_rink_alert(k.t::uuid)) from kept k
           where k.k = 'ev_a4_' || pg_temp.id('rl1')), 1::bigint, 'running the handler again opens nothing new');
select pg_temp.act_as('postgres');
select is((select string_agg(source || ' ' || title || ' ' || priority || ' ' || status, ',') from public.work_orders where source = 'rink_alert'),
  'rink_alert Refrigeration: alarm urgent open', 'one urgent work order with a plain title');

-- At most 60 events per link and hour; the rest are kept, marked capped.
select is(pg_temp.answer('rl1', 'confirmed', null,
            (select jsonb_agg(pg_temp.alert('bulk' || i, 'log_missed')) from generate_series(1, 70) i)),
  '{"events": 57, "new_alerts": 70}', 'a flood of 70 alerts writes only 57 more events (60 in the hour)');
select is((select count(*) from public.rink_alerts where link_id = pg_temp.id('rl1') and events_capped), 13::bigint, 'the other 13 are kept, capped');

-- ===========================================================================
-- Ending a link
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.end_rink_link(pg_temp.id('rl1'))$$), 'ERR 42501', 'staff cannot unlink');
select pg_temp.keep('p7', $$public.issue_rink_pass(pg_temp.id('rl1'), 'ice_depth', 'nonce-staff-0123456789a')$$);
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v($$public.end_rink_link(pg_temp.id('rl1'))$$), '', 'the location''s admin can');
select is(pg_temp.link_state('rl1'), 'ended/admin', 'it ends at once');
select pg_temp.act_as('postgres');
select is(pg_temp.swap('rl1', pg_temp.s('one_check'), pg_temp.g('p7'), 'nonce-staff-0123456789a'), null, 'a pass made before is useless');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.issue_rink_pass(pg_temp.id('rl1'), 'ice_depth', 'nonce-staff-0123456789a')$$), 'ERR P0001', 'no new pass');
select pg_temp.act_as('service_role');
select is((select state || ' ' || end_sessions::text from public.worker_rink_links_due(50) where link_id = pg_temp.id('rl1')), 'ended []',
  'the job still tells RinkReports it ended');
select pg_temp.act_as('postgres');
select is(pg_temp.answer('rl1', 'ended', null, null), '{"events": 0, "new_alerts": 0}', 'RinkReports confirms');
select is((select count(*) from private.rink_link_secrets where link_id = pg_temp.id('rl1')), 0::bigint, 'and both secrets are gone');
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_rink_links_due(50) where link_id = pg_temp.id('rl1')), 0::bigint, 'the job calls no more');
select pg_temp.act_as('postgres');
select is(pg_temp.answer('rl2', 'ended', null, null), '{"events": 0, "new_alerts": 0}', 'RinkReports unlinks B''s rink from its side');
select is(pg_temp.link_state('rl2'), 'ended/rinkreports', 'B''s link ends');
select is((select count(*) from private.rink_link_secrets where link_id = pg_temp.id('rl2')), 0::bigint, 'with its secrets');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.start_rink_link(pg_temp.id('rl3'), pg_temp.id('loc_a1'), 'rink-1', 'Main rink', pg_temp.s('three_send'), pg_temp.s('three_check'))$$),
  pg_temp.id('rl3')::text, 'after an unlink the rink can be linked again');

-- A pending link nobody confirmed ends by itself.
select pg_temp.act_as('postgres');
set session_replication_role = replica;
update public.rink_links set created_at = now() - interval '8 days' where id = pg_temp.id('rl3');
set session_replication_role = origin;
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_rink_links_due(50) where link_id = pg_temp.id('rl3') and state = 'ended'), 1::bigint,
  'a link not confirmed within 7 days ends');
select pg_temp.act_as('postgres');
select is(pg_temp.link_state('rl3'), 'ended/not_confirmed', 'marked not confirmed');

-- Withdrawing the add-on ends every link and hides everything.
select pg_temp.act_as('u_orgadmin_a');
select pg_temp.v($$public.start_rink_link(pg_temp.id('rl4'), pg_temp.id('loc_a2'), 'rink-4', 'Practice rink', pg_temp.s('four_send'), pg_temp.s('four_check'))$$);
select pg_temp.act_as('u_platform');
select is(pg_temp.v($$public.set_rink_addon(pg_temp.id('org_a'), false)$$), '', 'a platform admin withdraws the add-on');
select is(pg_temp.link_state('rl4'), 'ended/add_on_withdrawn', 'the live link ends');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('rink_links') + pg_temp.cnt('rink_alerts') + pg_temp.cnt('rink_link_counts'), 0::bigint,
  'with the add-on off, nothing about rinks shows, even to the organization admin');
select is(pg_temp.v($$public.can_link_rink(pg_temp.id('loc_a2'))$$), 'false', 'and nothing can be linked');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
