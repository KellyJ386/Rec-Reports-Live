-- Slice 7a (20261222000100_retention_and_legal_hold): retention and legal hold, audit log retention included.
-- The gate (docs/plans/phase-7-records.md): a month of fixture data archives then purges; a second run changes
-- nothing; a held record survives; release then purge deletes it; nothing is purged without an archive; floors hold
-- for every role; one summary audit row per batch. Also: the purge bypass cannot be forged, two-admin audit log
-- destruction, archive downloads (restricted accidents, sealed audit rows), legal hold RPCs, RLS allow and deny.
-- Every count is filtered to this file's fixture rows (CI loads the mock seed first).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(144);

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

-- Helpers (this file only).
-- f: the value of a scalar statement as text ('null' for NULL), or 'SQLSTATE message' when it fails.
create function pg_temp.f(p_sql text) returns text language plpgsql as $$
declare r text;
begin
  execute p_sql into r;
  return coalesce(r, 'null');
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.f(text) to public;
create function pg_temp.lk(p_org text, p_kind text, p_key text) returns uuid language sql stable security definer set search_path = '' as $$
  select k.id from public.incident_lookups k where k.organization_id = pg_temp.id(p_org) and k.kind = p_kind and k.key = p_key $$;
-- Owner's-rights reads of what the purge left (the API roles cannot read these).
create function pg_temp.n(p_sql text) returns bigint language plpgsql security definer set search_path = '' as $$
declare r bigint;
begin
  execute p_sql into r;
  return r;
end $$;
grant execute on function pg_temp.lk(text, text, text), pg_temp.n(text) to public;
-- One run of the job, as the server key; the totals land in runs under a name.
create temp table runs (k text primary key, batches integer, archived integer, purged integer, queued integer);
grant all on runs to public;
create function pg_temp.run(p_k text) returns text language plpgsql as $$
begin
  perform pg_temp.act_as('service_role');
  insert into runs select p_k, r.batches, r.archived, r.purged, r.queued from public.worker_run_retention(100000, 50) r;
  perform pg_temp.act_as('postgres');
  return 'ok';
end $$;
grant execute on function pg_temp.run(text) to public;

-- A second organization admin of org A (for the two-admin rule).
insert into auth.users (id, email) values (pg_temp.id('u_orgadmin2_a'), 'orgadmin2-a@test.invalid');
insert into public.people (id, organization_id, first_name, last_name) values (pg_temp.id('p_orgadmin2_a'), pg_temp.id('org_a'), 'Otto', 'OrgAdmin2A');
insert into public.accounts (id, organization_id, person_id, user_id)
values (pg_temp.id('acct_orgadmin2_a'), pg_temp.id('org_a'), pg_temp.id('p_orgadmin2_a'), pg_temp.id('u_orgadmin2_a'));
insert into public.role_assignments (id, organization_id, person_id, role_id, location_id)
values (pg_temp.id('ra_orgadmin2_a'), pg_temp.id('org_a'), pg_temp.id('p_orgadmin2_a'), pg_temp.sys_role('admin'), null);

-- ---------------------------------------------------------------------------
-- A month of old records (March 2020 at A1), written with triggers off so their times stick.
-- ---------------------------------------------------------------------------
set session_replication_role = replica;
insert into public.tasks (id, organization_id, location_id, title, status, priority, completed_at, created_at, updated_at)
select pg_temp.id('rt_task_' || g), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Old task ' || g, 'done', 'normal',
       timestamptz '2020-03-01 12:00+00' + (g - 1) * interval '1 day' + interval '1 hour',
       timestamptz '2020-03-01 12:00+00' + (g - 1) * interval '1 day', timestamptz '2020-03-01 12:00+00' + (g - 1) * interval '1 day'
