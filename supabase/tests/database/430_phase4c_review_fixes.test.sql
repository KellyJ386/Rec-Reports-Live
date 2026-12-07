-- Phase 4c review fixes (20261210000200): L1 over-capacity caps (1 per person per hour, the first alert of a space each
-- hour never held back by the per-person cap), L2 no alert for counts taken more than 2 hours ago, L3 the worker functions
-- re-check over_capacity / events_capped / is_handoff, L4 only the author or a daily_log admin corrects an entry,
-- G1 worker_place_for_event (names only), G2 reorder_daily_log_categories.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(66);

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
delete from public.daily_log_reads;
delete from public.daily_log_entries;
delete from public.headcounts;
delete from public.headcount_points;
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

-- people_names: first names by person id, readable by every role (for readable recipient lists).
create temp table people_names as select id, first_name from public.people;
grant select on people_names to public;

-- ---------------------------------------------------------------------------
-- Helpers for this file
-- ---------------------------------------------------------------------------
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
create function pg_temp.cat(p_org text, p_key text) returns uuid language sql stable security definer set search_path = ''
as $f$ select c.id from public.daily_log_categories c where c.organization_id = pg_temp.id(p_org) and c.key = p_key $f$;
grant execute on function pg_temp.cat(text, text) to public;
-- rec: the SQL of a record_headcount call.
create function pg_temp.rec(p_loc text, p_space text, p_count integer, p_csid uuid, p_counted_at timestamptz default null)
returns text language sql stable as $f$
  select format('public.record_headcount(%L::uuid, %L::uuid, %L::integer, %L::uuid, %L::timestamptz)',
                pg_temp.id(p_loc), pg_temp.id(p_space), p_count, p_csid, p_counted_at)
$f$;
grant execute on function pg_temp.rec(text, text, integer, uuid, timestamptz) to public;
-- post: the SQL of a post_daily_log_entry call at a location of org A.
create function pg_temp.post(p_loc text, p_body text, p_handoff boolean default false, p_space text default null,
                             p_corrects uuid default null)
returns text language sql stable as $f$
  select format('public.post_daily_log_entry(%L::uuid, %L::uuid, %L, %L::uuid, %L::uuid, %L::boolean, %L::uuid)',
                pg_temp.id(p_loc), pg_temp.cat('org_a', 'general'), p_body, gen_random_uuid(),
                case when p_space is not null then pg_temp.id(p_space) end, p_handoff, p_corrects)
$f$;
grant execute on function pg_temp.post(text, text, boolean, text, uuid) to public;
create temp table ids (k text primary key, id uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $f$ select id from ids where k = p_k $f$;
grant execute on function pg_temp.gid(text) to public;
-- ev: the id of the event about a row (null when none was emitted).
create function pg_temp.ev(p_entity uuid) returns uuid language sql stable security definer set search_path = ''
as $f$ select e.id from public.outbox_events e where e.entity_id = p_entity $f$;
-- fake_ev: an event of the given type that names a row which never emitted one (what a forged or replayed event looks like).
create function pg_temp.fake_ev(p_type text, p_key text, p_row uuid) returns uuid language sql volatile security definer set search_path = ''
as $f$
  insert into public.outbox_events (organization_id, location_id, type, entity_table, entity_id, correlation_id, payload)
  values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), p_type, 'test', p_row, gen_random_uuid(), jsonb_build_object(p_key, p_row))
  returning id
$f$;

update public.spaces set capacity = 50 where id = pg_temp.id('space_a1');
update public.spaces set capacity = 10 where id = pg_temp.id('space_a1_lane');
update public.spaces set capacity = 30 where id = pg_temp.id('space_a2');

