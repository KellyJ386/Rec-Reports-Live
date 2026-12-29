-- Tenant isolation, generated per tenant table (every public table with
-- organization_id, plus organizations): a user of org A reads nothing of org B and
-- cannot insert, update or delete its rows, and org B's admin likewise against A.
-- The tables come from the catalog, so a table added later is covered automatically
-- (and fails the non-vacuity check until the fixture gives it rows in both orgs).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(48 + 30 * (select count(*)::int from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p') and (c.relname = 'organizations'
    or exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'organization_id' and not a.attisdropped)))
  + (select count(*)::int from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')));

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

-- BEGIN PHASE 2 ROWS: byte-identical in every file that uses it (020, 050).
-- Phase 2 rows: one row in each of the 15 Phase 2 tables, in both organizations, written
-- with the owner's rights because the API roles cannot write most of them (and they are what the
-- generated tests below are about). Org A: staff A1 sends a message to manager A1 and owns the
-- notification, push subscription and preference. Org B: staff B1 sends to staff B2 (a person with no
-- login), so org admin B is neither sender nor recipient.
insert into public.people (id, organization_id, first_name, last_name) values
  (pg_temp.id('p_staff_b2'), pg_temp.id('org_b'), 'Bao', 'StaffB2');
insert into public.outbox_events (id, organization_id, location_id, type, entity_table, entity_id, correlation_id, payload)
select pg_temp.id('ev_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'task.created', 'tasks', pg_temp.id('task_' || v.k),
       pg_temp.id('ev_' || v.k), jsonb_build_object('task_id', pg_temp.id('task_' || v.k))
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.outbox_event_handlers (event_id, handler, organization_id)
select pg_temp.id('ev_' || v.k), 'tasks', pg_temp.id(v.org) from (values ('a', 'org_a'), ('b', 'org_b')) v (k, org);
insert into public.task_templates (id, organization_id, location_id, title)
select pg_temp.id('tpl_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'Template ' || v.k
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.workflow_rules (id, organization_id, location_id, name, event_type, task_template_id)
select pg_temp.id('rule_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'Rule ' || v.k, 'booking.confirmed', pg_temp.id('tpl_' || v.k)
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.tasks (id, organization_id, location_id, title, assigned_person_id)
select pg_temp.id('task_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'Task ' || v.k, pg_temp.id(v.person)
from (values ('a', 'org_a', 'loc_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'p_staff_b1')) v (k, org, loc, person);
insert into public.task_events (organization_id, location_id, task_id, kind)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('task_' || v.k), 'created'
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.notices (id, organization_id, location_id, title, body)
select pg_temp.id('notice_' || v.k), pg_temp.id(v.org), null, 'Notice ' || v.k, 'Body ' || v.k
from (values ('a', 'org_a'), ('b', 'org_b')) v (k, org);
insert into public.notice_audiences (id, organization_id, notice_id)
select pg_temp.id('aud_' || v.k), pg_temp.id(v.org), pg_temp.id('notice_' || v.k) from (values ('a', 'org_a'), ('b', 'org_b')) v (k, org);
insert into public.acknowledgments (organization_id, notice_id, person_id)
select pg_temp.id(v.org), pg_temp.id('notice_' || v.k), pg_temp.id(v.person)
from (values ('a', 'org_a', 'p_staff_a1'), ('b', 'org_b', 'p_staff_b1')) v (k, org, person);
insert into public.messages (id, organization_id, sender_person_id, body)
select pg_temp.id('msg_' || v.k), pg_temp.id(v.org), pg_temp.id(v.sender), 'Private body ' || v.k
from (values ('a', 'org_a', 'p_staff_a1'), ('b', 'org_b', 'p_staff_b1')) v (k, org, sender);
insert into public.message_recipients (organization_id, message_id, person_id)
select pg_temp.id(v.org), pg_temp.id('msg_' || v.k), pg_temp.id(v.rcpt)
from (values ('a', 'org_a', 'p_manager_a1'), ('b', 'org_b', 'p_staff_b2')) v (k, org, rcpt);
insert into public.notifications (id, organization_id, person_id, kind, title, source_event_id)
select pg_temp.id('notif_' || v.k), pg_temp.id(v.org), pg_temp.id(v.person), 'task.created', 'Notification ' || v.k, pg_temp.id('ev_' || v.k)
from (values ('a', 'org_a', 'p_staff_a1'), ('b', 'org_b', 'p_staff_b1')) v (k, org, person);
insert into public.notification_deliveries (organization_id, notification_id, person_id, channel, status, sent_at)
select pg_temp.id(v.org), pg_temp.id('notif_' || v.k), pg_temp.id(v.person), 'in_app', 'sent', now()
from (values ('a', 'org_a', 'p_staff_a1'), ('b', 'org_b', 'p_staff_b1')) v (k, org, person);
insert into public.push_subscriptions (organization_id, person_id, endpoint, p256dh, auth_secret)
select pg_temp.id(v.org), pg_temp.id(v.person), 'https://fcm.googleapis.com/fcm/send/' || v.k, 'BPfixturefixturefixturefixture' || v.k, 'fixtureauth' || v.k
from (values ('a', 'org_a', 'p_staff_a1'), ('b', 'org_b', 'p_staff_b1')) v (k, org, person);
insert into public.notification_preferences (organization_id, person_id, channel, enabled)
select pg_temp.id(v.org), pg_temp.id(v.person), 'email', false from (values ('org_a', 'p_staff_a1'), ('org_b', 'p_staff_b1')) v (org, person);

-- END PHASE 2 ROWS

-- BEGIN PHASE 3 ROWS: byte-identical in every file that uses it (020, 050, 090, 100, 230).
-- Phase 3 rows: one row in each of the 12 staffing tables, in both organizations, written with the
-- owner's rights (the API roles cannot write these tables; every write is an RPC). Far-future fixed week
-- (Monday 2030-01-07). Org A at A1: staff A1 holds a published shift and asked to drop it, and asked for the
-- open shift; org B at B1: the same for staff B1.
insert into public.qualifications (id, organization_id, name)
select pg_temp.id('q_' || v.k), pg_temp.id(v.org), 'Qualification ' || v.k from (values ('a', 'org_a'), ('b', 'org_b')) v (k, org);
insert into public.positions (id, organization_id, location_id, name)
select pg_temp.id('pos_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'Position ' || v.k
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.position_qualifications (organization_id, position_id, qualification_id)
select pg_temp.id(v.org), pg_temp.id('pos_' || v.k), pg_temp.id('q_' || v.k) from (values ('a', 'org_a'), ('b', 'org_b')) v (k, org);
insert into public.person_qualifications (organization_id, person_id, qualification_id, valid_from, expires_on)
select pg_temp.id(v.org), pg_temp.id(v.person), pg_temp.id('q_' || v.k), date '2029-01-01', date '2031-01-01'
from (values ('a', 'org_a', 'p_staff_a1'), ('b', 'org_b', 'p_staff_b1')) v (k, org, person);
insert into public.schedules (id, organization_id, location_id, week_start, status, published_at)
select pg_temp.id('sched_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), date '2030-01-07', 'published', now()
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.shifts (id, organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id)
select pg_temp.id('shift_' || v.k || v.n), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('sched_' || v.k), pg_temp.id('pos_' || v.k),
       v.s::timestamptz, v.e::timestamptz, case when v.n = '1' then pg_temp.id(v.person) end
from (values ('a', '1', 'org_a', 'loc_a1', 'p_staff_a1', '2030-01-08 09:00-05', '2030-01-08 17:00-05'),
             ('a', '2', 'org_a', 'loc_a1', 'p_staff_a1', '2030-01-09 09:00-05', '2030-01-09 17:00-05'),
             ('b', '1', 'org_b', 'loc_b1', 'p_staff_b1', '2030-01-08 09:00-07', '2030-01-08 17:00-07'),
             ('b', '2', 'org_b', 'loc_b1', 'p_staff_b1', '2030-01-09 09:00-07', '2030-01-09 17:00-07')) v (k, n, org, loc, person, s, e);
insert into public.shift_templates (id, organization_id, location_id, name)
select pg_temp.id('stpl_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'Week ' || v.k
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.shift_template_items (organization_id, location_id, template_id, position_id, day_offset, start_time, duration_minutes)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('stpl_' || v.k), pg_temp.id('pos_' || v.k), 0, time '09:00', 480
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.availability (organization_id, person_id, day_of_week, start_time, end_time, kind)
select pg_temp.id(v.org), pg_temp.id(v.person), 1, time '09:00', time '17:00', 'available'
from (values ('org_a', 'p_staff_a1'), ('org_b', 'p_staff_b1')) v (org, person);
insert into public.time_off_requests (organization_id, person_id, starts_on, ends_on, reason)
select pg_temp.id(v.org), pg_temp.id(v.person), date '2030-02-01', date '2030-02-02', 'Reason ' || v.person
from (values ('org_a', 'p_staff_a1'), ('org_b', 'p_staff_b1')) v (org, person);
insert into public.shift_swaps (organization_id, location_id, kind, shift_id, from_person_id)
select pg_temp.id(v.org), pg_temp.id(v.loc), 'drop', pg_temp.id('shift_' || v.k || '1'), pg_temp.id(v.person)
from (values ('a', 'org_a', 'loc_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'p_staff_b1')) v (k, org, loc, person);
insert into public.shift_claims (organization_id, location_id, shift_id, person_id)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('shift_' || v.k || '2'), pg_temp.id(v.person)
from (values ('a', 'org_a', 'loc_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'p_staff_b1')) v (k, org, loc, person);

-- END PHASE 3 ROWS

-- BEGIN PHASE 4A ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Phase 4a rows: one row in each of the 5 module-switch, form and checklist tables, in both organizations, written
-- with the owner's rights (the API roles cannot write these tables). The switch row says "on", so it changes no access.
-- Org A at A1: a published checklist form, a daily assignment and one open run in a far-future week; org B at B1 the same.
insert into public.location_modules (organization_id, location_id, module_key, enabled)
select pg_temp.id(v.org), pg_temp.id(v.loc), 'daily_log', true from (values ('org_a', 'loc_a1'), ('org_b', 'loc_b1')) v (org, loc);
insert into public.form_templates (id, organization_id, location_id, kind, name)
select pg_temp.id('ft_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'checklist', 'Checklist ' || v.k
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at)
select pg_temp.id('fv_' || v.k), pg_temp.id(v.org), pg_temp.id('ft_' || v.k), 1,
       '[{"key":"deck_clear","label":"Deck clear","type":"pass_fail","fail_creates_task":true}]'::jsonb, 'published', now()
from (values ('a', 'org_a'), ('b', 'org_b')) v (k, org);
insert into public.checklist_assignments (id, organization_id, location_id, template_id, days_of_week, due_time, window_minutes)
select pg_temp.id('ca_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('ft_' || v.k), '{1,2,3,4,5,6,7}', time '09:00', 60
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.checklist_runs (id, organization_id, location_id, assignment_id, template_version_id, due_at, opens_at)
select pg_temp.id('cr_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('ca_' || v.k), pg_temp.id('fv_' || v.k),
       v.due::timestamptz, v.due::timestamptz - interval '60 minutes'
from (values ('a', 'org_a', 'loc_a1', '2030-01-08 09:00-05'), ('b', 'org_b', 'loc_b1', '2030-01-08 09:00-07')) v (k, org, loc, due);
-- END PHASE 4A ROWS

-- BEGIN PHASE 4B ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Phase 4b rows: one accident report in each organization (A1 by staff A1, B1 by staff B1), with one witness, its
-- injury details and one history row, written with the owner's rights (the API roles cannot write these tables).
-- incident_lookups already has rows: every organization gets the default choices when it is created.
insert into public.incidents (id, organization_id, location_id, kind, space_id, occurred_at, reported_by_person_id, summary,
                              client_submission_id, status, status_changed_at)
select pg_temp.id('inc_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'accident', pg_temp.id(v.sp), now() - interval '1 hour',
       pg_temp.id(v.person), 'Slipped on the deck ' || v.k, pg_temp.id('csid_' || v.k), 'in_review', now()
from (values ('a', 'org_a', 'loc_a1', 'space_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'space_b1', 'p_staff_b1')) v (k, org, loc, sp, person);
insert into public.incident_parties (organization_id, location_id, incident_id, position, role, name)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('inc_' || v.k), 1, 'witness', 'Witness ' || v.k
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.incident_sensitive_details (organization_id, location_id, incident_id, injured_name, injured_age, is_minor,
                                               body_parts, injury_types, treatment_level, description)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('inc_' || v.k), 'Injured ' || v.k, 40, false,
       '{knee_left}', '{bruise}', 'first_aid', 'Bruised knee ' || v.k
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.incident_history (organization_id, location_id, incident_id, kind, from_status, to_status)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('inc_' || v.k), 'review', 'submitted', 'in_review'
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
-- Run the deferred "an accident has its injury details" check now (it passes), so no trigger event stays pending
-- (a pending one would make a later TRUNCATE fail with 55006 before the guard triggers could answer).
set constraints public.incidents_accident_details immediate;
set constraints public.incidents_accident_details deferred;
-- END PHASE 4B ROWS

-- BEGIN PHASE 4C ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Phase 4c rows: in each organization (A1 by staff A1, B1 by staff B1) one handoff entry in the daily log, one read of it
-- by the organization admin, one counting point and one headcount, written with the owner's rights (the API roles cannot
-- write these tables). daily_log_categories already has rows: every organization gets the default categories.
insert into public.daily_log_entries (id, organization_id, location_id, business_date, space_id, author_person_id, category_id,
                                      body, is_handoff, client_submission_id)
select pg_temp.id('dle_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), current_date, pg_temp.id(v.sp), pg_temp.id(v.person),
       (select c.id from public.daily_log_categories c where c.organization_id = pg_temp.id(v.org) and c.key = 'general'),
       'Handoff note ' || v.k, true, pg_temp.id('dle_csid_' || v.k)
from (values ('a', 'org_a', 'loc_a1', 'space_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'space_b1', 'p_staff_b1')) v (k, org, loc, sp, person);
insert into public.daily_log_reads (organization_id, location_id, entry_id, person_id)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('dle_' || v.k), pg_temp.id(v.person)
from (values ('a', 'org_a', 'loc_a1', 'p_orgadmin_a'), ('b', 'org_b', 'loc_b1', 'p_orgadmin_b')) v (k, org, loc, person);
insert into public.headcount_points (id, organization_id, location_id, space_id, label)
select pg_temp.id('hcp_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.sp), 'Deck ' || v.k
from (values ('a', 'org_a', 'loc_a1', 'space_a1'), ('b', 'org_b', 'loc_b1', 'space_b1')) v (k, org, loc, sp);
insert into public.headcounts (organization_id, location_id, space_id, point_id, counted_at, count, entered_by_person_id,
                               client_submission_id)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.sp), pg_temp.id('hcp_' || v.k), now(), 12, pg_temp.id(v.person),
       pg_temp.id('hc_csid_' || v.k)
from (values ('a', 'org_a', 'loc_a1', 'space_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'space_b1', 'p_staff_b1')) v (k, org, loc, sp, person);
-- END PHASE 4C ROWS

-- BEGIN PHASE 5A ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Phase 5a rows: in each organization (A1, B1) a weekly series with one booking of the pool and its hold, a task template with
-- a booking task template for practices, a coverage rule for the Phase 3 position and one coverage alert, written with the
-- owner's rights (the API roles cannot write these tables). Far-future fixed week (Tuesday 2030-01-08).
insert into public.booking_series (id, organization_id, location_id, space_id, title, kind, days_of_week, start_time,
                                   duration_minutes, starts_on, ends_on, booking_count, created_by_person_id, client_submission_id)
select pg_temp.id('bser_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.sp), 'Swim team ' || v.k, 'practice', '{2}',
       time '10:00', 60, date '2030-01-08', date '2030-01-08', 1, pg_temp.id(v.person), pg_temp.id('bser_csid_' || v.k)
from (values ('a', 'org_a', 'loc_a1', 'space_a1', 'p_orgadmin_a'), ('b', 'org_b', 'loc_b1', 'space_b1', 'p_orgadmin_b')) v (k, org, loc, sp, person);
insert into public.bookings (id, organization_id, location_id, space_id, series_id, title, kind, start_at, end_at,
                             contact_name, created_by_person_id)
select pg_temp.id('bk_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.sp), pg_temp.id('bser_' || v.k), 'Swim team ' || v.k,
       'practice', v.s::timestamptz, v.s::timestamptz + interval '1 hour', 'Coach ' || v.k, pg_temp.id(v.person)
from (values ('a', 'org_a', 'loc_a1', 'space_a1', 'p_orgadmin_a', '2030-01-08 10:00-05'),
             ('b', 'org_b', 'loc_b1', 'space_b1', 'p_orgadmin_b', '2030-01-08 10:00-07')) v (k, org, loc, sp, person, s);
insert into public.booking_space_holds (organization_id, location_id, booking_id, space_id, held_range)
select b.organization_id, b.location_id, b.id, b.space_id, tstzrange(b.start_at, b.end_at, '[)')
from public.bookings b where b.id in (pg_temp.id('bk_a'), pg_temp.id('bk_b'));
insert into public.task_templates (id, organization_id, location_id, title)
select pg_temp.id('btt_tt_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'Set up lanes ' || v.k
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.booking_task_templates (id, organization_id, location_id, booking_kind, task_template_id, anchor, offset_minutes)
select pg_temp.id('btt_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'practice', pg_temp.id('btt_tt_' || v.k), 'before_start', 30
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.coverage_rules (id, organization_id, location_id, space_id, position_id, min_staff)
select pg_temp.id('cov_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.sp), pg_temp.id('pos_' || v.k), 2
from (values ('a', 'org_a', 'loc_a1', 'space_a1'), ('b', 'org_b', 'loc_b1', 'space_b1')) v (k, org, loc, sp);
insert into public.booking_coverage_alerts (organization_id, location_id, booking_id, position_id, booking_start_at, required,
                                            scheduled, event_id)
select b.organization_id, b.location_id, b.id, pg_temp.id('pos_' || v.k), b.start_at, 2, 1, pg_temp.id('bca_ev_' || v.k)
from (values ('a'), ('b')) v (k) join public.bookings b on b.id = pg_temp.id('bk_' || v.k);
-- END PHASE 5A ROWS

-- BEGIN PHASE 5B ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Phase 5b rows: in each organization (A1, B1) one asset in the pool (category 'hvac'), one new request about it by staff, a
-- manual work order for it assigned to staff with its 'created' history row, and a monthly preventive plan, written with the
-- owner's rights (the API roles cannot write these tables). asset_categories already has rows: every organization gets the
-- default categories.
insert into public.assets (id, organization_id, location_id, space_id, category_id, name, tag)
select pg_temp.id('ast_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.sp),
       (select c.id from public.asset_categories c where c.organization_id = pg_temp.id(v.org) and c.key = 'hvac'),
       'Pool heater ' || v.k, 'PH-' || v.k
from (values ('a', 'org_a', 'loc_a1', 'space_a1'), ('b', 'org_b', 'loc_b1', 'space_b1')) v (k, org, loc, sp);
insert into public.maintenance_requests (id, organization_id, location_id, space_id, asset_id, summary, urgency,
                                         reported_by_person_id, client_submission_id)
select pg_temp.id('mreq_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.sp), pg_temp.id('ast_' || v.k),
       'Heater is noisy ' || v.k, 'normal', pg_temp.id(v.person), pg_temp.id('mreq_csid_' || v.k)
from (values ('a', 'org_a', 'loc_a1', 'space_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'space_b1', 'p_staff_b1')) v (k, org, loc, sp, person);
insert into public.work_orders (id, organization_id, location_id, asset_id, space_id, source, title, priority,
                                assigned_person_id)
select pg_temp.id('wo_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('ast_' || v.k), pg_temp.id(v.sp), 'manual',
       'Service the heater ' || v.k, 'normal', pg_temp.id(v.person)
from (values ('a', 'org_a', 'loc_a1', 'space_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'space_b1', 'p_staff_b1')) v (k, org, loc, sp, person);
insert into public.work_order_updates (organization_id, location_id, work_order_id, kind, to_status)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('wo_' || v.k), 'created', 'open'
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.maintenance_plans (id, organization_id, location_id, asset_id, title, interval_count, interval_unit,
                                      next_due_on)
select pg_temp.id('mplan_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('ast_' || v.k), 'Check the heater ' || v.k,
       1, 'month', date '2030-01-08'
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
-- END PHASE 5B ROWS

-- BEGIN PHASE 5C ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Phase 5c rows: in each organization (A1, B1) one closed app punch by staff for their Phase 3 published shift, one fix of it
-- by the organization admin, and the sweep's no-show memory row for that shift, written with the owner's rights (the API roles
-- cannot write these tables). Far-future fixed week (Tuesday 2030-01-08).
insert into public.time_punches (id, organization_id, location_id, person_id, shift_id, clock_in_at, clock_out_at, break_minutes,
                                 source, client_submission_id)
select pg_temp.id('tp_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.person), pg_temp.id('shift_' || v.k || '1'),
       v.s::timestamptz, v.e::timestamptz, 30, 'app', pg_temp.id('tp_csid_' || v.k)
from (values ('a', 'org_a', 'loc_a1', 'p_staff_a1', '2030-01-08 09:10-05', '2030-01-08 17:00-05'),
             ('b', 'org_b', 'loc_b1', 'p_staff_b1', '2030-01-08 09:10-07', '2030-01-08 17:00-07')) v (k, org, loc, person, s, e);
insert into public.time_punch_edits (organization_id, location_id, punch_id, old_clock_in_at, old_clock_out_at, old_break_minutes,
                                     new_clock_in_at, new_clock_out_at, new_break_minutes, reason, edited_by_person_id)
select p.organization_id, p.location_id, p.id, p.clock_in_at - interval '5 minutes', p.clock_out_at, 30, p.clock_in_at, p.clock_out_at, 30,
       'Clocked in late on the kiosk ' || v.k, pg_temp.id(v.admin)
from (values ('a', 'p_orgadmin_a'), ('b', 'p_orgadmin_b')) v (k, admin) join public.time_punches p on p.id = pg_temp.id('tp_' || v.k);
insert into public.time_clock_no_shows (organization_id, location_id, shift_id, person_id, shift_starts_at)
select s.organization_id, s.location_id, s.id, s.assigned_person_id, s.starts_at
from (values ('a'), ('b')) v (k) join public.shifts s on s.id = pg_temp.id('shift_' || v.k || '1');
-- END PHASE 5C ROWS

-- BEGIN PHASE 4D ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Slice 4d rows: in each organization (A1, B1) one finished photo of the Phase 4b accident and one of the Phase 5b work order,
-- both added by staff, written with the owner's rights (the API roles cannot write these tables). No Storage file.
insert into public.incident_photos (id, organization_id, location_id, incident_id, incident_kind, storage_path,
                                    uploaded_by_person_id, client_submission_id, status, byte_size, ready_at)
select pg_temp.id('iph_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('inc_' || v.k), 'accident',
       pg_temp.id(v.org)::text || '/' || pg_temp.id('inc_' || v.k)::text || '/' || pg_temp.id('iph_' || v.k)::text || '.jpg',
       pg_temp.id(v.person), pg_temp.id('iph_csid_' || v.k), 'ready', 1000, now()
from (values ('a', 'org_a', 'loc_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'p_staff_b1')) v (k, org, loc, person);
insert into public.work_order_photos (id, organization_id, location_id, work_order_id, storage_path,
                                      uploaded_by_person_id, client_submission_id, status, byte_size, ready_at)
select pg_temp.id('wph_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('wo_' || v.k),
       pg_temp.id(v.org)::text || '/' || pg_temp.id('wo_' || v.k)::text || '/' || pg_temp.id('wph_' || v.k)::text || '.jpg',
       pg_temp.id(v.person), pg_temp.id('wph_csid_' || v.k), 'ready', 1000, now()
from (values ('a', 'org_a', 'loc_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'p_staff_b1')) v (k, org, loc, person);
-- END PHASE 4D ROWS
-- BEGIN SCHEDULE IMPORT ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Lane 10 rows: in each organization (A1, B1) its own space "Rink" (so native bookings of the other spaces stay
-- free), one calendar feed source into it with one place rule, one kind rule and one finished run, written with
-- the owner's rights (the API roles cannot write these tables). No secret.
insert into public.spaces (id, organization_id, location_id, space_kind_id, name)
select pg_temp.id(v.sp), pg_temp.id(v.org), pg_temp.id(v.loc), k.id, v.nm
from (values ('space_imp_a', 'org_a', 'loc_a1', 'A1 Rink'), ('space_imp_b', 'org_b', 'loc_b1', 'B1 Rink')) v (sp, org, loc, nm)
join public.space_kinds k on k.organization_id = pg_temp.id(v.org) and k.key = 'pool';
insert into public.schedule_import_sources (id, organization_id, location_id, name, provider, default_space_id,
                                            created_by_person_id)
select pg_temp.id('isrc_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'League feed', 'ical_feed',
       pg_temp.id('space_imp_' || v.k), pg_temp.id(v.person)
from (values ('a', 'org_a', 'loc_a1', 'p_orgadmin_a'), ('b', 'org_b', 'loc_b1', 'p_orgadmin_b')) v (k, org, loc, person);
insert into public.schedule_import_place_rules (id, organization_id, location_id, source_id, match_type, pattern, space_id)
select pg_temp.id('iplr_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('isrc_' || v.k), 'contains', 'Rink',
       pg_temp.id('space_imp_' || v.k)
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.schedule_import_kind_rules (id, organization_id, location_id, source_id, match_type, pattern, kind)
select pg_temp.id('iknr_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('isrc_' || v.k), 'prefix', 'Game', 'game'
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.schedule_import_runs (id, organization_id, location_id, source_id, trigger, status, finished_at)
select pg_temp.id('irun_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('isrc_' || v.k), 'cron', 'ok', now()
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
-- END SCHEDULE IMPORT ROWS

-- BEGIN BILLING ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Billing rows: in each organization (A1, B1) settings, a customer, a rate card, an active season contract, the Phase 5a series
-- and booking on that contract with their charge, an issued contract invoice for January 2030 with the booking's line, one
-- partial payment, and one contract job run, written with the owner's rights (the API roles cannot write these tables).
insert into public.billing_settings (organization_id, invoice_prefix, payment_terms_days, tax_rate_bp)
select pg_temp.id(v.org), 'INV', 30, 0 from (values ('org_a'), ('org_b')) v (org);
insert into public.customers (id, organization_id, name, contact_name, email)
select pg_temp.id('cust_' || v.k), pg_temp.id(v.org), 'Swim Club ' || v.k, 'Coach ' || v.k, 'club-' || v.k || '@test.invalid'
from (values ('a', 'org_a'), ('b', 'org_b')) v (k, org);
insert into public.rate_cards (id, organization_id, location_id, name, hourly_cents)
select pg_temp.id('rc_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'Standard ' || v.k, 10000
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.season_contracts (id, organization_id, location_id, customer_id, name, starts_on, ends_on, hourly_cents, bill_day,
                                     status, activated_at, last_invoiced_month)
select pg_temp.id('con_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('cust_' || v.k), 'Winter season ' || v.k,
       date '2030-01-01', date '2030-03-31', 8000, 1, 'active', now(), date '2030-01-01'
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.booking_series_customers (organization_id, location_id, series_id, customer_id, contract_id)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('bser_' || v.k), pg_temp.id('cust_' || v.k), pg_temp.id('con_' || v.k)
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.booking_charges (organization_id, location_id, booking_id, customer_id, contract_id, amount_cents, price_source,
                                    priced_at)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('bk_' || v.k), pg_temp.id('cust_' || v.k), pg_temp.id('con_' || v.k), 8000,
       'contract', now()
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.invoices (id, organization_id, location_id, customer_id, contract_id, period_month, subtotal_cents, total_cents,
                             balance_cents)
select pg_temp.id('inv_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('cust_' || v.k), pg_temp.id('con_' || v.k),
       date '2030-01-01', 8000, 8000, 8000
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.invoice_lines (organization_id, location_id, invoice_id, line_type, booking_id, description, quantity_milli,
                                  unit_cents, amount_cents, sort_order)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('inv_' || v.k), 'booking', pg_temp.id('bk_' || v.k), 'Swim team ' || v.k,
       1000, 8000, 8000, 10
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
update public.invoices set status = 'issued', number = 'INV-2030-0001', issued_on = date '2030-01-01', due_on = date '2030-01-31'
where id in (pg_temp.id('inv_a'), pg_temp.id('inv_b'));
insert into public.payments (id, organization_id, location_id, invoice_id, amount_cents, paid_on, method, client_payment_key)
select pg_temp.id('pay_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('inv_' || v.k), 3000, date '2030-01-15', 'check',
       pg_temp.id('pay_key_' || v.k)
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
update public.invoices set amount_paid_cents = 3000, balance_cents = 5000, status = 'partially_paid'
where id in (pg_temp.id('inv_a'), pg_temp.id('inv_b'));
insert into public.billing_job_runs (organization_id, location_id, run_on, status, contracts_seen, drafted_count, finished_at)
select pg_temp.id(v.org), pg_temp.id(v.loc), date '2030-01-01', 'succeeded', 1, 1, now()
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
-- Run the deferred totals check now (it passes), so no trigger event stays pending (a later TRUNCATE would fail with 55006).
set constraints public.billing_totals_match immediate;
set constraints public.billing_totals_match deferred;
-- END BILLING ROWS

-- BEGIN SLICE 5E ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Slice 5e rows: in each organization (A1, B1) the pay period settings, the location's clock settings (location check off,
-- with a map point), one kiosk made by the organization admin, staff's confirmed timesheet for a far-future period with its
-- 'confirmed' history row, and staff's kiosk PIN, written with the owner's rights (the API roles cannot write these tables).
insert into public.time_clock_settings (organization_id, pay_period_kind, pay_period_anchor, week_starts_on, weekly_overtime_minutes)
select pg_temp.id(v.org), 'biweekly', date '2026-01-04', 0, 2400
from (values ('org_a'), ('org_b')) v (org);
insert into public.time_clock_location_settings (location_id, organization_id, geo_mode, latitude, longitude, radius_m, phone_clock_in)
select pg_temp.id(v.loc), pg_temp.id(v.org), 'off', v.lat, v.lng, 150, true
from (values ('org_a', 'loc_a1', 44.000000, -93.000000), ('org_b', 'loc_b1', 40.000000, -105.000000)) v (org, loc, lat, lng);
insert into public.time_clock_kiosks (id, organization_id, location_id, name, token_hash, created_by_person_id)
select pg_temp.id('kiosk_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'Front desk ' || v.k,
       sha256(convert_to('kiosk-token-' || v.k, 'UTF8')), pg_temp.id(v.admin)
from (values ('a', 'org_a', 'loc_a1', 'p_orgadmin_a'), ('b', 'org_b', 'loc_b1', 'p_orgadmin_b')) v (k, org, loc, admin);
insert into public.timesheets (id, organization_id, location_id, person_id, period_start, period_end, status, confirmed_at)
select pg_temp.id('ts_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.person), date '2031-01-05', date '2031-01-18',
       'confirmed', now()
from (values ('a', 'org_a', 'loc_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'p_staff_b1')) v (k, org, loc, person);
insert into public.timesheet_events (organization_id, location_id, timesheet_id, kind, actor_person_id)
select t.organization_id, t.location_id, t.id, 'confirmed', t.person_id
from (values ('a'), ('b')) v (k) join public.timesheets t on t.id = pg_temp.id('ts_' || v.k);
insert into public.time_clock_pins (organization_id, person_id, pin_hash)
select pg_temp.id(v.org), pg_temp.id(v.person), '$2a$08$y0eGoXZqeeiqQjOYlw1gLO2muRWTfHriaO92WwcnAezztr5Dwl/zW'
from (values ('org_a', 'p_staff_a1'), ('org_b', 'p_staff_b1')) v (org, person);
-- END SLICE 5E ROWS

-- BEGIN PHASE 7A ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Slice 7a rows: in each organization one retention setting (tasks), one date-range legal hold on days long past (it holds
-- nothing the other files use) and one pending audit log destruction, written with the owner's rights (the API roles cannot
-- write these tables), and one archive of each organization's tasks.
insert into public.retention_settings (organization_id, record_type, keep_days, auto_purge)
select pg_temp.id(v.org), 'tasks', 365, false from (values ('org_a'), ('org_b')) v (org);
insert into public.legal_holds (organization_id, scope, from_date, until_date, covers_from, covers_until, reason, placed_by_person_id)
select pg_temp.id(v.org), 'range', date '2001-01-01', date '2001-01-02', timestamptz '2001-01-01 00:00+00', timestamptz '2001-01-03 00:00+00',
       'Fixture hold ' || v.k, pg_temp.id(v.admin)
from (values ('a', 'org_a', 'p_orgadmin_a'), ('b', 'org_b', 'p_orgadmin_b')) v (k, org, admin);
insert into public.audit_destructions (organization_id, covers_from, covers_until, row_count, archive_ids)
select pg_temp.id(v.org), timestamptz '2001-01-01 00:00+00', timestamptz '2001-01-31 00:00+00', 1, '{}'::uuid[]
from (values ('org_a'), ('org_b')) v (org);
insert into private.retention_archives (organization_id, record_type, access, month, covers_from, covers_until, row_count, byte_size,
                                        sha256, csv)
select pg_temp.id(v.org), 'tasks', 'module', date '2001-01-01', timestamptz '2001-01-01 00:00+00', timestamptz '2001-01-02 00:00+00', 1,
       octet_length(c.csv), encode(sha256(convert_to(c.csv, 'UTF8')), 'hex'), c.csv
from (values ('org_a'), ('org_b')) v (org), (select private.retention_csv_header() || E'\r\n' as csv) c;
-- END PHASE 7A ROWS
-- BEGIN PHASE 7C ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Slice 7c rows: in each organization one document of its first location (A1, B1) for everyone, with one finished
-- version added by the organization admin, written with the owner's rights (the API roles cannot write these tables).
-- No Storage file. The document categories are seeded for every organization.
insert into public.documents (id, organization_id, location_id, category_id, title, audience, expires_on, current_version_no,
                              created_by_person_id, client_submission_id)
select pg_temp.id('doc_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), c.id, 'Pool safety plan ' || v.k, 'everyone',
       date '2030-01-31', 1, pg_temp.id(v.admin), pg_temp.id('doc_csid_' || v.k)
from (values ('a', 'org_a', 'loc_a1', 'p_orgadmin_a'), ('b', 'org_b', 'loc_b1', 'p_orgadmin_b')) v (k, org, loc, admin)
join public.document_categories c on c.organization_id = pg_temp.id(v.org) and c.key = 'safety';
insert into public.document_versions (id, organization_id, document_id, version_no, storage_path, file_name, mime_type,
                                      byte_size, status, uploaded_by_person_id, client_submission_id, ready_at)
select pg_temp.id('docv_' || v.k), pg_temp.id(v.org), pg_temp.id('doc_' || v.k), 1,
       pg_temp.id(v.org)::text || '/' || pg_temp.id('doc_' || v.k)::text || '/' || pg_temp.id('docv_' || v.k)::text || '.pdf',
       'safety-plan.pdf', 'application/pdf', 1000, 'ready', pg_temp.id(v.admin), pg_temp.id('docv_csid_' || v.k), now()
from (values ('a', 'org_a', 'p_orgadmin_a'), ('b', 'org_b', 'p_orgadmin_b')) v (k, org, admin);
-- END PHASE 7C ROWS
-- BEGIN SLICE 7E ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Slice 7e rows: in each organization (A1, B1) one report email setting (staff turned on for the weekly email) and one run of
-- a far-future week, written with the owner's rights (the API roles cannot write these tables).
insert into public.period_report_recipients (organization_id, location_id, person_id, period, enabled)
select pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.person), 'week', true
from (values ('org_a', 'loc_a1', 'p_staff_a1'), ('org_b', 'loc_b1', 'p_staff_b1')) v (org, loc, person);
insert into public.period_report_runs (id, organization_id, location_id, period, start_date, end_date)
select pg_temp.id('prr_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'week', date '2030-01-07', date '2030-01-13'
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
-- END SLICE 7E ROWS

-- BEGIN PHASE 8 ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Phase 8 rows: in each organization (A1, B1) one public schedule link, turned on, with the SHA-256 of a fixed test token,
-- written with the owner's rights (the API roles cannot write this table).
insert into public.facility_public_links (id, organization_id, location_id, kind, turned_on, token_hash, issued_at)
select pg_temp.id('fpl_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'schedule', true,
       sha256(convert_to('test-token-' || v.k, 'UTF8')), now()
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
-- END PHASE 8 ROWS

-- BEGIN PHASE 8 REQUESTS ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Phase 8 rows: in each organization (A1, B1) one waiting booking request by staff for the pool (with a contact) and one
-- waitlist entry by staff for the time of the Phase 5a booking, written with the owner's rights (the API roles cannot write
-- these tables). Far-future fixed week (Monday 2030-01-14 for the request, the Phase 5a Tuesday for the waitlist).
insert into public.booking_requests (id, organization_id, location_id, space_id, title, kind, start_at, end_at, contact_name,
                                     contact_note, requested_by_person_id, client_submission_id)
select pg_temp.id('breq_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.sp), 'Lane request ' || v.k, 'rental',
       v.s::timestamptz, v.s::timestamptz + interval '1 hour', 'Renter ' || v.k, 'Call first', pg_temp.id(v.person),
       pg_temp.id('breq_csid_' || v.k)
from (values ('a', 'org_a', 'loc_a1', 'space_a1', 'p_staff_a1', '2030-01-14 10:00-05'),
             ('b', 'org_b', 'loc_b1', 'space_b1', 'p_staff_b1', '2030-01-14 10:00-07')) v (k, org, loc, sp, person, s);
insert into public.booking_waitlist_entries (id, organization_id, location_id, space_id, person_id, window_start, window_end,
                                             client_submission_id)
select pg_temp.id('bwl_' || v.k), b.organization_id, b.location_id, b.space_id, pg_temp.id(v.person), b.start_at, b.end_at,
       pg_temp.id('bwl_csid_' || v.k)
from (values ('a', 'p_staff_a1'), ('b', 'p_staff_b1')) v (k, person) join public.bookings b on b.id = pg_temp.id('bk_' || v.k);
-- END PHASE 8 REQUESTS ROWS

-- BEGIN SHIFT FEED ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Staff calendar sync (20261227000100): in each organization one staff member's own shift calendar feed, turned on, with the
-- SHA-256 of a fixed test token, written with the owner's rights (the API roles cannot write this table).
insert into public.shift_calendar_feeds (id, organization_id, person_id, turned_on, token_hash, issued_at)
select pg_temp.id('scf_' || v.k), pg_temp.id(v.org), pg_temp.id(v.person), true,
       sha256(convert_to('test-shift-feed-' || v.k, 'UTF8')), now()
from (values ('a', 'org_a', 'p_staff_a1'), ('b', 'org_b', 'p_staff_b1')) v (k, org, person);
-- END SHIFT FEED ROWS

-- BEGIN PHASE 11 ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Phase 11 rows: in each organization (A1, B1) one active reading type at the main pool, one out-of-range reading of it by
-- staff (an hour ago, with what was done), the watch's memory of one missed slot and of one missed run of the Phase 4a checklist
-- (Tuesday 2026-01-06), both with staff as on duty, written with the owner's rights (the API roles cannot write these tables).
insert into public.reading_types (id, organization_id, location_id, space_id, name, unit, min_value, max_value, decimals,
                                  schedule_kind, times, days_of_week, status, scheduled_since)
select pg_temp.id('rt_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id(v.space), 'Pool free chlorine ' || v.k, 'ppm',
       1.0, 10.0, 1, 'times', array[time '08:00'], '{1,2,3,4,5,6,7}', 'active', now()
from (values ('a', 'org_a', 'loc_a1', 'space_a1'), ('b', 'org_b', 'loc_b1', 'space_b1')) v (k, org, loc, space);
insert into public.readings (id, organization_id, location_id, reading_type_id, value, unit, min_value, max_value, out_of_range,
                             action_note, taken_at, taken_by_person_id, client_submission_id)
select pg_temp.id('rd_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('rt_' || v.k), 0.4, 'ppm', 1.0, 10.0, true,
       'Added chlorine and closed the pool ' || v.k, now() - interval '1 hour', pg_temp.id(v.person), pg_temp.id('rd_csid_' || v.k)
from (values ('a', 'org_a', 'loc_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'p_staff_b1')) v (k, org, loc, person);
insert into public.reading_missed_slots (id, organization_id, location_id, reading_type_id, slot_at, on_duty_person_ids)
select pg_temp.id('rms_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('rt_' || v.k), v.at::timestamptz,
       array[pg_temp.id(v.person)]
from (values ('a', 'org_a', 'loc_a1', 'p_staff_a1', '2030-01-08 08:00-05'),
             ('b', 'org_b', 'loc_b1', 'p_staff_b1', '2030-01-08 08:00-07')) v (k, org, loc, person, at);
insert into public.checklist_runs (id, organization_id, location_id, assignment_id, template_version_id, due_at, opens_at, status, missed_at)
select pg_temp.id('cr_missed_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('ca_' || v.k), pg_temp.id('fv_' || v.k),
       v.due::timestamptz, v.due::timestamptz - interval '60 minutes', 'missed', v.due::timestamptz + interval '61 minutes'
from (values ('a', 'org_a', 'loc_a1', '2026-01-06 09:00-05'), ('b', 'org_b', 'loc_b1', '2026-01-06 09:00-07')) v (k, org, loc, due);
insert into public.checklist_missed_alerts (id, organization_id, location_id, run_id, due_at, on_duty_person_ids)
select pg_temp.id('cma_' || v.k), r.organization_id, r.location_id, r.id, r.due_at, array[pg_temp.id(v.person)]
from (values ('a', 'p_staff_a1'), ('b', 'p_staff_b1')) v (k, person) join public.checklist_runs r on r.id = pg_temp.id('cr_missed_' || v.k);
-- END PHASE 11 ROWS

-- BEGIN PHASE 15 ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- Phase 15 (20261227000400, 000500): in each organization (A1, B1) the holding time, one found item logged by staff, one lendable
-- piece of equipment out on loan, one reminder and one time it was sent, written with the owner's rights.
insert into public.lost_found_settings (location_id, organization_id, hold_days)
select pg_temp.id(v.loc), pg_temp.id(v.org), 30 from (values ('org_a', 'loc_a1'), ('org_b', 'loc_b1')) v (org, loc);
insert into public.lost_items (id, organization_id, location_id, category, description, found_at, recorded_by_person_id, client_submission_id)
select pg_temp.id('li_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'bag', 'Blue backpack ' || v.k, now() - interval '2 days',
       pg_temp.id(v.person), pg_temp.id('li_csid_' || v.k)
from (values ('a', 'org_a', 'loc_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'p_staff_b1')) v (k, org, loc, person);
insert into public.assets (id, organization_id, location_id, category_id, name, lendable)
select pg_temp.id('lend_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc),
       (select c.id from public.asset_categories c where c.organization_id = pg_temp.id(v.org) order by c.id limit 1), 'Basketball ' || v.k, true
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.asset_checkouts (id, organization_id, location_id, asset_id, borrower_kind, borrower_name, checked_out_at, due_at,
                                    checked_out_by_person_id, client_submission_id)
select pg_temp.id('co_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('lend_' || v.k), 'guest', 'Guest ' || v.k,
       now() - interval '1 hour', now() + interval '1 hour', pg_temp.id(v.person), pg_temp.id('co_csid_' || v.k)
from (values ('a', 'org_a', 'loc_a1', 'p_staff_a1'), ('b', 'org_b', 'loc_b1', 'p_staff_b1')) v (k, org, loc, person);
insert into public.reminders (id, organization_id, location_id, title, audience, repeats, days_of_week, at_time)
select pg_temp.id('rem_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'Check the first aid kits ' || v.k, 'everyone', 'weekly', '{1}', time '09:00'
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.reminder_runs (id, organization_id, location_id, reminder_id, due_at)
select pg_temp.id('remrun_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('rem_' || v.k), '2030-01-07 14:00+00'
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
-- END PHASE 15 ROWS

-- BEGIN RINK LINK ROWS: byte-identical in every file that uses it (020, 050, 090, 100).
-- RinkReports add-on (20261228000100): in each organization (A1, B1) the add-on allowed, an active link with its two secrets
-- and its health row, the latest counts and one alert, written with the owner's rights.
insert into public.rink_addon_grants (organization_id, allowed, allowed_at)
select pg_temp.id(v.org), true, now() from (values ('org_a'), ('org_b')) v (org);
insert into public.rink_links (id, organization_id, location_id, state, rink_ref, rink_name, rink_confirmed_at)
select pg_temp.id('rl_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'active', 'rink-' || v.k, 'Main rink ' || v.k, now()
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into private.rink_link_secrets (link_id, organization_id, send_secret, check_hash)
select pg_temp.id('rl_' || v.k), pg_temp.id(v.org), rpad('send_' || v.k, 43, 'x'),
       pg_catalog.sha256(convert_to(rpad('check_' || v.k, 43, 'y'), 'UTF8'))
from (values ('a', 'org_a'), ('b', 'org_b')) v (k, org);
insert into private.rink_link_health (link_id, organization_id, last_answer_at)
select pg_temp.id('rl_' || v.k), pg_temp.id(v.org), now() from (values ('a', 'org_a'), ('b', 'org_b')) v (k, org);
insert into public.rink_link_counts (link_id, organization_id, location_id, module, needs_attention, missed_logs)
select pg_temp.id('rl_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), 'refrigeration', 2, 1
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
insert into public.rink_alerts (id, organization_id, location_id, link_id, remote_id, kind, module, tile, occurred_at)
select pg_temp.id('ra_' || v.k), pg_temp.id(v.org), pg_temp.id(v.loc), pg_temp.id('rl_' || v.k), 'alert-' || v.k, 'log_missed',
       'ice_depth', 'ice_depth', now() - interval '10 minutes'
from (values ('a', 'org_a', 'loc_a1'), ('b', 'org_b', 'loc_b1')) v (k, org, loc);
-- END RINK LINK ROWS

-- Tables that are private by design: only the person they belong to (sender/recipient/owner) reads them.
-- No role of the organization (not even an organization admin) and no platform admin can.
create temp view private_tt as
  select t.relname from (values ('messages'), ('message_recipients'), ('notifications'), ('notification_deliveries'),
                                ('push_subscriptions'), ('notification_preferences'), ('shift_calendar_feeds')) t (relname);
grant select on private_tt to public;

-- Tenant tables, readable by every role through a temp view.
create temp view tt as
  select c.relname from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
    and (c.relname = 'organizations'
         or exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'organization_id' and not a.attisdropped));
grant select on tt to public;

-- BEGIN GENERIC HELPERS: byte-identical in every file that uses them (020, 090).
-- where-clause selecting one organization's rows (organizations has no organization_id: its id is the org)
create function pg_temp.orgf(p_table text, p_org uuid) returns text language sql immutable as $$
  select (case when p_table = 'organizations' then 'id' else 'organization_id' end) || ' = ' || quote_literal(p_org)
$$;
-- one row of an organization, as json, read with the owner's rights (so a user can try to copy another org's row)
create function pg_temp.clone_of(p_table text, p_org uuid) returns jsonb language plpgsql security definer set search_path = '' as $$
declare r jsonb;
begin
  execute format('select to_jsonb(x) from public.%I x where %s limit 1', p_table, pg_temp.orgf(p_table, p_org)) into r;
  return r;
end $$;
-- Try to insert a copy (fresh id) of an organization's row; 'ok' or the SQLSTATE. RLS/grants decide before unique checks.
create function pg_temp.try_insert(p_table text, p_org uuid) returns text language plpgsql as $$
declare j jsonb := pg_temp.clone_of(p_table, p_org); cols text;
begin
  if (j ->> 'id') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    j := jsonb_set(j, '{id}', to_jsonb(gen_random_uuid()));
  end if;
  -- all columns except generated-always identity ones (audit_log.id), which would fail before any privilege check
  select string_agg(quote_ident(a.attname), ', ' order by a.attnum) into cols from pg_attribute a
  where a.attrelid = ('public.' || quote_ident(p_table))::regclass and a.attnum > 0 and not a.attisdropped and a.attidentity <> 'a';
  execute format('insert into public.%I (%s) select %s from jsonb_populate_record(null::public.%I, $1)', p_table, cols, cols, p_table) using j;
  return 'ok';
exception when others then return sqlstate;
end $$;
-- Update the first column the current role may update to itself, on one organization's rows. Rows changed, or -1 (no privilege).
create function pg_temp.upd(p_table text, p_org uuid) returns bigint language plpgsql as $$
declare c text; n bigint;
begin
  select a.attname into c from pg_attribute a
  where a.attrelid = ('public.' || quote_ident(p_table))::regclass and a.attnum > 0 and not a.attisdropped
    and has_column_privilege(current_user, a.attrelid, a.attnum, 'update')
  order by a.attnum limit 1;
  if c is null then return -1; end if;
  execute format('update public.%I set %I = %I where %s', p_table, c, c, pg_temp.orgf(p_table, p_org));
  get diagnostics n = row_count;
  return n;
exception when insufficient_privilege then return -1;
end $$;
create function pg_temp.table_hash(p_table text) returns text language plpgsql as $f$
declare h text;
begin
  execute format('select md5(coalesce(string_agg(to_jsonb(x)::text, '','' order by to_jsonb(x)::text), '''')) from public.%I x', p_table) into h;
  return h;
end $f$;
-- try_msg: 'ok', or 'SQLSTATE message' (to prove two refusals are word for word the same).
create function pg_temp.try_msg(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.orgf(text, uuid), pg_temp.clone_of(text, uuid), pg_temp.try_insert(text, uuid),
  pg_temp.upd(text, uuid), pg_temp.table_hash(text), pg_temp.try_msg(text) to public;
-- END GENERIC HELPERS
-- Snapshot of every table, to prove denied writes changed nothing.
create temp table snap as
  select c.relname, pg_temp.table_hash(c.relname) as h from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p');

-- Non-vacuity: both organizations have rows in every tenant table, so a deny test cannot pass on an empty table.
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), '>', 0::bigint, 'fixture: org A has rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b'))), '>', 0::bigint, 'fixture: org B has rows in ' || t.relname) from pg_temp.tt t order by t.relname;

-- org admin A against org B
select pg_temp.act_as('u_orgadmin_a');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b'))), '<=', 0::bigint, 'org admin A reads no org B rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select is(pg_temp.try_insert(t.relname, pg_temp.id('org_b')), '42501', 'org admin A cannot insert an org B row into ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.upd(t.relname, pg_temp.id('org_b')), '<=', 0::bigint, 'org admin A updates no org B rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.affected(format('delete from public.%I where %s', t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b')))), '<=', 0::bigint,
  'org admin A deletes no org B rows from ' || t.relname) from pg_temp.tt t order by t.relname;

-- location admin A1 against org B
select pg_temp.act_as('u_locadmin_a1');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b'))), '<=', 0::bigint, 'location admin A1 reads no org B rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select is(pg_temp.try_insert(t.relname, pg_temp.id('org_b')), '42501', 'location admin A1 cannot insert an org B row into ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.upd(t.relname, pg_temp.id('org_b')), '<=', 0::bigint, 'location admin A1 updates no org B rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.affected(format('delete from public.%I where %s', t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b')))), '<=', 0::bigint,
  'location admin A1 deletes no org B rows from ' || t.relname) from pg_temp.tt t order by t.relname;

-- manager A1 against org B
select pg_temp.act_as('u_manager_a1');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b'))), '<=', 0::bigint, 'manager A1 reads no org B rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select is(pg_temp.try_insert(t.relname, pg_temp.id('org_b')), '42501', 'manager A1 cannot insert an org B row into ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.upd(t.relname, pg_temp.id('org_b')), '<=', 0::bigint, 'manager A1 updates no org B rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.affected(format('delete from public.%I where %s', t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b')))), '<=', 0::bigint,
  'manager A1 deletes no org B rows from ' || t.relname) from pg_temp.tt t order by t.relname;

-- staff A1 against org B
select pg_temp.act_as('u_staff_a1');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b'))), '<=', 0::bigint, 'staff A1 reads no org B rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select is(pg_temp.try_insert(t.relname, pg_temp.id('org_b')), '42501', 'staff A1 cannot insert an org B row into ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.upd(t.relname, pg_temp.id('org_b')), '<=', 0::bigint, 'staff A1 updates no org B rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.affected(format('delete from public.%I where %s', t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b')))), '<=', 0::bigint,
  'staff A1 deletes no org B rows from ' || t.relname) from pg_temp.tt t order by t.relname;

-- staff A2 against org B
select pg_temp.act_as('u_staff_a2');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b'))), '<=', 0::bigint, 'staff A2 reads no org B rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select is(pg_temp.try_insert(t.relname, pg_temp.id('org_b')), '42501', 'staff A2 cannot insert an org B row into ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.upd(t.relname, pg_temp.id('org_b')), '<=', 0::bigint, 'staff A2 updates no org B rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.affected(format('delete from public.%I where %s', t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b')))), '<=', 0::bigint,
  'staff A2 deletes no org B rows from ' || t.relname) from pg_temp.tt t order by t.relname;

-- org admin B against org A
select pg_temp.act_as('u_orgadmin_b');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), '<=', 0::bigint, 'org admin B reads no org A rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select is(pg_temp.try_insert(t.relname, pg_temp.id('org_a')), '42501', 'org admin B cannot insert an org A row into ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.upd(t.relname, pg_temp.id('org_a')), '<=', 0::bigint, 'org admin B updates no org A rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.affected(format('delete from public.%I where %s', t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a')))), '<=', 0::bigint,
  'org admin B deletes no org A rows from ' || t.relname) from pg_temp.tt t order by t.relname;

-- Nothing changed anywhere while those writes were attempted.
select pg_temp.act_as('postgres');
select is(pg_temp.table_hash(c.relname), (select h from pg_temp.snap s where s.relname = c.relname), c.relname || ' is unchanged after every denied write')
from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p') order by c.relname;

-- Positive paths: each org admin reads and updates their own organization, so the
-- deny tests above cannot be passing because the fixture or the actors are broken.

select pg_temp.act_as('u_orgadmin_a');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), '>', 0::bigint, 'org admin A reads org A rows in ' || t.relname) from pg_temp.tt t where t.relname not in (select relname from pg_temp.private_tt) and t.relname not in ('incident_sensitive_details', 'time_clock_pins') order by t.relname;
select is(pg_temp.cnt('incident_sensitive_details', pg_temp.orgf('incident_sensitive_details', pg_temp.id('org_a'))), -1::bigint, 'org admin A has no direct SELECT on incident_sensitive_details (org A; read through get_accident_details since 20261209000200)');
select is(pg_temp.cnt('time_clock_pins', pg_temp.orgf('time_clock_pins', pg_temp.id('org_a'))), -1::bigint, 'org admin A has no direct SELECT on time_clock_pins (org A; PIN hashes are read only by the kiosk and PIN functions, 20261221000300)');
select is(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), 0::bigint, 'org admin A reads no org A rows in ' || t.relname || ' (private by design)') from pg_temp.private_tt t order by t.relname;
select cmp_ok(pg_temp.upd(t, pg_temp.id('org_a')), '>', 0::bigint, 'org admin A can update org A rows in ' || t) from (values ('organizations'),('organization_settings'),('locations'),('space_kinds'),('spaces'),('space_hours'),('space_closures'),('roles'),('role_default_permissions'),('people'),('accounts'),('user_permissions'),('job_titles'),('task_templates'),('workflow_rules'),('notices')) v (t) order by t;

select pg_temp.act_as('u_orgadmin_b');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b'))), '>', 0::bigint, 'org admin B reads org B rows in ' || t.relname) from pg_temp.tt t where t.relname not in (select relname from pg_temp.private_tt) and t.relname not in ('incident_sensitive_details', 'time_clock_pins') order by t.relname;
select is(pg_temp.cnt('incident_sensitive_details', pg_temp.orgf('incident_sensitive_details', pg_temp.id('org_b'))), -1::bigint, 'org admin B has no direct SELECT on incident_sensitive_details (org B; read through get_accident_details since 20261209000200)');
select is(pg_temp.cnt('time_clock_pins', pg_temp.orgf('time_clock_pins', pg_temp.id('org_b'))), -1::bigint, 'org admin B has no direct SELECT on time_clock_pins (org B; PIN hashes are read only by the kiosk and PIN functions, 20261221000300)');
select is(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b'))), 0::bigint, 'org admin B reads no org B rows in ' || t.relname || ' (private by design)') from pg_temp.private_tt t order by t.relname;
select cmp_ok(pg_temp.upd(t, pg_temp.id('org_b')), '>', 0::bigint, 'org admin B can update org B rows in ' || t) from (values ('organizations'),('organization_settings'),('locations'),('space_kinds'),('spaces'),('space_hours'),('space_closures'),('roles'),('role_default_permissions'),('people'),('accounts'),('user_permissions'),('job_titles'),('task_templates'),('workflow_rules'),('notices')) v (t) order by t;

select pg_temp.act_as('u_platform');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), '>', 0::bigint, 'platform admin reads org A rows in ' || t.relname) from pg_temp.tt t where t.relname not in (select relname from pg_temp.private_tt) and t.relname not in ('incident_sensitive_details', 'time_clock_pins') order by t.relname;
select is(pg_temp.cnt('incident_sensitive_details', pg_temp.orgf('incident_sensitive_details', pg_temp.id('org_a'))), -1::bigint, 'platform admin has no direct SELECT on incident_sensitive_details (org A; read through get_accident_details since 20261209000200)');
select is(pg_temp.cnt('time_clock_pins', pg_temp.orgf('time_clock_pins', pg_temp.id('org_a'))), -1::bigint, 'platform admin has no direct SELECT on time_clock_pins (org A; PIN hashes are read only by the kiosk and PIN functions, 20261221000300)');
select is(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), 0::bigint, 'platform admin reads no org A rows in ' || t.relname || ' (private by design)') from pg_temp.private_tt t order by t.relname;
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b'))), '>', 0::bigint, 'platform admin reads org B rows in ' || t.relname) from pg_temp.tt t where t.relname not in (select relname from pg_temp.private_tt) and t.relname not in ('incident_sensitive_details', 'time_clock_pins') order by t.relname;
select is(pg_temp.cnt('incident_sensitive_details', pg_temp.orgf('incident_sensitive_details', pg_temp.id('org_b'))), -1::bigint, 'platform admin has no direct SELECT on incident_sensitive_details (org B; read through get_accident_details since 20261209000200)');
select is(pg_temp.cnt('time_clock_pins', pg_temp.orgf('time_clock_pins', pg_temp.id('org_b'))), -1::bigint, 'platform admin has no direct SELECT on time_clock_pins (org B; PIN hashes are read only by the kiosk and PIN functions, 20261221000300)');
select is(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_b'))), 0::bigint, 'platform admin reads no org B rows in ' || t.relname || ' (private by design)') from pg_temp.private_tt t order by t.relname;

-- Private by design, with allowed twins: the people the rows belong to read them; admins do not.
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), 0::bigint, 'location admin A1 reads no org A rows in ' || t.relname || ' (private by design)') from pg_temp.private_tt t order by t.relname;
select pg_temp.act_as('u_staff_a1');
select cmp_ok(pg_temp.cnt(t, 'true'), '=', 1::bigint, 'staff A1 reads their own row in ' || t) from (values ('messages'),('message_recipients'),('notifications'),('notification_deliveries'),('push_subscriptions'),('notification_preferences'),('shift_calendar_feeds')) v (t) order by t;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('messages'), 1::bigint, 'manager A1 reads the message they received');
select is(pg_temp.cnt('message_recipients'), 1::bigint, 'manager A1 reads their own recipient row');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