from generate_series(1, 30) g;
insert into public.task_events (organization_id, location_id, task_id, kind, created_at, updated_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rt_task_' || g), 'created',
       timestamptz '2020-03-01 12:00+00' + (g - 1) * interval '1 day', timestamptz '2020-03-01 12:00+00' + (g - 1) * interval '1 day'
from generate_series(1, 30) g;
-- An open task of the same month (only done and cancelled tasks are purged) and an org B task (no setting there).
insert into public.tasks (id, organization_id, location_id, title, status, priority, created_at, updated_at) values
  (pg_temp.id('rt_task_open'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Old open task', 'open', 'normal', '2020-03-15 12:00+00', '2020-03-15 12:00+00');
insert into public.tasks (id, organization_id, location_id, title, status, priority, completed_at, created_at, updated_at) values
  (pg_temp.id('rt_task_b'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), 'Old task B', 'done', 'normal', '2020-03-15 13:00+00', '2020-03-15 12:00+00', '2020-03-15 12:00+00');
insert into public.headcounts (organization_id, location_id, space_id, counted_at, count, over_capacity, entered_by_person_id,
                               client_submission_id, created_at, updated_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), timestamptz '2020-03-01 12:00+00' + (g - 1) * interval '1 day',
       10 + g, false, pg_temp.id('p_staff_a1'), gen_random_uuid(),
       timestamptz '2020-03-01 12:00+00' + (g - 1) * interval '1 day', timestamptz '2020-03-01 12:00+00' + (g - 1) * interval '1 day'
from generate_series(1, 30) g;
insert into public.incidents (id, organization_id, location_id, kind, space_id, occurred_at, reported_by_person_id, incident_type_id,
                              severity_id, summary, client_submission_id, status, created_at, updated_at)
select pg_temp.id('rt_inc_' || g), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incident', pg_temp.id('space_a1'),
       timestamptz '2015-06-01 12:00+00' + g * interval '1 day', pg_temp.id('p_staff_a1'),
       pg_temp.lk('org_a', 'incident_type', 'other'), pg_temp.lk('org_a', 'severity', 'low'), 'Old incident ' || g, gen_random_uuid(),
       'submitted', timestamptz '2015-06-01 12:00+00' + g * interval '1 day', timestamptz '2015-06-01 12:00+00' + g * interval '1 day'
from generate_series(1, 2) g;
insert into public.incident_history (organization_id, location_id, incident_id, kind, body, created_at, updated_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rt_inc_' || g), 'note', 'First note ' || g, '2015-06-05 12:00+00', '2015-06-05 12:00+00'
from generate_series(1, 2) g;
insert into public.incidents (id, organization_id, location_id, kind, space_id, occurred_at, reported_by_person_id, summary,
                              client_submission_id, status, created_at, updated_at)
values (pg_temp.id('rt_acc'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'accident', pg_temp.id('space_a1'), '2015-06-10 12:00+00',
        pg_temp.id('p_staff_a1'), 'Old accident', gen_random_uuid(), 'submitted', '2015-06-10 12:00+00', '2015-06-10 12:00+00');
insert into public.incident_sensitive_details (organization_id, location_id, incident_id, injured_name, injured_age, is_minor,
                                               body_parts, injury_types, treatment_level, description, created_at, updated_at)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rt_acc'), 'Injured Old', 40, false, '{knee_left}', '{bruise}',
        'first_aid', 'Bruised knee long ago', '2015-06-10 12:00+00', '2015-06-10 12:00+00');
insert into public.bookings (id, organization_id, location_id, space_id, title, kind, start_at, end_at, status, contact_name, contact_note,
                             created_by_person_id, client_submission_id, created_at, updated_at)
select pg_temp.id('rt_bk_' || g), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Old rental ' || g, 'rental',
       timestamptz '2020-03-02 14:00+00' + g * interval '1 day', timestamptz '2020-03-02 15:00+00' + g * interval '1 day', 'confirmed',
       'Pat Contact Secret', 'Call before noon secret', pg_temp.id('p_staff_a1'), gen_random_uuid(), '2020-03-01 12:00+00', '2020-03-01 12:00+00'
from generate_series(1, 2) g;
-- A done work order and the problem report it came from (they point at each other).
insert into public.maintenance_requests (id, organization_id, location_id, space_id, summary, urgency, status, work_order_id,
                                         reported_by_person_id, client_submission_id, triaged_at, created_at, updated_at)
values (pg_temp.id('rt_req'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Old leak', 'normal', 'accepted',
        pg_temp.id('rt_wo'), pg_temp.id('p_staff_a1'), gen_random_uuid(), '2020-03-04 13:00+00', '2020-03-04 12:00+00', '2020-03-04 12:00+00');
insert into public.work_orders (id, organization_id, location_id, space_id, source, source_request_id, title, priority, status,
                                completed_at, created_at, updated_at)
values (pg_temp.id('rt_wo'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'request', pg_temp.id('rt_req'),
        'Fix old leak', 'normal', 'done', '2020-03-06 12:00+00', '2020-03-05 12:00+00', '2020-03-05 12:00+00');
-- Old audit rows of org A (2015): three module rows, one about a private message (sealed), one about an accident
-- (restricted), and one inside a held date range.
insert into public.audit_log (occurred_at, organization_id, actor_role, action, table_schema, table_name, row_id, new_row) values
  ('2015-01-10 12:00+00', pg_temp.id('org_a'), 'postgres', 'insert', 'public', 'spaces', 'rt-old-1', '{"name":"Old space 1"}'),
  ('2015-01-11 12:00+00', pg_temp.id('org_a'), 'postgres', 'insert', 'public', 'spaces', 'rt-old-2', '{"name":"Old space 2"}'),
  ('2015-01-12 12:00+00', pg_temp.id('org_a'), 'postgres', 'insert', 'public', 'spaces', 'rt-old-3', '{"name":"Old space 3"}'),
  ('2015-01-13 12:00+00', pg_temp.id('org_a'), 'postgres', 'insert', 'public', 'messages', 'rt-old-msg', '{"body":"[redacted]"}'),
  ('2015-01-14 12:00+00', pg_temp.id('org_a'), 'postgres', 'insert', 'public', 'incidents', 'rt-old-acc', '{"kind":"accident"}'),
  ('2015-01-20 12:00+00', pg_temp.id('org_a'), 'postgres', 'insert', 'public', 'spaces', 'rt-old-held', '{"name":"Held space"}');
set session_replication_role = origin;

-- ===========================================================================
-- Settings: organization admins only; the floor holds for every role
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.f(format('select public.set_retention_setting(%L, null, %L, %s, true)', pg_temp.id('org_a'), v.t, v.d)),
               '^[0-9a-f-]{36}$', 'org admin A sets ' || v.t || ' to ' || v.d || ' days with auto purge')
from (values ('tasks', 365), ('headcounts', 365), ('incidents', 2555), ('accidents', 2555), ('bookings', 365), ('work_orders', 365)) v (t, d);
select matches(pg_temp.f(format('select public.set_retention_setting(%L, null, %L, 0, false)', pg_temp.id('org_a'), 'daily_log')),
               '^[0-9a-f-]{36}$', 'keep forever (0) is allowed');
select is(pg_temp.f(format('select public.set_retention_setting(%L, null, %L, 100, true)', pg_temp.id('org_a'), 'incidents')),
          '23514 keep incidents for at least 2555 days', 'below the floor: refused (incidents keep 7 years)');
select is(pg_temp.f(format('select public.set_retention_setting(%L, null, %L, 10, true)', pg_temp.id('org_a'), 'tasks')),
          '23514 keep tasks for at least 30 days', 'below the floor: refused (tasks keep 30 days)');
select is(pg_temp.f(format('select public.set_retention_setting(%L, null, %L, 365, true)', pg_temp.id('org_a'), 'notifications')),
          '23514 this record type has a fixed keep period', 'a fixed window takes no setting');
select is(pg_temp.f(format('select public.set_retention_setting(%L, %L, %L, 3000, false)', pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'audit_log')),
          '23514 this record type is set for the whole organization', 'the audit log is set for the organization only');
select is(pg_temp.f(format('select public.set_retention_setting(%L, null, %L, 365, true)', pg_temp.id('org_a'), 'nope')),
          '22023 unknown record type', 'an unknown record type is refused');
select is(pg_temp.f(format('select public.set_retention_setting(%L, null, %L, 365, true)', pg_temp.id('org_b'), 'tasks')),
          '42501 not allowed', 'org admin A cannot set org B');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.f(format('select public.set_retention_setting(%L, null, %L, 365, true)', pg_temp.id('org_a'), 'tasks')),
          '42501 not allowed', 'org admin A at aal1 cannot set anything');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f(format('select public.set_retention_setting(%L, %L, %L, 365, true)', pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks')),
          '42501 not allowed', 'a location admin is not an organization admin');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.set_retention_setting(%L, null, %L, 365, true)', pg_temp.id('org_a'), 'tasks')),
          '42501 not allowed', 'staff cannot set anything');
select is(pg_temp.try($q$insert into public.retention_settings (organization_id, record_type, keep_days) values (pg_temp.id('org_a'), 'tasks', 0)$q$),
          '42501', 'authenticated cannot write retention_settings directly');
select pg_temp.act_as('service_role');
select is(pg_temp.try($q$insert into public.retention_settings (organization_id, record_type, keep_days) values (pg_temp.id('org_a'), 'incidents', 100)$q$),
          '42501', 'service_role cannot write retention_settings');
select pg_temp.act_as('postgres');
select throws_ok($q$insert into public.retention_settings (organization_id, location_id, record_type, keep_days) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incidents', 100)$q$,
                 '23514', 'keep incidents for at least 2555 days', 'the owner is held to the floor too (trigger)');
select throws_ok($q$update public.retention_settings set keep_days = 29 where organization_id = pg_temp.id('org_a') and record_type = 'tasks'$q$,
                 '23514', 'keep tasks for at least 30 days', 'an update below the floor is refused for the owner');
select throws_ok($q$insert into public.retention_settings (organization_id, record_type, keep_days) values (pg_temp.id('org_a'), 'outbox_events', 30)$q$,
                 '23514', 'this record type has a fixed keep period', 'the owner cannot give a fixed window a setting');

-- Reads: org admins only (RLS), and the overview RPC.
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('retention_settings', format('organization_id = %L', pg_temp.id('org_a'))), 7::bigint, 'org admin A reads org A settings');
select is(pg_temp.f(format($q$select keep_days || '/' || auto_purge from public.retention_overview(%L) where record_type = 'tasks'$q$, pg_temp.id('org_a'))),
          '365/true', 'the overview shows the setting');
select is(pg_temp.f(format($q$select keep_days || '/' || auto_purge from public.retention_overview(%L) where record_type = 'checklist_runs'$q$, pg_temp.id('org_a'))),
          '730/false', 'and the default where nothing is set (auto purge off)');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('retention_settings', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint, 'org admin B reads no org A settings');
select is(pg_temp.f(format('select count(*) from public.retention_overview(%L)', pg_temp.id('org_a'))), '42501 not allowed', 'nor its overview');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.cnt('retention_settings', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint, 'location admin A1 reads no settings');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('retention_settings', 'true'), 0::bigint, 'a manager reads no settings');

-- ===========================================================================
-- Legal holds: place (and refusals), RLS
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
create temp table holds (k text primary key, v uuid);
grant all on holds to public;
insert into holds select 'task5', public.place_legal_hold(pg_temp.id('org_a'), null, 'tasks', pg_temp.id('rt_task_5')::text, null, null, 'Lawsuit about task five');
insert into holds select 'inc2', public.place_legal_hold(pg_temp.id('org_a'), null, 'incidents', pg_temp.id('rt_inc_2')::text, null, null, 'Claim about incident two');
insert into holds select 'hc', public.place_legal_hold(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'headcounts', null, '2020-03-10', '2020-03-12', 'Audit of three days');
insert into holds select 'audit', public.place_legal_hold(pg_temp.id('org_a'), null, null, null, '2015-01-20', '2015-01-20', 'Keep that day of everything');
select is((select count(*) from holds where v is not null), 4::bigint, 'org admin A places two record holds and two date-range holds');
select pg_temp.act_as('postgres');
select results_eq($$select location_id, covers_from, covers_until from public.legal_holds where id = (select v from holds where k = 'hc')$$,
                  $$values (pg_temp.id('loc_a1'), timestamptz '2020-03-10 04:00+00', timestamptz '2020-03-13 04:00+00')$$,
                  'a range covers whole days in the location''s time zone (A1: New York, daylight time)');
select is((select location_id from public.legal_holds where id = (select v from holds where k = 'task5')), pg_temp.id('loc_a1'),
          'a record hold takes the record''s location');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select public.place_legal_hold(%L, null, %L, %L, null, null, %L)', pg_temp.id('org_a'), 'tasks', gen_random_uuid(), 'No such task')),
          'P0002 record not found', 'an unknown record: record not found');
select is(pg_temp.f(format('select public.place_legal_hold(%L, null, %L, %L, null, null, %L)', pg_temp.id('org_a'), 'tasks', pg_temp.id('rt_task_b'), 'Org B task')),
          'P0002 record not found', 'a record of another organization: the same answer');
select is(pg_temp.f(format('select public.place_legal_hold(%L, null, %L, %L, null, null, %L)', pg_temp.id('org_a'), 'accidents', pg_temp.id('rt_inc_1'), 'Wrong kind')),
          'P0002 record not found', 'an incident is not found as an accident');
select is(pg_temp.f(format('select public.place_legal_hold(%L, null, %L, %L, null, null, %L)', pg_temp.id('org_a'), 'tasks', pg_temp.id('rt_task_6'), 'no')),
          '22023 a reason of 3 to 1000 characters is required', 'a reason is required');
select is(pg_temp.f(format('select public.place_legal_hold(%L, null, null, null, %L, null, %L)', pg_temp.id('org_a'), '2020-01-01', 'Half a range')),
          '22023 choose a first and a last day', 'a range needs both days');
select is(pg_temp.f(format('select public.place_legal_hold(%L, null, %L, %L, null, null, %L)', pg_temp.id('org_a'), 'audit_log', '00000000-0000-0000-0000-000000000000', 'One audit row')),
          '22023 a record hold needs a record type and a record, and no dates', 'audit log rows are held by date range only');
select pg_temp.act_as('u_manager_a1');
-- A manager with view on tasks but no audit_log admin: refused.
select is(pg_temp.f(format('select public.place_legal_hold(%L, null, %L, %L, null, null, %L)', pg_temp.id('org_a'), 'tasks', pg_temp.id('rt_task_6'), 'Manager hold')),
          '42501 not allowed', 'a manager cannot place a hold');
select pg_temp.act_as('u_locadmin_a1');
select matches(pg_temp.f(format('select public.place_legal_hold(%L, %L, null, null, %L, %L, %L)', pg_temp.id('org_a'), pg_temp.id('loc_a1'), '2030-01-01', '2030-01-31', 'Location A1 hold')),
               '^[0-9a-f-]{36}$', 'location admin A1 places a range hold at A1');
select is(pg_temp.f(format('select public.place_legal_hold(%L, %L, null, null, %L, %L, %L)', pg_temp.id('org_a'), pg_temp.id('loc_a2'), '2030-01-01', '2030-01-31', 'Location A2 hold')),
          '42501 not allowed', 'but not at A2');
select is(pg_temp.f(format('select public.place_legal_hold(%L, null, null, null, %L, %L, %L)', pg_temp.id('org_a'), '2030-01-01', '2030-01-31', 'Org-wide hold')),
          '42501 not allowed', 'nor for the whole organization');
select is(pg_temp.cnt('legal_holds', 'true'), 4::bigint, 'location admin A1 reads the holds at A1 only (not the organization-wide ones)');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('legal_holds', format('organization_id = %L', pg_temp.id('org_a'))), 5::bigint, 'org admin A reads every org A hold');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('legal_holds', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint, 'org admin B reads no org A hold');
select is(pg_temp.f(format('select public.release_legal_hold(%L, %L)', (select v from holds where k = 'task5'), 'Not mine')),
          '42501 not allowed', 'nor releases one');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('legal_holds', 'true'), 0::bigint, 'staff read no hold');