-- ===========================================================================
-- L1: over-capacity caps
-- ===========================================================================
select is(private.max_over_capacity_per_person_per_hour(), 1, 'L1: the per-person over-capacity cap is 1 per hour');
select is(private.max_over_capacity_per_space_per_hour(), 4, 'L1: the per-space cap stays 4 per hour');
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
insert into ids values ('a1', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 60, gen_random_uuid()))::uuid);
insert into ids values ('a2', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 61, gen_random_uuid()))::uuid);
insert into ids values ('lane1', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1_lane', 11, gen_random_uuid()))::uuid);
insert into ids values ('lane2', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1_lane', 12, gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select is((select events_capped from public.headcounts where id = pg_temp.gid('a1')), false, 'L1: staff A1''s first over-capacity count alerts');
select is((select events_capped from public.headcounts where id = pg_temp.gid('a2')), true, 'L1: their second, for the same space in the same hour, is held back (1 per person per hour)');
select is((select events_capped from public.headcounts where id = pg_temp.gid('lane1')), false,
  'L1: their first count over capacity in ANOTHER space still alerts: the first alert of a space each hour is never held back by the per-person cap');
select is((select events_capped from public.headcounts where id = pg_temp.gid('lane2')), true, 'L1: a second one for that space is held back again');
select is((select count(*) from public.outbox_events where type = 'headcount.over_capacity'), 2::bigint, 'L1: two events, one per space');
select pg_temp.act_as('u_manager_a1');
insert into ids values ('m1', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 62, gen_random_uuid()))::uuid);
insert into ids values ('m2', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 63, gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select is((select string_agg(events_capped::text, ',' order by count) from public.headcounts where id in (pg_temp.gid('m1'), pg_temp.gid('m2'))), 'false,true',
  'L1: twin: another person''s first alert for the space goes out, their second is held back');
-- The first alert of a space still counts against the space cap: three more people can alert, the fourth cannot.
select pg_temp.act_as('u_locadmin_a1');
insert into ids values ('la1', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 64, gen_random_uuid()))::uuid);
select pg_temp.act_as('u_orgadmin_a');
insert into ids values ('oa1', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 65, gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
delete from private.rate_limit_counters where bucket = 'headcounts.over_capacity_person';
select pg_temp.act_as('u_staff_a1');
insert into ids values ('a3', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 66, gen_random_uuid()))::uuid);
select pg_temp.act_as('postgres');
select is((select string_agg(events_capped::text, ',' order by count) from public.headcounts where id in (pg_temp.gid('la1'), pg_temp.gid('oa1'), pg_temp.gid('a3'))), 'false,false,true',
  'L1: the space cap of 4 per hour still holds (the 5th alert is held back even with a fresh personal allowance)');
select is((select count(*) from public.outbox_events where type = 'headcount.over_capacity' and payload ->> 'space_id' = pg_temp.id('space_a1')::text), 4::bigint,
  'L1: four alerts for the space this hour');
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 5, gen_random_uuid())), '^[0-9a-f-]{36}$', 'L1: a count within capacity is never limited by the alert caps');

-- ===========================================================================
-- L2: no alert for a count taken more than 2 hours ago
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
insert into ids values ('late', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 70, gen_random_uuid(), now() - interval '3 hours'))::uuid);
select pg_temp.act_as('postgres');
select is((select over_capacity::text || '|' || events_capped::text from public.headcounts where id = pg_temp.gid('late')), 'true|false',
  'L2: a count above capacity taken 3 hours ago saves as over capacity, with nothing held back');
select is(pg_temp.ev(pg_temp.gid('late')), null, 'L2: and emits no headcount.over_capacity');
select is((select count(*) from private.rate_limit_counters where bucket like 'headcounts.over_capacity%'), 0::bigint, 'L2: and uses none of the alert caps');
select pg_temp.act_as('u_staff_a1');
insert into ids values ('recent', pg_temp.v(pg_temp.rec('loc_a1', 'space_a1', 71, gen_random_uuid(), now() - interval '110 minutes'))::uuid);
select pg_temp.act_as('postgres');
select isnt(pg_temp.ev(pg_temp.gid('recent')), null, 'L2: twin: one taken 110 minutes ago alerts');
select is((select count(*) from public.headcounts where id = pg_temp.gid('late') and counted_at >= now() - interval '7 days'), 1::bigint,
  'L2: the late count is still within the 7-day window and kept');

