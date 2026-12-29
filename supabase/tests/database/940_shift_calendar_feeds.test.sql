-- Staff calendar sync (20261227000100): a person's own shifts as a calendar feed. Only the person turns their feed on or off;
-- staff_shift_feed (anon only) answers with that person's own published shifts and nothing else; every address that does not
-- work, and every person who has left, gets the same null.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(59);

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

create function pg_temp.err(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.err(text) to public;
-- The token of the last issue, kept by the test only (the database keeps its hash).
create temp table tok (k text primary key, t text);
grant select, insert, update on tok to public;
create function pg_temp.feed(p_k text) returns jsonb language sql volatile as
$$ select public.staff_shift_feed((select t from tok where k = p_k)) $$;
grant execute on function pg_temp.feed(text) to public;
-- Read as a calendar app does: anon, no user.
create function pg_temp.read_feed(p_k text) returns jsonb language plpgsql as $$
declare v jsonb;
begin
  perform pg_temp.act_as('anon');
  v := pg_temp.feed(p_k);
  perform pg_temp.act_as('postgres');
  return v;
end $$;
create function pg_temp.titles(p_feed jsonb) returns text language sql immutable as
$$ select string_agg(s ->> 'position', ',' order by s ->> 'start_at') from jsonb_array_elements(p_feed -> 'shifts') s $$;

-- One position per shift, so a shift can be told by its name. Weeks around now: this week published at A1 and A2, next week a
-- draft at A1, a published week at B1. The shifts of Sam (staff A1) that must show: 'Soon' and 'Past'.
insert into public.positions (id, organization_id, location_id, name)
select pg_temp.id('pos_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), v.k
from (values ('Soon', 'org_a', 'loc_a1'), ('Past', 'org_a', 'loc_a1'), ('Cancelled', 'org_a', 'loc_a1'), ('Open', 'org_a', 'loc_a1'),
             ('Coworker', 'org_a', 'loc_a1'), ('Draft', 'org_a', 'loc_a1'), ('Elsewhere', 'org_a', 'loc_a2'),
             ('OrgB', 'org_b', 'loc_b1'), ('TooOld', 'org_a', 'loc_a1'), ('TooFar', 'org_a', 'loc_a1')) v (k, org, loc);
insert into public.schedules (id, organization_id, location_id, week_start, status, published_at)
select pg_temp.id('sched_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), current_date + v.d, v.st, case when v.st = 'published' then now() end
from (values ('a1', 'org_a', 'loc_a1', -3, 'published'), ('a1_draft', 'org_a', 'loc_a1', 4, 'draft'),
             ('a1_old', 'org_a', 'loc_a1', -17, 'published'), ('a1_far', 'org_a', 'loc_a1', 123, 'published'),
             ('a2', 'org_a', 'loc_a2', -3, 'published'), ('b1', 'org_b', 'loc_b1', -3, 'published')) v (k, org, loc, d, st);
insert into public.shifts (id, organization_id, location_id, schedule_id, position_id, space_id, starts_at, ends_at, assigned_person_id, notes, status, cancelled_at)
select pg_temp.id('shift_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('sched_' || v.sc), pg_temp.id('pos_' || v.k),
       case when v.k = 'Soon' then pg_temp.id('space_a1_lane') end, x.s, x.s + interval '4 hours',
       case when v.person is not null then pg_temp.id(v.person) end, 'Secret note ' || v.k,
       case when v.k = 'Cancelled' then 'cancelled' else 'scheduled' end, case when v.k = 'Cancelled' then now() end
from (values ('Soon', 'org_a', 'loc_a1', 'a1', 1, 'p_staff_a1'), ('Past', 'org_a', 'loc_a1', 'a1', -2, 'p_staff_a1'),
             ('Cancelled', 'org_a', 'loc_a1', 'a1', 2, 'p_staff_a1'), ('Open', 'org_a', 'loc_a1', 'a1', 2, null),
             ('Coworker', 'org_a', 'loc_a1', 'a1', 1, 'p_manager_a1'), ('Draft', 'org_a', 'loc_a1', 'a1_draft', 6, 'p_staff_a1'),
             ('TooOld', 'org_a', 'loc_a1', 'a1_old', -16, 'p_staff_a1'), ('TooFar', 'org_a', 'loc_a1', 'a1_far', 124, 'p_staff_a1'),
             ('Elsewhere', 'org_a', 'loc_a2', 'a2', 1, 'p_staff_a2'), ('OrgB', 'org_b', 'loc_b1', 'b1', 1, 'p_staff_b1'))
     v (k, org, loc, sc, d, person)
     cross join lateral (select ((current_date + v.d) + time '09:00') at time zone l.timezone as s from public.locations l where l.id = pg_temp.id(v.loc)) x;

-- ---------------------------------------------------------------------------
-- Privileges
-- ---------------------------------------------------------------------------
select is((select string_agg(r, ',' order by r) from unnest(array['anon', 'authenticated', 'service_role']) r
           where has_function_privilege(r, 'public.staff_shift_feed(text)', 'execute')), 'anon', 'only anon reads a feed');
select is((select string_agg(r, ',' order by r) from unnest(array['anon', 'authenticated', 'service_role']) r
           where has_function_privilege(r, 'public.issue_my_shift_feed(uuid)', 'execute')
              or has_function_privilege(r, 'public.turn_off_my_shift_feed(uuid)', 'execute')), 'authenticated,service_role',
  'anon cannot turn a feed on or off');
select ok(not has_column_privilege('authenticated', 'public.shift_calendar_feeds', 'token_hash', 'select'), 'no API role reads the token hash');
select ok(not has_any_column_privilege('service_role', 'public.shift_calendar_feeds', 'select,insert,update'), 'the server key has nothing on the table');
select ok(not has_table_privilege('authenticated', 'public.shift_calendar_feeds', 'insert')
          and not has_any_column_privilege('authenticated', 'public.shift_calendar_feeds', 'insert,update')
          and not has_table_privilege('authenticated', 'public.shift_calendar_feeds', 'delete'), 'a signed-in person writes only through the RPCs');

-- ---------------------------------------------------------------------------
-- Turning it on
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
insert into tok values ('sam', public.issue_my_shift_feed(pg_temp.id('org_a')));
select matches((select t from tok where k = 'sam'), '^[A-Za-z0-9_-]{43}$', 'the token is 43 characters of base64url');
select is((select turned_on from public.shift_calendar_feeds), true, 'Sam reads their own row: on');
select pg_temp.act_as('postgres');
select is((select f.token_hash from public.shift_calendar_feeds f where f.person_id = pg_temp.id('p_staff_a1')),
  (select sha256(convert_to(t, 'UTF8')) from tok where k = 'sam'), 'only the SHA-256 of the token is stored');
select is((select count(*) from public.audit_log a where a.table_name = 'shift_calendar_feeds' and a.new_row ->> 'token_hash' = '[redacted]'), 1::bigint,
  'the audit log redacts the hash');

-- ---------------------------------------------------------------------------
-- What the feed holds
-- ---------------------------------------------------------------------------
create temp table got as select pg_temp.read_feed('sam') as f;
select is(pg_temp.titles((select f from got)), 'Past,Soon',
  'only Sam''s own shifts in published weeks, 14 days back to 120 ahead: no cancelled, open or draft shift, no coworker, no org B');
select is((select string_agg(k, ',' order by k) from got, jsonb_object_keys(f) k), 'generated_at,shifts,truncated', 'the answer has exactly these keys');
select is((select string_agg(distinct k, ',' order by k) from got, jsonb_array_elements(f -> 'shifts') s, jsonb_object_keys(s) k),
  'area,end_at,location,position,start_at,uid', 'a shift has exactly these keys');
select is((select s ->> 'area' || '|' || (s ->> 'location') from got, jsonb_array_elements(f -> 'shifts') s where s ->> 'position' = 'Soon'),
  'A1 Lane 1|A1 Arena', 'the area and the location are named');
select ok((select f::text !~* 'secret|Sam|StaffA1|Mia' from got), 'no note and no name of a person');
select ok((select position(pg_temp.id('shift_Soon')::text in f::text) = 0 and position(pg_temp.id('p_staff_a1')::text in f::text) = 0
                  and position(pg_temp.id('org_a')::text in f::text) = 0 from got), 'no id leaves');
select is((select (s ->> 'start_at')::timestamptz from got, jsonb_array_elements(f -> 'shifts') s where s ->> 'position' = 'Soon'),
  (select starts_at from public.shifts where id = pg_temp.id('shift_Soon')), 'the time is the shift''s');
select is((select (pg_temp.read_feed('sam')) -> 'shifts' -> 1 ->> 'uid'), (select f -> 'shifts' -> 1 ->> 'uid' from got), 'the uid is stable');

-- A swap: the shift leaves one feed and enters the other.
update public.shifts set assigned_person_id = pg_temp.id('p_staff_a1') where id = pg_temp.id('shift_Open');
select is(pg_temp.titles(pg_temp.read_feed('sam')), 'Past,Soon,Open', 'a shift Sam picks up appears');
update public.shifts set assigned_person_id = null where id = pg_temp.id('shift_Open');
select is(pg_temp.titles(pg_temp.read_feed('sam')), 'Past,Soon', 'and leaves when it is no longer theirs');

select is((select count(*) from public.shifts s where s.assigned_person_id = pg_temp.id('p_staff_a1')), 6::bigint, 'twin: Sam holds six shifts in all, so four are left out');

-- ---------------------------------------------------------------------------
-- The same null for everything that does not work
-- ---------------------------------------------------------------------------
insert into tok values ('wrong', repeat('A', 43)), ('short', 'abc'), ('null', null), ('odd', repeat('!', 43));
select is(pg_temp.read_feed(k), null, 'null for a token that is ' || k) from tok where k in ('wrong', 'short', 'null', 'odd') order by k;
select is(pg_temp.err($$set local role authenticated; select public.staff_shift_feed('x')$$), '42501 permission denied for function staff_shift_feed',
  'a signed-in person cannot call it');
select pg_temp.act_as('postgres');

-- A login that is disabled, removed or replaced ends the address for good.
create function pg_temp.sam_again(p_k text) returns void language plpgsql as $$
begin
  perform pg_temp.act_as('u_staff_a1');
  insert into tok values (p_k, public.issue_my_shift_feed(pg_temp.id('org_a'))) on conflict (k) do update set t = excluded.t;
  perform pg_temp.act_as('postgres');
end $$;
update public.accounts set disabled_at = now() where id = pg_temp.id('acct_staff_a1');
select is(pg_temp.read_feed('sam'), null, 'a disabled account: null');
update public.accounts set disabled_at = null where id = pg_temp.id('acct_staff_a1');
select is(pg_temp.read_feed('sam'), null, 'enabled again: the old address stays dead');
select pg_temp.sam_again('sam');
select isnt(pg_temp.read_feed('sam'), null, 'twin: a new address made after that works');
delete from public.accounts where id = pg_temp.id('acct_staff_a1');
select is(pg_temp.read_feed('sam'), null, 'a removed login: null');
insert into public.accounts (id, organization_id, person_id, user_id)
values (pg_temp.id('acct_staff_a1'), pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('u_staff_a1'));
select is(pg_temp.read_feed('sam'), null, 'a new login for the same person does not bring the old address back');
select pg_temp.sam_again('sam');
select isnt(pg_temp.read_feed('sam'), null, 'the person makes a new one');
update public.people set archived_at = now() where id = pg_temp.id('p_staff_a1');
select is(pg_temp.read_feed('sam'), null, 'an archived person: null');
update public.people set archived_at = null where id = pg_temp.id('p_staff_a1');
delete from public.role_assignments where id = pg_temp.id('ra_staff_a1');
select is(pg_temp.read_feed('sam'), null, 'a person with no role left: null');
insert into public.role_assignments (id, organization_id, person_id, role_id, location_id)
values (pg_temp.id('ra_staff_a1'), pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.sys_role('staff'), pg_temp.id('loc_a1'));

insert into public.location_modules (organization_id, location_id, module_key, enabled)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'staff_schedule', false)
on conflict (location_id, module_key) do update set enabled = false;
select is(pg_temp.titles(pg_temp.read_feed('sam')), null, 'staff scheduling switched off at the location: its shifts are left out');
update public.location_modules set enabled = true where location_id = pg_temp.id('loc_a1') and module_key = 'staff_schedule';
select is(pg_temp.titles(pg_temp.read_feed('sam')), 'Past,Soon', 'twin: switched on again');

-- ---------------------------------------------------------------------------
-- Only the person controls it
-- ---------------------------------------------------------------------------
create function pg_temp.hidden_from(u text) returns text language plpgsql as $$
begin
  perform pg_temp.act_as(u);
  return is(pg_temp.cnt('shift_calendar_feeds'), 0::bigint, u || ' does not see Sam''s feed');
end $$;
grant execute on function pg_temp.hidden_from(text) to public;
select pg_temp.hidden_from('u_orgadmin_a');
select pg_temp.hidden_from('u_manager_a1');
select pg_temp.hidden_from('u_staff_a2');
select pg_temp.hidden_from('u_orgadmin_b');
select pg_temp.hidden_from('u_platform');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.err($$select public.turn_off_my_shift_feed(pg_temp.id('org_a'))$$), 'ok', 'an admin''s own turn off changes nothing of Sam''s');
select is(pg_temp.err($$select public.issue_my_shift_feed(pg_temp.id('org_b'))$$), '42501 not allowed', 'nobody makes a feed in another organization');
select is(pg_temp.err($$select public.issue_my_shift_feed(gen_random_uuid())$$), '42501 not allowed', 'the same refusal for an unknown organization');
select pg_temp.act_as('u_platform');
select is(pg_temp.err($$select public.issue_my_shift_feed(pg_temp.id('org_a'))$$), '42501 not allowed', 'a platform admin with no person here has no feed');
select pg_temp.act_as('u_disabled_a');
select is(pg_temp.err($$select public.issue_my_shift_feed(pg_temp.id('org_a'))$$), '42501 not allowed', 'a disabled account cannot turn one on');
select pg_temp.act_as('service_role');
select is(pg_temp.err($$select public.issue_my_shift_feed(pg_temp.id('org_a'))$$), '42501 not signed in', 'the server key has no feed');
select pg_temp.act_as('postgres');
select isnt(pg_temp.read_feed('sam'), null, 'Sam''s feed still works after all of that');

-- ---------------------------------------------------------------------------
-- Replace and turn off
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
insert into tok values ('sam2', public.issue_my_shift_feed(pg_temp.id('org_a')));
select pg_temp.act_as('postgres');
select is(pg_temp.read_feed('sam'), null, 'the old address stops at once');
select isnt(pg_temp.read_feed('sam2'), null, 'the new one works');
select is((select count(*) from public.shift_calendar_feeds where person_id = pg_temp.id('p_staff_a1')), 1::bigint, 'still one row per person');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.err($$select public.turn_off_my_shift_feed(pg_temp.id('org_a'))$$), 'ok', 'Sam turns it off');
select is((select turned_on from public.shift_calendar_feeds), false, 'the row says off');
select pg_temp.act_as('postgres');
select is(pg_temp.read_feed('sam2'), null, 'a turned-off address: null');
select is((select token_hash from public.shift_calendar_feeds where person_id = pg_temp.id('p_staff_a1')), null, 'its hash is forgotten');

-- ---------------------------------------------------------------------------
-- Limits
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
insert into tok values ('sam3', public.issue_my_shift_feed(pg_temp.id('org_a')));
select pg_temp.act_as('anon');
select is((select count(pg_temp.feed('sam3')) from generate_series(1, (select 60))), 60::bigint, '60 reads in a minute are answered');
select is(pg_temp.err($$select pg_temp.feed('sam3')$$), 'PT429 slow down', 'the next one is told to slow down');
select is(pg_temp.err($$select pg_temp.feed('wrong') from generate_series(1, 100)$$), 'ok', 'a wrong token is never counted');
select pg_temp.act_as('postgres');
select is((select count(distinct c.key_hash) from private.rate_limit_counters c where c.bucket = 'shift_feed'), 5::bigint,
  'and wrote no counter: only Sam''s five working addresses have one');
select pg_temp.act_as('u_staff_a2');
select is((select string_agg(r, ',' order by r collate "C") from (select distinct pg_temp.err($$select public.turn_off_my_shift_feed(pg_temp.id('org_a'))$$) as r from generate_series(1, 31)) x),
  'PT429 slow down,ok', 'turning a feed on and off has the profile_edit write limit');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