select is(pg_temp.try($q$update public.legal_holds set released_at = now()$q$), '42501', 'authenticated cannot write legal_holds directly');
select pg_temp.act_as('postgres');

-- A held record cannot be deleted outside a purge, and a held report's photos cannot be removed.
select throws_ok(format('delete from public.tasks where id = %L', pg_temp.id('rt_task_5')), '55006', 'this record is under a legal hold',
                 'a held record cannot be deleted (even by the owner)');
insert into public.incident_photos (id, organization_id, location_id, incident_id, incident_kind, storage_path, uploaded_by_person_id,
                                    client_submission_id, status, byte_size, ready_at)
values (pg_temp.id('rt_photo'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rt_inc_2'), 'incident',
        pg_temp.id('org_a')::text || '/' || pg_temp.id('rt_inc_2')::text || '/' || pg_temp.id('rt_photo')::text || '.jpg',
        pg_temp.id('p_staff_a1'), gen_random_uuid(), 'ready', 1000, now());
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select public.remove_incident_photo(%L)', pg_temp.id('rt_photo'))), '55006 this report is under a legal hold',
          'a photo of a held report cannot be removed');
select pg_temp.act_as('postgres');
delete from public.incident_photos where id = pg_temp.id('rt_photo');

-- ===========================================================================
-- The purge bypass cannot be forged
-- ===========================================================================
select set_config('rr.retention_purge', gen_random_uuid()::text, true);
select throws_ok($q$delete from public.audit_log where row_id = 'rt-old-1'$q$, '42501', 'audit_log is append-only (DELETE blocked)',
                 'the owner with a made-up token still cannot delete audit rows');