-- ===========================================================================
-- L3: the worker functions re-check the row
-- ===========================================================================
select pg_temp.act_as('postgres');
insert into ids values ('ev_real', pg_temp.ev(pg_temp.gid('a1')));
insert into ids values ('ev_capped', pg_temp.fake_ev('headcount.over_capacity', 'headcount_id', pg_temp.gid('a2')));
insert into ids values ('ev_late', pg_temp.fake_ev('headcount.over_capacity', 'headcount_id', pg_temp.gid('late')));
insert into ids values ('ev_within', pg_temp.fake_ev('headcount.over_capacity', 'headcount_id', (select id from public.headcounts where count = 5 limit 1)));
select pg_temp.act_as('service_role');
select cmp_ok((select count(*) from public.worker_over_capacity_recipients(pg_temp.gid('ev_real'))), '>', 0::bigint, 'L3: an over-capacity count that alerted has recipients');
select is((select count(*) from public.worker_over_capacity_recipients(pg_temp.gid('ev_capped'))), 0::bigint, 'L3: an event naming a held-back count tells nobody');
select is((select count(*) from public.worker_over_capacity_recipients(pg_temp.gid('ev_within'))), 0::bigint, 'L3: an event naming a count within capacity tells nobody');
select cmp_ok((select count(*) from public.worker_over_capacity_recipients(pg_temp.gid('ev_late'))), '>', 0::bigint,
  'L3: a late count over capacity is not held back, so an event about it would still find people (the RPC never emits one: L2)');

-- handoffs: a held-back handoff and an ordinary entry
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_a1');
insert into ids values ('h_ok', pg_temp.v(pg_temp.post('loc_a1', 'Heater noise', true, 'space_a1'))::uuid);
insert into ids values ('plain', pg_temp.v(pg_temp.post('loc_a1', 'Plain line'))::uuid);
select pg_temp.act_as('postgres');
select is((select count(*) from generate_series(1, 19) n where public.consume_rate_limit('daily_log.handoff_posted', pg_temp.id('org_a')::text || ':' || pg_temp.id('loc_a1')::text, 20, 3600)), 19::bigint,
  'the A1 handoff counter is brought to 20');
select pg_temp.act_as('u_manager_a1');
insert into ids values ('h_cap', pg_temp.v(pg_temp.post('loc_a1', 'Over the cap', true))::uuid);
select pg_temp.act_as('postgres');
select is((select events_capped from public.daily_log_entries where id = pg_temp.gid('h_cap')), true, 'the 21st handoff saves with events_capped');
insert into ids values ('ev_h_ok', pg_temp.ev(pg_temp.gid('h_ok')));
insert into ids values ('ev_h_cap', pg_temp.fake_ev('handoff.posted', 'entry_id', pg_temp.gid('h_cap')));
insert into ids values ('ev_plain', pg_temp.fake_ev('handoff.posted', 'entry_id', pg_temp.gid('plain')));
select pg_temp.act_as('service_role');
select cmp_ok((select count(*) from public.worker_handoff_recipients(pg_temp.gid('ev_h_ok'))), '>', 0::bigint, 'L3: a handoff that alerted has recipients');
select is((select count(*) from public.worker_handoff_recipients(pg_temp.gid('ev_h_cap'))), 0::bigint, 'L3: an event naming a held-back handoff tells nobody');
select is((select count(*) from public.worker_handoff_recipients(pg_temp.gid('ev_plain'))), 0::bigint, 'L3: an event naming an ordinary entry tells nobody');
-- admin_attention still counts the held-back handoff for the people who have not read it
select pg_temp.act_as('u_locadmin_a1');
select is((select handoffs_unread_by_me from public.admin_attention(pg_temp.id('loc_a1'))), 2::bigint,
  'L1: the held-back handoff still counts in handoffs_unread_by_me (2 unread handoffs by others at A1)');

-- ===========================================================================
-- L4: corrections by the author or a daily_log admin only
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
insert into ids values ('mgr_entry', pg_temp.v(pg_temp.post('loc_a1', 'Manager line'))::uuid);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(pg_temp.post('loc_a1', 'Staff fixes the manager', false, null, pg_temp.gid('mgr_entry'))),
  'ERR 42501 only the author or a log admin can correct an entry', 'L4: staff (daily_log edit) cannot correct someone else''s entry');
select is(pg_temp.cnt('daily_log_entries', format('corrects_entry_id = %L', pg_temp.gid('mgr_entry'))), 0::bigint, 'L4: and nothing is written');
select is(pg_temp.v(pg_temp.post('loc_a1', 'Staff fixes the manager, as a handoff', true, null, pg_temp.gid('mgr_entry'))),
  'ERR 42501 only the author or a log admin can correct an entry', 'L4: not as a handoff either');