insert into private.retention_purge_tokens (txid, token) values (1, '11111111-1111-1111-1111-111111111111');
select set_config('rr.retention_purge', '11111111-1111-1111-1111-111111111111', true);
select throws_ok($q$delete from public.audit_log where row_id = 'rt-old-1'$q$, '42501', 'audit_log is append-only (DELETE blocked)',
                 'nor with the token of another transaction');
select is(private.retention_purge_active(), false, 'a token of another transaction is not a purge');
delete from private.retention_purge_tokens where txid = 1;
select pg_temp.act_as('u_orgadmin_a');
select set_config('rr.retention_purge', gen_random_uuid()::text, true);
select is(pg_temp.try($q$delete from public.audit_log$q$), '42501', 'a signed-in admin who sets the flag still cannot delete audit rows');
select is(pg_temp.try($q$select private.retention_purge_active()$q$), '42501', 'nor call the purge check');
select is(pg_temp.try($q$select private.retention_begin_purge()$q$), '42501', 'nor start a purge');
select is(pg_temp.try($q$insert into private.retention_purge_tokens (txid, token) values (1, gen_random_uuid())$q$), '42501', 'nor write a token');
select pg_temp.act_as('service_role');
select is(pg_temp.try($q$select private.run_retention()$q$), '42501', 'service_role cannot call the purge itself (only worker_run_retention)');
select is(pg_temp.try($q$delete from public.audit_log$q$), '42501', 'service_role cannot delete audit rows');
select pg_temp.act_as_service('u_orgadmin_a');
select is(pg_temp.try($q$select * from public.worker_run_retention()$q$), '42501', 'worker_run_retention refuses a caller carrying a user JWT');
select pg_temp.act_as('postgres');
select set_config('rr.retention_purge', '', true);
-- A delete outside a purge still writes its audit row (zz_audit is only quiet inside a purge).
delete from public.tasks where id = pg_temp.id('rt_task_open');
select is((select count(*) from public.audit_log where table_name = 'tasks' and row_id = pg_temp.id('rt_task_open')::text and action = 'delete'),
          1::bigint, 'an ordinary delete is still audited row by row');

-- ===========================================================================
-- Run 1: a month of records archives, then purges
-- ===========================================================================
select is(pg_temp.run('r1'), 'ok', 'run 1 of the retention job (server key)');
select is(private.retention_purge_active(), false, 'no purge token is left behind');
select is(current_setting('rr.retention_purge', true), '', 'the flag is cleared after each batch');

-- Tasks: 30 done tasks of March 2020; task 5 held.
select is(pg_temp.n(format('select count(*) from public.tasks where organization_id = %L and title like %L', pg_temp.id('org_a'), 'Old task %')),
          1::bigint, 'tasks: 29 of the 30 old done tasks are gone, the held one is left');
select is(pg_temp.n(format('select count(*) from public.tasks where id = %L', pg_temp.id('rt_task_5'))), 1::bigint, 'the held task survives');
select is(pg_temp.n(format('select count(*) from public.task_events where organization_id = %L and task_id in (select id from public.tasks where title like %L) ',
                           pg_temp.id('org_a'), 'Old task %')), 1::bigint, 'children go with their parent (only the held task''s event is left)');
select is(pg_temp.n(format('select count(*) from public.tasks where id = %L', pg_temp.id('rt_task_b'))), 1::bigint, 'org B (no setting) is untouched');
select results_eq(format($q$select row_count, access, month, covers_from, covers_until from private.retention_archives
                    where organization_id = %L and record_type = 'tasks'$q$, pg_temp.id('org_a')),
                  $$values (30, 'module'::text, date '2020-03-01', timestamptz '2020-03-01 12:00+00', timestamptz '2020-03-30 12:00+00')$$,
                  'one archive of the month: 30 rows (the held one included), March 2020');
select is(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'tasks'
                     and sha256 = encode(sha256(convert_to(csv, 'UTF8')), 'hex') and byte_size = octet_length(csv)$q$, pg_temp.id('org_a'))),
          1::bigint, 'its sha256 and size match the CSV');
select is(pg_temp.n(format($q$select count(*) from private.retention_archives a, generate_series(1, 30) g
                     where a.organization_id = %L and a.record_type = 'tasks' and position(pg_temp.id('rt_task_' || g)::text in a.csv) > 0$q$, pg_temp.id('org_a'))),
          30::bigint, 'every purged task is in the archive: nothing was purged without an archive');
select ok(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'tasks'
                     and csv like '%%' || %L || '","%%","2020-03-05%%","yes"%%'$q$, pg_temp.id('org_a'), pg_temp.id('rt_task_5'))) = 1,
          'the archive marks the held task held');
select ok(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'tasks'
                     and csv like 'record_type,id,location_id,recorded_at,held,record,related' || chr(13) || chr(10) || '%%'
                     and csv like '%%""events"": [%%'$q$, pg_temp.id('org_a'))) = 1,
          'the CSV has its header and each task''s events');
-- One summary audit row per batch, and no row per deleted record.
select results_eq(format($q$select (new_row ->> 'archived')::int, (new_row ->> 'purged')::int, row_id is null, location_id
                    from public.audit_log where organization_id = %L and table_name = 'tasks' and new_row ->> 'retention' = 'purge'$q$, pg_temp.id('org_a')),
                  $$values (30, 29, true, pg_temp.id('loc_a1'))$$, 'tasks: one summary audit row for the batch (30 archived, 29 purged)');