insert into ids values ('own_fix', pg_temp.v(pg_temp.post('loc_a1', 'Plain line, fixed', false, null, pg_temp.gid('plain')))::uuid);
select isnt(pg_temp.gid('own_fix'), null, 'L4: twin: the author corrects their own entry');
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.v(pg_temp.post('loc_a1', 'Manager fixes staff', false, null, pg_temp.gid('plain'))), '^[0-9a-f-]{36}$',
  'L4: a daily_log admin at the location (the manager) corrects staff''s entry');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(pg_temp.post('loc_a1', 'Org admin fixes the manager', false, null, pg_temp.gid('mgr_entry'))), '^[0-9a-f-]{36}$',
  'L4: so does the org admin (daily_log admin everywhere)');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level)
values (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), 'daily_log', 'edit');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(pg_temp.post('loc_a1', 'Manager at edit fixes staff', false, null, pg_temp.gid('plain'))),
  'ERR 42501 only the author or a log admin can correct an entry', 'L4: with daily_log lowered to edit, the manager cannot correct staff''s entry');
select matches(pg_temp.v(pg_temp.post('loc_a1', 'Manager fixes own', false, null, pg_temp.gid('mgr_entry'))), '^[0-9a-f-]{36}$',
  'L4: twin: but still corrects their own');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_manager_a1') and module_key = 'daily_log';
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v(pg_temp.post('loc_a1', 'Other location', false, null, pg_temp.gid('plain'))), 'ERR 42501 not allowed', 'L4: staff A2 cannot write at A1 at all');

-- ===========================================================================
-- G1: worker_place_for_event
-- ===========================================================================
select pg_temp.act_as('service_role');
select is((select location_id::text || '|' || location_name || '|' || coalesce(space_id::text, '-') || '|' || coalesce(space_name, '-')
           from public.worker_place_for_event(pg_temp.gid('ev_real'))),
  pg_temp.id('loc_a1')::text || '|A1 Arena|' || pg_temp.id('space_a1')::text || '|A1 Main Pool', 'G1: an over-capacity event: the location and the space');
select is((select location_name || '|' || coalesce(space_name, '-') from public.worker_place_for_event(pg_temp.gid('ev_h_ok'))),
  'A1 Arena|A1 Main Pool', 'G1: a handoff with a space: the location and the space');
select is((select count(*) from public.worker_place_for_event(pg_temp.gid('ev_h_ok'))), 1::bigint, 'G1: one row');
select is((select location_name || '|' || coalesce(space_name, '-') from public.worker_place_for_event(pg_temp.gid('ev_h_cap'))),
  'A1 Arena|-', 'G1: a handoff without a space: the location only');
select is((select string_agg(x, ',' order by x) from public.worker_place_for_event(pg_temp.gid('ev_h_ok')) r, jsonb_object_keys(to_jsonb(r)) x),
  'location_id,location_name,space_id,space_name', 'G1: it returns ids and names only');
select is((select count(*) from public.worker_place_for_event(pg_temp.gid('ev_h_ok')) r where to_jsonb(r)::text like '%Heater%'), 0::bigint,
  'G1: never the entry body');
select pg_temp.act_as('postgres');
insert into ids values ('ev_task', pg_temp.fake_ev('task.created', 'entry_id', pg_temp.gid('h_ok')));
insert into ids values ('ev_wrongkey', pg_temp.fake_ev('handoff.posted', 'headcount_id', pg_temp.gid('h_ok')));
insert into ids values ('ev_mixed', pg_temp.fake_ev('headcount.over_capacity', 'headcount_id', pg_temp.gid('h_ok')));
insert into public.outbox_events (id, organization_id, location_id, type, entity_table, entity_id, correlation_id, payload)
values (pg_temp.id('ev_b_names_a'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), 'headcount.over_capacity', 'test', pg_temp.gid('a1'),
        pg_temp.id('ev_b_names_a'), jsonb_build_object('headcount_id', pg_temp.gid('a1')));
select pg_temp.act_as('service_role');
select is((select count(*) from public.worker_place_for_event(pg_temp.gid('ev_task'))), 0::bigint, 'G1: another event type: nothing');
select is((select count(*) from public.worker_place_for_event(pg_temp.gid('ev_wrongkey'))), 0::bigint, 'G1: a handoff event without entry_id: nothing');
select is((select count(*) from public.worker_place_for_event(pg_temp.gid('ev_mixed'))), 0::bigint, 'G1: an over-capacity event naming a log entry: nothing');
select is((select count(*) from public.worker_place_for_event(pg_temp.id('ev_b_names_a'))), 0::bigint, 'G1: an org B event naming an org A count: nothing');
select is((select count(*) from public.worker_place_for_event(gen_random_uuid())), 0::bigint, 'G1: an unknown event: nothing');
select pg_temp.act_as_service('u_orgadmin_a');
select is(pg_temp.try(format('select * from public.worker_place_for_event(%L)', pg_temp.gid('ev_real'))), '42501', 'G1: service_role carrying a user JWT is refused');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try(format('select * from public.worker_place_for_event(%L)', pg_temp.gid('ev_real'))), '42501', 'G1: a signed-in user cannot call it');
select pg_temp.act_as('anon');
select is(pg_temp.try(format('select * from public.worker_place_for_event(%L)', pg_temp.gid('ev_real'))), '42501', 'G1: anon cannot call it');