select is((select count(*) from public.audit_log where organization_id = pg_temp.id('org_a') and action = 'delete' and row_id is not null
             and table_name in ('tasks', 'task_events', 'headcounts', 'incidents', 'incident_history', 'incident_sensitive_details',
                                'bookings', 'work_orders', 'maintenance_requests')
             and row_id <> pg_temp.id('rt_task_open')::text and coalesce(old_row ->> 'task_id', '') <> pg_temp.id('rt_task_open')::text),
          0::bigint, 'no per-record delete audit row was written by the purge (children included)');

-- Headcounts: three held days survive.
select is(pg_temp.n(format('select count(*) from public.headcounts where organization_id = %L and counted_at < %L', pg_temp.id('org_a'), '2021-01-01')),
          3::bigint, 'headcounts: the three days under the range hold survive, 27 are gone');
select is(pg_temp.n(format($q$select row_count from private.retention_archives where organization_id = %L and record_type = 'headcounts'$q$, pg_temp.id('org_a'))),
          30::bigint, 'and all 30 are archived');
-- Incidents: one purged, one held. Accidents: purged into a restricted archive with the injury details.
select is(pg_temp.n(format('select count(*) from public.incidents where id in (%L, %L)', pg_temp.id('rt_inc_1'), pg_temp.id('rt_inc_2'))),
          1::bigint, 'incidents: the held one survives, the other is purged');
select is(pg_temp.n(format('select count(*) from public.incidents where id = %L', pg_temp.id('rt_acc'))), 0::bigint, 'the old accident is purged');
select is(pg_temp.n(format('select count(*) from public.incident_sensitive_details where incident_id = %L', pg_temp.id('rt_acc'))), 0::bigint,
          'with its injury details');
select results_eq(format($q$select access, row_count, csv like '%%injury_details%%' and csv like '%%Bruised knee long ago%%'
                    from private.retention_archives where organization_id = %L and record_type = 'accidents'$q$, pg_temp.id('org_a')),
                  $$values ('restricted'::text, 1, true)$$, 'the accidents archive is restricted and holds the injury details');
select is(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'incidents'
                     and csv not like '%%injury_details%%'$q$, pg_temp.id('org_a'))), 1::bigint, 'the incidents archive has no injury details');
select is((select count(*) from public.audit_log where organization_id = pg_temp.id('org_a') and new_row ->> 'retention' = 'purge'
             and new_row ->> 'record_type' = 'accidents' and table_name = 'incidents' and new_row ->> 'kind' = 'accident'),
          1::bigint, 'the accidents summary row is marked as an accident (only accidents admins read it)');
-- Bookings: purged; contacts are never archived.
select is(pg_temp.n(format('select count(*) from public.bookings where id in (%L, %L)', pg_temp.id('rt_bk_1'), pg_temp.id('rt_bk_2'))), 0::bigint,
          'bookings: both old bookings are purged');
select is(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'bookings'
                     and row_count = 2 and csv not like '%%Pat Contact Secret%%' and csv not like '%%Call before noon%%'$q$, pg_temp.id('org_a'))),
          1::bigint, 'and the archive has no contact name or note');
-- A work order and its problem report go together.
select is(pg_temp.n(format('select count(*) from public.work_orders where id = %L', pg_temp.id('rt_wo')))
          + pg_temp.n(format('select count(*) from public.maintenance_requests where id = %L', pg_temp.id('rt_req'))), 0::bigint,
          'work orders: the done work order and the problem report it came from are purged together');
select is(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'work_orders'
                     and csv like '%%problem_reports%%Old leak%%'$q$, pg_temp.id('org_a'))), 1::bigint, 'with the report in the work order''s archive');

-- The audit log: archived, a destruction proposed, nothing deleted yet.
select is((select count(*) from public.audit_destructions where organization_id = pg_temp.id('org_a') and status = 'pending'), 1::bigint,
          'audit log: one destruction is waiting for approval');
select is((select row_count from public.audit_destructions where organization_id = pg_temp.id('org_a')), 5,
          'covering the 5 expired rows that are not held');
select is((select count(*) from public.audit_log where organization_id = pg_temp.id('org_a') and row_id like 'rt-old-%'), 6::bigint,
          'and nothing is deleted before two admins approve');
select results_eq(format($q$select access, row_count from private.retention_archives where organization_id = %L and record_type = 'audit_log' order by access$q$, pg_temp.id('org_a')),
                  $$values ('module'::text, 3), ('restricted'::text, 1), ('sealed'::text, 1)$$,
                  'the audit rows are archived in three classes: module, restricted (accident) and sealed (private message)');

-- ===========================================================================
-- Run 2 changes nothing
-- ===========================================================================
create temp table before2 as
  select (select count(*) from private.retention_archives) as archives, (select count(*) from public.audit_log) as audit,
         (select count(*) from public.tasks) + (select count(*) from public.headcounts) + (select count(*) from public.incidents) as records;
select is(pg_temp.run('r2'), 'ok', 'run 2 right after');
select results_eq($$select archived, purged, queued from runs where k = 'r2'$$, $$values (0, 0, 0)$$, 'run 2 archives, purges and proposes nothing');
select results_eq($$select (select count(*) from private.retention_archives), (select count(*) from public.audit_log),
                          (select count(*) from public.tasks) + (select count(*) from public.headcounts) + (select count(*) from public.incidents)$$,
                  $$select archives, audit, records from before2$$, 'no archive, no audit row and no record changed');

-- ===========================================================================
-- Release, then purge
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select public.release_legal_hold(%L, %L)', (select v from holds where k = 'task5'), 'Case settled')), '',
          'org admin A releases the task hold with a reason');
select is(pg_temp.f(format('select public.release_legal_hold(%L, %L)', (select v from holds where k = 'task5'), 'Again')),
          '22023 this hold was released already', 'a hold is released once');
select is(pg_temp.f(format('select public.release_legal_hold(%L, %L)', (select v from holds where k = 'inc2'), 'x')),
          '22023 a reason of 3 to 1000 characters is required', 'a release needs a reason');
select pg_temp.act_as('postgres');
-- While held, a note was added to incident 2 (it changed after it was archived).
insert into public.incident_history (organization_id, location_id, incident_id, kind, body)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rt_inc_2'), 'note', 'Note added while held');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select public.release_legal_hold(%L, %L)', (select v from holds where k = 'inc2'), 'Claim closed')), '', 'and the incident hold');
select pg_temp.act_as('postgres');
select is(pg_temp.run('r3'), 'ok', 'run 3 after the releases');
select is(pg_temp.n(format('select count(*) from public.tasks where id = %L', pg_temp.id('rt_task_5'))), 0::bigint, 'the released task is purged');
select is(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'tasks'$q$, pg_temp.id('org_a'))),
          1::bigint, 'without a second archive (it is in the first one, unchanged)');
select is(pg_temp.n(format('select count(*) from public.incidents where id = %L', pg_temp.id('rt_inc_2'))), 0::bigint, 'the released incident is purged');
select is(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'incidents'
                     and csv like '%%Note added while held%%'$q$, pg_temp.id('org_a'))), 1::bigint,
          'it changed while held, so it was archived again first (nothing is purged without its archive)');
select is(pg_temp.n(format('select count(*) from private.retention_kept_rows where organization_id = %L and record_type in (%L, %L)',
                           pg_temp.id('org_a'), 'tasks', 'incidents')), 0::bigint, 'the kept-rows ledger forgets purged rows');
select results_eq(format($q$select (new_row ->> 'archived')::int, (new_row ->> 'purged')::int from public.audit_log
                    where organization_id = %L and table_name = 'tasks' and new_row ->> 'retention' = 'purge' order by id$q$, pg_temp.id('org_a')),
                  $$values (30, 29), (0, 1)$$, 'one summary row per batch: the release batch archived nothing and purged one');

-- ===========================================================================
-- Archives: list and download
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select count(*) from public.list_retention_archives(%L)', pg_temp.id('org_a'))), '9',
          'org admin A lists 9 archives (tasks, headcounts, 2 incidents, accidents, bookings, work orders, 2 audit; never the sealed one)');
select is(pg_temp.f(format($q$select count(*) from public.list_retention_archives(%L) where access = 'sealed'$q$, pg_temp.id('org_a'))), '0',
          'a sealed archive is never listed');
create temp table dl (k text primary key, file_name text, csv text, sha256 text);
grant all on dl to public;
insert into dl select 'tasks', d.* from public.download_retention_archive(
  (select a.id from public.list_retention_archives(pg_temp.id('org_a'), 'tasks') a)) d;
select ok((select file_name ~ '^tasks-2020-03-[0-9a-f]{8}\.csv$' and sha256 = encode(sha256(convert_to(csv, 'UTF8')), 'hex') from dl where k = 'tasks'),
          'org admin A downloads the tasks archive (file name and sha256 check out)');
insert into dl select 'accidents', d.* from public.download_retention_archive(
  (select a.id from public.list_retention_archives(pg_temp.id('org_a'), 'accidents') a)) d;
select ok((select csv like '%injury_details%' from dl where k = 'accidents'), 'an accidents admin downloads the restricted accidents archive');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log where action = 'view' and table_schema = 'private' and table_name = 'retention_archives'
             and organization_id = pg_temp.id('org_a') and actor_person_id = pg_temp.id('p_orgadmin_a')), 2::bigint,
          'each download writes one audit view row');
select is((select count(*) from public.audit_log where action = 'view' and table_name = 'retention_archives'
             and (new_row::text like '%Bruised%' or new_row::text like '%Old task%')), 0::bigint, 'with no value in it');
create temp table arch as select a.id, a.record_type, a.access from private.retention_archives a where a.organization_id = pg_temp.id('org_a');
grant select on arch to public;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f(format('select csv from public.download_retention_archive(%L)', (select id from arch where record_type = 'accidents'))),
          '42501 not allowed', 'a manager (accidents edit) cannot download the accidents archive');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select csv from public.download_retention_archive(%L)', (select id from arch where record_type = 'tasks'))),
          '42501 not allowed', 'staff cannot download an archive');
select is(pg_temp.f(format('select count(*) from public.list_retention_archives(%L)', pg_temp.id('org_a'))), '42501 not allowed', 'nor list them');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.f(format('select csv from public.download_retention_archive(%L)', (select id from arch where record_type = 'tasks'))),
          '42501 not allowed', 'org admin B cannot download an org A archive');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select csv from public.download_retention_archive(%L)', (select id from arch where record_type = 'audit_log' and access = 'sealed'))),
          '42501 not allowed', 'nobody downloads a sealed archive, an organization admin included');
select is(pg_temp.f(format('select csv from public.download_retention_archive(%L)', gen_random_uuid())), '42501 not allowed', 'an unknown archive: the same answer');
select pg_temp.act_as('u_platform');
select is(pg_temp.f(format('select csv from public.download_retention_archive(%L)', (select id from arch where record_type = 'audit_log' and access = 'sealed'))),
          '42501 not allowed', 'nor a platform admin');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- Audit log destruction: two different organization admins