-- ===========================================================================
-- G2: reorder_daily_log_categories
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
create temp table cats as
  select c.id, c.key from public.daily_log_categories c where c.organization_id = pg_temp.id('org_a') and c.archived_at is null;
grant select on cats to public;
-- the reverse of the current order
create function pg_temp.cat_ids(p_order text) returns uuid[] language sql stable security definer set search_path = ''
as $f$ select array_agg(c.id order by case when p_order = 'reverse' then -c.sort_order else c.sort_order end, c.id)
       from public.daily_log_categories c where c.organization_id = pg_temp.id('org_a') and c.archived_at is null $f$;
grant execute on function pg_temp.cat_ids(text) to public;
insert into ids values ('first_before', (pg_temp.cat_ids('asc'))[1]);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), pg_temp.cat_ids('reverse'))), '',
  'G2: org admin A puts the categories in reverse order in one call');
select pg_temp.act_as('postgres');
select is((select string_agg(c.sort_order::text, ',' order by c.sort_order) from public.daily_log_categories c
           where c.organization_id = pg_temp.id('org_a') and c.archived_at is null), '10,20,30,40,50,60', 'G2: sort_order is 10, 20, 30 ...');
select is((select sort_order from public.daily_log_categories where id = pg_temp.gid('first_before')), 60, 'G2: the first is now last');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), (pg_temp.cat_ids('asc'))[1:5])),
  'ERR 22023 list every active category once', 'G2: a list that leaves one out is refused');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), pg_temp.cat_ids('asc') || (pg_temp.cat_ids('asc'))[1])),
  'ERR 22023 list every active category once', 'G2: a list with a repeat is refused');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), pg_temp.cat_ids('asc') || pg_temp.cat('org_b', 'general'))),
  'ERR 22023 list every active category once', 'G2: a list with another organization''s category is refused');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), array_append(pg_temp.cat_ids('asc'), null))),
  'ERR 22023 list every active category once', 'G2: a null in the list is refused');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, null)', pg_temp.id('org_a'))),
  'ERR 22023 list every active category once', 'G2: no list is refused');
select pg_temp.act_as('postgres');
update public.daily_log_categories set archived_at = now() where id = pg_temp.cat('org_a', 'staffing');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), (select array_agg(id) from cats))),
  'ERR 22023 list every active category once', 'G2: a list with an archived category is refused');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), pg_temp.cat_ids('asc'))), '',
  'G2: twin: the active ones only is fine');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_b'), pg_temp.cat_ids('asc'))), 'ERR 42501 not allowed',
  'G2: org admin A cannot reorder org B''s categories');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), pg_temp.cat_ids('asc'))), 'ERR 42501 not allowed',
  'G2: a daily_log admin at one location only (the manager) cannot: categories are organization-wide');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), pg_temp.cat_ids('asc'))), 'ERR 42501 not allowed', 'G2: staff cannot');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), pg_temp.cat_ids('asc'))), 'ERR 42501 not allowed', 'G2: org admin B cannot');
select pg_temp.act_as('anon');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), pg_temp.cat_ids('asc'))),
  'ERR 42501 permission denied for function reorder_daily_log_categories', 'G2: anon cannot call it');
select pg_temp.act_as('service_role');
select is(pg_temp.v(format('public.reorder_daily_log_categories(%L, %L::uuid[])', pg_temp.id('org_a'), pg_temp.cat_ids('asc'))), 'ERR 42501 not signed in',
  'G2: the server key without a user cannot');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log where table_name = 'daily_log_categories' and action = 'update'
           and actor_user_id = pg_temp.id('u_orgadmin_a')) > 0, true, 'G2: the new order is in the audit log');

select * from finish();
rollback;