-- ===========================================================================
create temp table dest as select id from public.audit_destructions where organization_id = pg_temp.id('org_a') and status = 'pending';
grant select on dest to public;
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', (select id from dest))), '42501 not allowed', 'staff cannot approve');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', (select id from dest))), '42501 not allowed', 'a location admin cannot approve');
select is(pg_temp.cnt('audit_destructions', 'true'), 0::bigint, 'nor read the destructions');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', (select id from dest))), '42501 not allowed', 'org admin B cannot approve');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', (select id from dest))), '42501 not allowed', 'org admin A at aal1 cannot approve');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('audit_destructions', format('organization_id = %L', pg_temp.id('org_a'))), 1::bigint, 'org admin A reads the destruction');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', (select id from dest))), 'approved', 'org admin A approves first');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', (select id from dest))), '22023 a second admin must approve',
          'the same admin cannot approve twice');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log where organization_id = pg_temp.id('org_a') and row_id like 'rt-old-%'), 6::bigint,
          'one approval deletes nothing');
-- Since 20261222000700 the second approval opens 24 hours after the first, and the second admin's account and
-- grant must be older than the proposal: move the proposal, the first approval and org admin 2's rows into the past.
set session_replication_role = replica;
update public.audit_destructions set requested_at = now() - interval '3 days', first_approved_at = now() - interval '25 hours'
where id = (select id from dest);
update public.people set created_at = now() - interval '30 days' where id = pg_temp.id('p_orgadmin2_a');
update public.accounts set created_at = now() - interval '30 days' where id = pg_temp.id('acct_orgadmin2_a');
update public.role_assignments set created_at = now() - interval '30 days', updated_at = now() - interval '30 days'
where id = pg_temp.id('ra_orgadmin2_a');
update public.role_default_permissions set created_at = now() - interval '30 days', updated_at = now() - interval '30 days'
where role_id = pg_temp.sys_role('admin') and module_key = 'audit_log';
set session_replication_role = origin;
select pg_temp.act_as('u_orgadmin2_a');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', (select id from dest))), 'destroyed', 'a second org admin approves: destroyed');
select is(pg_temp.f(format('select public.cancel_audit_destruction(%L)', (select id from dest))), '22023 this destruction is no longer pending',
          'a destroyed one cannot be cancelled');
select pg_temp.act_as('postgres');
select is((select string_agg(row_id, ',' order by row_id) from public.audit_log where organization_id = pg_temp.id('org_a') and row_id like 'rt-old-%'),
          'rt-old-held', 'the 5 rows are destroyed; the held one is left');
select results_eq(format($q$select status, destroyed_count, first_approved_by_person_id, second_approved_by_person_id from public.audit_destructions where id = %L$q$, (select id from dest)),
                  $$values ('destroyed'::text, 5, pg_temp.id('p_orgadmin_a'), pg_temp.id('p_orgadmin2_a'))$$, 'the destruction records both approvers and the count');
select is((select count(*) from public.audit_log where organization_id = pg_temp.id('org_a') and table_name = 'audit_log'
             and new_row ->> 'retention' = 'purge' and (new_row ->> 'purged')::int = 5), 1::bigint, 'one summary audit row for the destruction');

-- Cancel: a new expired row is proposed, cancelled, and not proposed again for 30 days.
set session_replication_role = replica;
insert into public.audit_log (occurred_at, organization_id, actor_role, action, table_schema, table_name, row_id, new_row)
values ('2014-05-01 12:00+00', pg_temp.id('org_a'), 'postgres', 'insert', 'public', 'spaces', 'rt-old-4', '{"name":"Old space 4"}');
set session_replication_role = origin;
select is(pg_temp.run('r4'), 'ok', 'run 4');
select is((select queued from runs where k = 'r4'), 1, 'the new expired row is proposed');
delete from dest;
insert into dest select id from public.audit_destructions where organization_id = pg_temp.id('org_a') and status = 'pending';
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.f(format('select public.cancel_audit_destruction(%L)', (select id from dest))), '42501 not allowed', 'a location admin cannot cancel');
select pg_temp.act_as('u_orgadmin2_a');
select is(pg_temp.f(format('select public.cancel_audit_destruction(%L)', (select id from dest))), '', 'an organization admin cancels');
select is(pg_temp.f(format('select public.approve_audit_destruction(%L)', (select id from dest))), '22023 this destruction is no longer pending',
          'a cancelled one cannot be approved');
select pg_temp.act_as('postgres');
select is(pg_temp.run('r5'), 'ok', 'run 5');
select is((select queued from runs where k = 'r5'), 0, 'nothing is proposed again for 30 days after a cancel');
select is((select count(*) from public.audit_log where organization_id = pg_temp.id('org_a') and row_id = 'rt-old-4'), 1::bigint, 'and the row is still there');

-- Direct writes stay closed.
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try($q$update public.audit_destructions set status = 'cancelled'$q$), '42501', 'authenticated cannot write audit_destructions directly');
select is(pg_temp.try($q$select count(*) from private.retention_archives$q$), '42501', 'authenticated cannot read the archives table');
select pg_temp.act_as('service_role');
select is(pg_temp.try($q$select count(*) from private.retention_archives$q$), '42501', 'nor can service_role');
select is(pg_temp.try($q$select count(*) from public.legal_holds$q$), '42501', 'service_role has no privilege on legal_holds');
select pg_temp.act_as('anon');
select is(pg_temp.try($q$select count(*) from public.retention_settings$q$), '42501', 'anon has no privilege on retention_settings');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
