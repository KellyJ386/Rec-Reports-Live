-- Phase 2 / auth hardening: the admin tier (platform admin, and any assignment whose effective rank is >= 80)
-- counts only when the session JWT says "aal":"aal2". At aal1 (or with no aal claim) those grants behave as if
-- they did not exist: an org admin, a location admin and a platform admin can do nothing admin-tier on any
-- table or function, while managers, staff and custom roles are unaffected. Each denial has an aal2 twin.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(628 + 18 * (select count(*)::int from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p') and (c.relname = 'organizations'
    or exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'organization_id' and not a.attisdropped))));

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

create temp view tt as
  select c.relname from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
    and (c.relname = 'organizations'
         or exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'organization_id' and not a.attisdropped));
grant select on tt to public;

-- A JWT with arbitrary extra claims (to try forged or odd aal values).
create function pg_temp.act_as_claims(p_who text, p_claims jsonb) returns void language plpgsql as $$
begin
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims',
    (jsonb_build_object('sub', pg_temp.id(p_who), 'role', 'authenticated') || p_claims)::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
-- val: the result of a scalar expression as text ('null' for NULL), or 'ERR <sqlstate>'.
create function pg_temp.val(p_expr text) returns text language plpgsql as $$
declare v text;
begin
  execute 'select (' || p_expr || ')::text' into v;
  return coalesce(v, 'null');
exception when others then return 'ERR ' || sqlstate;
end $$;
grant execute on function pg_temp.act_as_claims(text, jsonb), pg_temp.val(text) to public;

-- Extra people for this file (owner writes): a mixed user (admin at A1, staff at A2), and rows owned by the org admin.
insert into auth.users (id, email) values (pg_temp.id('u_mixed'), 'mixed@test.invalid');
insert into public.people (id, organization_id, first_name, last_name) values (pg_temp.id('p_mixed'), pg_temp.id('org_a'), 'Max', 'Mixed');
insert into public.accounts (id, organization_id, person_id, user_id) values (pg_temp.id('acct_mixed'), pg_temp.id('org_a'), pg_temp.id('p_mixed'), pg_temp.id('u_mixed'));
insert into public.role_assignments (id, organization_id, person_id, role_id, location_id) values
  (pg_temp.id('ra_mixed_admin'), pg_temp.id('org_a'), pg_temp.id('p_mixed'), pg_temp.sys_role('admin'), pg_temp.id('loc_a1')),
  (pg_temp.id('ra_mixed_staff'), pg_temp.id('org_a'), pg_temp.id('p_mixed'), pg_temp.sys_role('staff'), pg_temp.id('loc_a2'));
-- things that belong to the org admin personally (a message to them, two notifications, a push subscription) and a dead event
insert into public.messages (id, organization_id, sender_person_id, body) values (pg_temp.id('msg_to_oa'), pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), 'for the org admin');
insert into public.message_recipients (organization_id, message_id, person_id) values (pg_temp.id('org_a'), pg_temp.id('msg_to_oa'), pg_temp.id('p_orgadmin_a'));
insert into public.notifications (id, organization_id, person_id, kind, title, source_event_id) values
  (pg_temp.id('notif_oa1'), pg_temp.id('org_a'), pg_temp.id('p_orgadmin_a'), 'task.created', 'N1', pg_temp.id('ev_a')),
  (pg_temp.id('notif_oa2'), pg_temp.id('org_a'), pg_temp.id('p_orgadmin_a'), 'task.assigned', 'N2', pg_temp.id('ev_a'));
insert into public.push_subscriptions (organization_id, person_id, endpoint, p256dh, auth_secret)
values (pg_temp.id('org_a'), pg_temp.id('p_orgadmin_a'), 'https://fcm.googleapis.com/fcm/send/oa', 'BPorgadminorgadminorgadmin', 'orgadminauth');
update public.outbox_events set status = 'dead', attempts = 8 where id = pg_temp.id('ev_a');

-- ===========================================================================
-- 1. session_needs_mfa(): true only for someone holding admin-tier access that is suppressed right now
-- ===========================================================================
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'session_needs_mfa: org admin A at aal1 -> true')
  from (select pg_temp.act_as('u_orgadmin_a', 'aal1')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'session_needs_mfa: org admin A with no aal claim -> true')
  from (select pg_temp.act_as('u_orgadmin_a', 'none')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'false', 'session_needs_mfa: org admin A at aal2 -> false')
  from (select pg_temp.act_as('u_orgadmin_a', 'aal2')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'session_needs_mfa: location admin A1 at aal1 -> true')
  from (select pg_temp.act_as('u_locadmin_a1', 'aal1')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'false', 'session_needs_mfa: location admin A1 at aal2 -> false')
  from (select pg_temp.act_as('u_locadmin_a1', 'aal2')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'session_needs_mfa: org admin B at aal1 -> true')
  from (select pg_temp.act_as('u_orgadmin_b', 'aal1')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'session_needs_mfa: platform admin at aal1 -> true')
  from (select pg_temp.act_as('u_platform', 'aal1')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'session_needs_mfa: platform admin with no aal claim -> true')
  from (select pg_temp.act_as('u_platform', 'none')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'false', 'session_needs_mfa: platform admin at aal2 -> false')
  from (select pg_temp.act_as('u_platform', 'aal2')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'false', 'session_needs_mfa: manager A1 at aal1 -> false (not admin tier)')
  from (select pg_temp.act_as('u_manager_a1', 'aal1')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'false', 'session_needs_mfa: staff A1 at aal1 -> false')
  from (select pg_temp.act_as('u_staff_a1', 'aal1')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'false', 'session_needs_mfa: staff A2 with no aal claim -> false')
  from (select pg_temp.act_as('u_staff_a2', 'none')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'false', 'session_needs_mfa: a signed-in user with no account -> false')
  from (select pg_temp.act_as('u_noaccount', 'aal1')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'false', 'session_needs_mfa: a disabled admin-less account -> false')
  from (select pg_temp.act_as('u_disabled_a', 'aal1')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'session_needs_mfa: admin at one location and staff at another, at aal1 -> true')
  from (select pg_temp.act_as('u_mixed', 'aal1')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'false', 'session_needs_mfa: the same mixed user at aal2 -> false')
  from (select pg_temp.act_as('u_mixed', 'aal2')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'false', 'session_needs_mfa: service_role with no user -> false')
  from (select pg_temp.act_as('service_role')) s;
select is(pg_temp.try('select public.session_needs_mfa()'), '42501', 'session_needs_mfa: anon cannot call it')
  from (select pg_temp.act_as('anon')) s;
-- a disabled or archived grant does not make "needs mfa" true: disable the org admin's account, then ask.
select pg_temp.act_as('postgres');
update public.accounts set disabled_at = now() where id = pg_temp.id('acct_orgadmin_b');
select is(pg_temp.val('public.session_needs_mfa()'), 'false', 'session_needs_mfa: an org admin whose account is disabled -> false')
  from (select pg_temp.act_as('u_orgadmin_b', 'aal1')) s;
select pg_temp.act_as('postgres');
update public.accounts set disabled_at = null where id = pg_temp.id('acct_orgadmin_b');

-- ===========================================================================
-- 2. An aal claim that is not exactly "aal2" does not count
-- ===========================================================================
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'org admin: aal claim "AAL2" (wrong case) does not count')
  from (select pg_temp.act_as_claims('u_orgadmin_a', '{"aal":"AAL2"}')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'org admin: aal claim "aal3" does not count')
  from (select pg_temp.act_as_claims('u_orgadmin_a', '{"aal":"aal3"}')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'org admin: aal claim "" does not count')
  from (select pg_temp.act_as_claims('u_orgadmin_a', '{"aal":""}')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'org admin: aal claim null does not count')
  from (select pg_temp.act_as_claims('u_orgadmin_a', '{"aal":null}')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'org admin: aal claim as a number does not count')
  from (select pg_temp.act_as_claims('u_orgadmin_a', '{"aal":2}')) s;
select is(pg_temp.val('public.session_needs_mfa()'), 'true', 'org admin: "aal2" planted in user_metadata (which a user can edit) does not count')
  from (select pg_temp.act_as_claims('u_orgadmin_a', '{"user_metadata":{"aal":"aal2"},"app_metadata":{"aal":"aal2"}}')) s;
select is(pg_temp.val('public.is_platform_admin()'), 'false', 'platform admin: aal "aal1" is not a platform admin')
  from (select pg_temp.act_as_claims('u_platform', '{"aal":"aal1"}')) s;
select is(pg_temp.val('public.is_platform_admin()'), 'true', 'platform admin: aal "aal2" with other claims present is a platform admin')
  from (select pg_temp.act_as_claims('u_platform', '{"aal":"aal2","amr":[{"method":"totp","timestamp":1}]}')) s;

-- ===========================================================================
-- 3. At aal1 an org admin, a location admin and a platform admin do nothing admin-tier on ANY table
--    (generated from the catalog), with the aal2 twin proving the actors and rows are real.
-- ===========================================================================
select pg_temp.act_as('postgres');
-- Non-vacuity: org A has rows in every tenant table.
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), '>', 0::bigint, 'fixture: org A has rows in ' || t.relname) from pg_temp.tt t order by t.relname;

-- Org admin A at aal1: nothing readable, nothing writable.
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), '<=', 0::bigint, 'org admin A at aal1 reads no org A rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select is(pg_temp.try_insert(t.relname, pg_temp.id('org_a')), '42501', 'org admin A at aal1 cannot insert into ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.upd(t.relname, pg_temp.id('org_a')), '<=', 0::bigint, 'org admin A at aal1 updates nothing in ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.affected(format('delete from public.%I where %s', t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a')))), '<=', 0::bigint,
  'org admin A at aal1 deletes nothing from ' || t.relname) from pg_temp.tt t order by t.relname;

-- Location admin A1 at aal1.
select pg_temp.act_as('u_locadmin_a1', 'aal1');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), '<=', 0::bigint, 'location admin A1 at aal1 reads no org A rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select is(pg_temp.try_insert(t.relname, pg_temp.id('org_a')), '42501', 'location admin A1 at aal1 cannot insert into ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.upd(t.relname, pg_temp.id('org_a')), '<=', 0::bigint, 'location admin A1 at aal1 updates nothing in ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.affected(format('delete from public.%I where %s', t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a')))), '<=', 0::bigint,
  'location admin A1 at aal1 deletes nothing from ' || t.relname) from pg_temp.tt t order by t.relname;

-- Platform admin at aal1.
select pg_temp.act_as('u_platform', 'aal1');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), '<=', 0::bigint, 'platform admin at aal1 reads no org A rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select is(pg_temp.try_insert(t.relname, pg_temp.id('org_a')), '42501', 'platform admin at aal1 cannot insert into ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.upd(t.relname, pg_temp.id('org_a')), '<=', 0::bigint, 'platform admin at aal1 updates nothing in ' || t.relname) from pg_temp.tt t order by t.relname;
select cmp_ok(pg_temp.affected(format('delete from public.%I where %s', t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a')))), '<=', 0::bigint,
  'platform admin at aal1 deletes nothing from ' || t.relname) from pg_temp.tt t order by t.relname;

-- No aal claim at all behaves the same (reads and inserts).
select pg_temp.act_as('u_orgadmin_a', 'none');
select cmp_ok(pg_temp.cnt(t.relname, pg_temp.orgf(t.relname, pg_temp.id('org_a'))), '<=', 0::bigint, 'org admin A with no aal claim reads no org A rows in ' || t.relname) from pg_temp.tt t order by t.relname;
select is(pg_temp.try_insert(t.relname, pg_temp.id('org_a')), '42501', 'org admin A with no aal claim cannot insert into ' || t.relname) from pg_temp.tt t order by t.relname;

-- Managers and staff are unaffected: the same rows at aal1 as at aal2.
create temp table cnts (actor text, aal text, relname text, n bigint);
grant all on cnts to public;
select pg_temp.act_as('u_manager_a1', 'aal2');
insert into cnts select 'u_manager_a1', 'aal2', t.relname, pg_temp.cnt(t.relname) from pg_temp.tt t;
select pg_temp.act_as('u_manager_a1', 'aal1');
insert into cnts select 'u_manager_a1', 'aal1', t.relname, pg_temp.cnt(t.relname) from pg_temp.tt t;
select pg_temp.act_as('u_staff_a1', 'aal2');
insert into cnts select 'u_staff_a1', 'aal2', t.relname, pg_temp.cnt(t.relname) from pg_temp.tt t;
select pg_temp.act_as('u_staff_a1', 'none');
insert into cnts select 'u_staff_a1', 'aal1', t.relname, pg_temp.cnt(t.relname) from pg_temp.tt t;
select pg_temp.act_as('u_mixed', 'aal1');
insert into cnts select 'u_mixed', 'aal1', t.relname, pg_temp.cnt(t.relname) from pg_temp.tt t;
select pg_temp.act_as('u_staff_a2', 'aal2');
insert into cnts select 'u_staff_a2', 'aal2', t.relname, pg_temp.cnt(t.relname) from pg_temp.tt t;
select pg_temp.act_as('postgres');
select is((select n from cnts where actor = 'u_mixed' and aal = 'aal1' and relname = t.relname),
          (select n from cnts where actor = 'u_staff_a2' and aal = 'aal2' and relname = t.relname),
          'the admin-at-A1 / staff-at-A2 user at aal1 sees exactly as many rows of ' || t.relname || ' as a plain staff A2 user') from pg_temp.tt t order by t.relname;
select is((select n from cnts where actor = 'u_manager_a1' and aal = 'aal1' and relname = t.relname),
          (select n from cnts where actor = 'u_manager_a1' and aal = 'aal2' and relname = t.relname),
          'manager A1 sees the same rows of ' || t.relname || ' at aal1 and aal2') from pg_temp.tt t order by t.relname;
select is((select n from cnts where actor = 'u_staff_a1' and aal = 'aal1' and relname = t.relname),
          (select n from cnts where actor = 'u_staff_a1' and aal = 'aal2' and relname = t.relname),
          'staff A1 sees the same rows of ' || t.relname || ' with no aal claim as at aal2') from pg_temp.tt t order by t.relname;
select cmp_ok((select sum(n) from cnts where actor = 'u_manager_a1' and aal = 'aal1'), '>', 20::numeric, 'manager A1 at aal1 really reads rows (the comparison above is not 0 = 0)');

-- ===========================================================================
-- 4. A user who is admin at one location and staff at another keeps exactly the staff access at aal1
-- ===========================================================================
select pg_temp.act_as('u_mixed', 'aal1');
select is((select array_agg(l order by l) from public.auth_location_ids() l), array[pg_temp.id('loc_a2')], 'mixed user at aal1: locations are only A2 (the staff location)');
select pg_temp.act_as('u_mixed', 'aal2');
select is((select array_agg(l order by l) from public.auth_location_ids() l), (select array_agg(x order by x) from unnest(array[pg_temp.id('loc_a1'), pg_temp.id('loc_a2')]) x), 'mixed user at aal2: locations are A1 and A2');
select pg_temp.act_as('u_mixed', 'aal1');
select is((select string_agg(m.key || '=' || public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a2'), m.key), ',' order by m.key) from public.modules m),
  (select string_agg(m.key || '=' || public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a2'), m.key), ',' order by m.key)
     from (select pg_temp.act_as('u_staff_a2', 'aal1')) s, public.modules m),
  'mixed user at aal1: permission at A2 on every module is exactly what staff A2 has')
  where (select pg_temp.act_as('u_mixed', 'aal1')) is not null;
select pg_temp.act_as('u_mixed', 'aal1');
select isnt((select string_agg(public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a2'), m.key)::text, ',') from public.modules m),
            null, 'mixed user at aal1: A2 permissions are readable (not null)');
select is((select string_agg(distinct public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), m.key)::text, ',') from public.modules m), 'none',
  'mixed user at aal1: no permission at all at A1 (their admin role there is suppressed)');
select is(public.has_role(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'admin'), false, 'mixed user at aal1: not admin at A1');
select is(public.has_role(pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'staff'), true, 'mixed user at aal1: still staff at A2');
select is(public.has_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks', 'view'), false, 'mixed user at aal1: no tasks access at A1');
select is(public.has_permission(pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'tasks', 'edit'), true, 'mixed user at aal1: tasks edit at A2 (staff default)');
select is(public.has_permission(pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'tasks', 'admin'), false, 'mixed user at aal1: no tasks admin at A2');
select cmp_ok(pg_temp.cnt('spaces', format('location_id = %L', pg_temp.id('loc_a2'))), '>', 0::bigint, 'mixed user at aal1: sees the spaces at A2');
select is(pg_temp.val($$public.create_task(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Mixed at A1')$$), 'ERR 42501', 'mixed user at aal1: cannot create a task at A1');
select matches(pg_temp.val($$public.create_task(pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'Mixed at A2')$$), '^[0-9a-f-]{36}$', 'mixed user at aal1: can create a task at A2 (staff)');
select is(pg_temp.val($$public.create_task(pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'Mixed for other', null, null, 'normal', null, pg_temp.id('p_staff_a2'))$$), 'ERR 42501',
  'mixed user at aal1: cannot assign a task to someone else at A2 (staff cannot)');
select pg_temp.act_as('u_mixed', 'aal2');
select is(public.has_role(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'admin'), true, 'twin, mixed user at aal2: admin at A1');
select is(public.has_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks', 'admin'), true, 'twin, mixed user at aal2: tasks admin at A1');
select is(public.has_permission(pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'tasks', 'admin'), false, 'twin, mixed user at aal2: the admin role at A1 does not reach A2');
select matches(pg_temp.val($$public.create_task(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Mixed at A1 aal2')$$), '^[0-9a-f-]{36}$', 'twin, mixed user at aal2: can create a task at A1');
select cmp_ok(pg_temp.cnt('spaces', format('location_id = %L', pg_temp.id('loc_a1'))), '>', 0::bigint, 'twin, mixed user at aal2: sees the spaces at A1');
select is(pg_temp.cnt('people', format('organization_id = %L', pg_temp.id('org_a'))), (select count(*) from public.people where organization_id = pg_temp.id('org_a')) , 'twin sanity: people count readable at aal2');

-- ===========================================================================
-- 5. Every authenticated-callable function, as an org admin: refused or empty at aal1, works at aal2.
-- ===========================================================================
select pg_temp.act_as('postgres');
-- a live notice addressed to the whole organization, so my_notices has something to return at aal2
insert into public.notices (id, organization_id, location_id, title, body) values (pg_temp.id('notice_live_a'), pg_temp.id('org_a'), null, 'Live A', 'x');
insert into public.notice_audiences (organization_id, notice_id, location_id) values (pg_temp.id('org_a'), pg_temp.id('notice_live_a'), null);
update public.notices set status = 'published', publish_at = now() - interval '1 hour', published_at = now() - interval '1 hour' where id = pg_temp.id('notice_live_a');
-- Phase 3 matrix rows (owner-written; org A at A1). The org admin holds some shifts and is party to some exchanges so each
-- staffing RPC has something it can legitimately do at aal2 (and must refuse at aal1).
-- A Sunday week about a month out (org A's week starts on Sunday by default), k weeks later.
create function pg_temp.p3_week(k int) returns date language sql stable as $$
  select current_date + 28 + ((7 - extract(dow from current_date + 28)::int) % 7) + 7 * k $$;
grant execute on function pg_temp.p3_week(int) to public;
insert into public.positions (id, organization_id, location_id, name) values
  (pg_temp.id('pos_m'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Matrix open'),
  (pg_temp.id('pos_m_arch'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Matrix to archive');
insert into public.qualifications (id, organization_id, name) values (pg_temp.id('q_m'), pg_temp.id('org_a'), 'Matrix cert'), (pg_temp.id('q_m2'), pg_temp.id('org_a'), 'Matrix cert two');
insert into public.person_qualifications (id, organization_id, person_id, qualification_id) values
  (pg_temp.id('pq_oa'), pg_temp.id('org_a'), pg_temp.id('p_orgadmin_a'), pg_temp.id('q_a')),
  (pg_temp.id('pq_m'),  pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('q_m2'));
insert into public.shift_templates (id, organization_id, location_id, name) values (pg_temp.id('stpl_m'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Matrix template');
insert into public.shift_template_items (id, organization_id, location_id, template_id, position_id, day_offset, start_time, duration_minutes)
values (pg_temp.id('stpl_item_m'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('stpl_m'), pg_temp.id('pos_m'), 2, time '09:00', 60),
       (pg_temp.id('stpl_item_m2'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('stpl_m'), pg_temp.id('pos_m'), 3, time '09:00', 60);
insert into public.schedules (id, organization_id, location_id, week_start) values
  (pg_temp.id('sched_m1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.p3_week(0)),
  (pg_temp.id('sched_m2'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.p3_week(1));
insert into public.shifts (id, organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id) values
  (pg_temp.id('shift_m1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('sched_m1'), pg_temp.id('pos_m'), ((pg_temp.p3_week(0) + 1)::timestamp + time '09:00') at time zone 'America/New_York', ((pg_temp.p3_week(0) + 1)::timestamp + time '10:00') at time zone 'America/New_York', null),
  (pg_temp.id('shift_m2'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('sched_m2'), pg_temp.id('pos_m'), ((pg_temp.p3_week(1) + 1)::timestamp + time '09:00') at time zone 'America/New_York', ((pg_temp.p3_week(1) + 1)::timestamp + time '10:00') at time zone 'America/New_York', null);
insert into public.shifts (id, organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('sched_a'), pg_temp.id('pos_m'),
       timestamptz '2030-01-10 00:00-05' + make_interval(hours => v.h), timestamptz '2030-01-10 00:00-05' + make_interval(hours => v.h + 1), pg_temp.id(v.person)
from (values ('sm_x', 1, 'p_orgadmin_a'), ('sm_y', 3, 'p_orgadmin_a'), ('sm_u', 5, 'p_orgadmin_a'), ('sm_w', 7, 'p_staff_a1'), ('sm_v', 9, 'p_staff_a1')) v (k, h, person);
insert into public.shift_swaps (id, organization_id, location_id, kind, shift_id, from_person_id, to_person_id, status, accepted_at) values
  (pg_temp.id('swap_m1'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'swap', pg_temp.id('sm_y'), pg_temp.id('p_orgadmin_a'), pg_temp.id('p_staff_a1'), 'requested', null),
  (pg_temp.id('swap_m2'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'swap', pg_temp.id('sm_w'), pg_temp.id('p_staff_a1'), pg_temp.id('p_orgadmin_a'), 'requested', null),
  (pg_temp.id('swap_m3'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'swap', pg_temp.id('sm_v'), pg_temp.id('p_staff_a1'), pg_temp.id('p_manager_a1'), 'accepted', now());
insert into public.availability (id, organization_id, person_id, day_of_week, start_time, end_time, kind)
values (pg_temp.id('avail_m'), pg_temp.id('org_a'), pg_temp.id('p_orgadmin_a'), 3, time '08:00', time '12:00', 'preferred');
insert into public.time_off_requests (id, organization_id, person_id, starts_on, ends_on) values
  (pg_temp.id('to_m'), pg_temp.id('org_a'), pg_temp.id('p_orgadmin_a'), current_date + 90, current_date + 91);
-- Phase 8: 11:00 local time at loc_a1 on the Monday p_weeks weeks ahead.
create function pg_temp.req_at(p_weeks int) returns timestamptz language sql stable as $f$
  select (date_trunc('week', now() at time zone l.timezone) + make_interval(weeks => p_weeks, hours => 11)) at time zone l.timezone
  from public.locations l where l.id = pg_temp.id('loc_a1')
$f$;
grant execute on function pg_temp.req_at(int) to public;
create temp table cases (n int primary key, fn text, expr text, e1 text, e2 text);
grant all on cases to public;
insert into cases values
  (1,  'session_needs_mfa',            $$public.session_needs_mfa()$$, '^true$', '^false$'),
  (2,  'is_platform_admin',            $$public.is_platform_admin()$$, '^false$', '^false$'),
  (3,  'auth_org_ids',                 $$(select count(*) from public.auth_org_ids())$$, '^0$', '^1$'),
  (4,  'auth_location_ids',            $$(select count(*) from public.auth_location_ids())$$, '^0$', '^2$'),
  (5,  'current_person_id',            $$public.current_person_id(pg_temp.id('org_a')) = pg_temp.id('p_orgadmin_a')$$, '^true$', '^true$'),
  (6,  'has_role',                     $$public.has_role(pg_temp.id('org_a'), null, 'admin')$$, '^false$', '^true$'),
  (7,  'actor_rank',                   $$public.actor_rank(pg_temp.id('org_a'), null)$$, '^0$', '^90$'),
  (8,  'effective_permission',         $$public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks')$$, '^none$', '^admin$'),
  (9,  'has_permission',               $$public.has_permission(pg_temp.id('org_a'), null, 'tasks', 'admin')$$, '^false$', '^true$'),
  (10, 'person_effective_permission',  $$public.person_effective_permission(pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'tasks')$$, '^ERR 42501$', '^edit$'),
  (11, 'can_manage_person_account',    $$public.can_manage_person_account(pg_temp.id('org_a'), pg_temp.id('p_unassigned_a'))$$, '^false$', '^true$'),
  (12, 'create_person_with_assignment',$$public.create_person_with_assignment(pg_temp.id('org_a'), 'Nia', 'New', pg_temp.sys_role('staff'), pg_temp.id('loc_a1'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (13, 'update_own_profile',           $$public.update_own_profile(pg_temp.id('org_a'), 'Ollie', null)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (14, 'replace_role_assignment',      $$public.replace_role_assignment(pg_temp.id('ra_staff_a1'), pg_temp.sys_role('manager'), pg_temp.id('loc_a1'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (15, 'retry_dead_outbox_event',      $$public.retry_dead_outbox_event(pg_temp.id('ev_a'))$$, '^ERR 42501$', '^$'),
  (16, 'create_task',                  $$public.create_task(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Admin task')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (17, 'start_task',                   $$public.start_task(pg_temp.id('task_a'))$$, '^ERR 42501$', '^$'),
  (18, 'add_task_comment',             $$public.add_task_comment(pg_temp.id('task_a'), 'a comment')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (19, 'complete_task',                $$public.complete_task(pg_temp.id('task_a'))$$, '^ERR 42501$', '^$'),
  (20, 'reopen_task',                  $$public.reopen_task(pg_temp.id('task_a'))$$, '^ERR 42501$', '^$'),
  (21, 'assign_task',                  $$public.assign_task(pg_temp.id('task_a'), pg_temp.id('p_manager_a1'), null)$$, '^ERR 42501$', '^$'),
  (22, 'cancel_task',                  $$public.cancel_task(pg_temp.id('task_a'))$$, '^ERR 42501$', '^$'),
  (23, 'publish_notice',               $$public.publish_notice(pg_temp.id('notice_a'))$$, '^ERR 42501$', '^$'),
  (24, 'acknowledge_notice',           $$public.acknowledge_notice(pg_temp.id('notice_a'))$$, '^ERR 42501$', '^20'),
  (25, 'archive_notice',               $$public.archive_notice(pg_temp.id('notice_a'))$$, '^ERR 42501$', '^$'),
  (26, 'send_message',                 $$public.send_message(pg_temp.id('org_a'), array[pg_temp.id('p_manager_a1')], 'hello')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (27, 'mark_message_read',            $$public.mark_message_read(pg_temp.id('msg_to_oa'))$$, '^ERR 42501$', '^$'),
  (28, 'mark_notifications_read',      $$public.mark_notifications_read(array[pg_temp.id('notif_oa1')])$$, '^0$', '^1$'),
  (29, 'mark_all_notifications_read',  $$public.mark_all_notifications_read(pg_temp.id('org_a'))$$, '^0$', '^1$'),
  (30, 'save_push_subscription',       $$public.save_push_subscription(pg_temp.id('org_a'), 'https://fcm.googleapis.com/fcm/send/oa2', 'BPorgadminorgadminorgadmin2', 'orgadminauth2')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (31, 'delete_push_subscription',     $$public.delete_push_subscription(pg_temp.id('org_a'), 'https://fcm.googleapis.com/fcm/send/oa')$$, '^false$', '^true$'),
  (32, 'notice_acknowledgment_status', $$(select count(*) from public.notice_acknowledgment_status(pg_temp.id('notice_a')))$$, '^ERR 42501$', '^[1-9][0-9]*$'),
  (33, 'my_notices',                   $$(select count(*) from public.my_notices())$$, '^0$', '^1$'),
  (34, 'can_resend_person_invite',     $$public.can_resend_person_invite(pg_temp.id('org_a'), pg_temp.id('p_staff_a1'))$$, '^false$', '^true$'),
  -- Phase 3 (000100 of 2026-11-13): every staffing RPC
  (35, 'save_qualification',           $$public.save_qualification(pg_temp.id('org_a'), 'Matrix new cert')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (36, 'save_position',                $$public.save_position(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Matrix new position')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (37, 'archive_qualification',        $$public.archive_qualification(pg_temp.id('q_m'))$$, '^ERR 42501$', '^$'),
  (38, 'archive_position',             $$public.archive_position(pg_temp.id('pos_m_arch'))$$, '^ERR 42501$', '^$'),
  (39, 'set_person_qualification',     $$public.set_person_qualification(pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('q_m2'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (40, 'remove_person_qualification',  $$public.remove_person_qualification(pg_temp.id('pq_m'))$$, '^ERR 42501$', '^$'),
  (41, 'save_shift_template',          $$public.save_shift_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Matrix new template')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (42, 'add_shift_template_item',      $$public.add_shift_template_item(pg_temp.id('stpl_m'), pg_temp.id('pos_m'), 1, '10:00', 60)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (43, 'remove_shift_template_item',   $$public.remove_shift_template_item(pg_temp.id('stpl_item_m'))$$, '^ERR 42501$', '^$'),
  (44, 'archive_shift_template',       $$public.archive_shift_template(pg_temp.id('stpl_m'))$$, '^ERR 42501$', '^$'),
  (45, 'create_schedule',              $$public.create_schedule(pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.p3_week(0))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (46, 'create_shift',                 $$public.create_shift(pg_temp.id('sched_m2'), pg_temp.id('pos_m'), ((pg_temp.p3_week(1) + 2)::timestamp + time '09:00') at time zone 'America/New_York', ((pg_temp.p3_week(1) + 2)::timestamp + time '10:00') at time zone 'America/New_York')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (47, 'update_shift',                 $$public.update_shift(pg_temp.id('shift_m2'), null, null, null, 'matrix note')$$, '^ERR 42501$', '^$'),
  (48, 'assign_shift',                 $$public.assign_shift(pg_temp.id('shift_m2'), pg_temp.id('p_staff_a1'))$$, '^ERR 42501$', '^$'),
  (49, 'apply_shift_template',         $$(select count(*) from public.apply_shift_template(pg_temp.id('sched_m1'), pg_temp.id('stpl_a'), 0))$$, '^ERR 42501$', '^[1-9]'),
  (50, 'cancel_shift',                 $$public.cancel_shift(pg_temp.id('shift_m2'))$$, '^ERR 42501$', '^$'),
  (51, 'publish_schedule',             $$public.publish_schedule(pg_temp.id('sched_m1'))$$, '^ERR 42501$', '^$'),
  (52, 'request_shift_swap',           $$public.request_shift_swap(pg_temp.id('sm_x'), pg_temp.id('p_staff_a1'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (53, 'cancel_shift_swap',            $$public.cancel_shift_swap(pg_temp.id('swap_m1'))$$, '^ERR 42501$', '^$'),
  (54, 'respond_shift_swap',           $$public.respond_shift_swap(pg_temp.id('swap_m2'), true)$$, '^ERR 42501$', '^accepted$'),
  (55, 'decide_shift_swap',            $$public.decide_shift_swap(pg_temp.id('swap_m3'), false)$$, '^ERR 42501$', '^$'),
  (56, 'request_shift_drop',           $$public.request_shift_drop(pg_temp.id('sm_u'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (57, 'my_claimable_shifts',          $$(select count(*) from public.my_claimable_shifts(pg_temp.id('org_a')))$$, '^0$', '^[1-9]'),
  (58, 'request_shift_claim',          $$public.request_shift_claim(pg_temp.id('shift_a2'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (59, 'cancel_shift_claim',           $$public.cancel_shift_claim((select id from public.shift_claims where shift_id = pg_temp.id('shift_a2') and person_id = pg_temp.id('p_orgadmin_a')))$$, '^ERR 42501$', '^$'),
  (60, 'decide_shift_claim',           $$public.decide_shift_claim((select id from public.shift_claims where shift_id = pg_temp.id('shift_a2') and person_id = pg_temp.id('p_staff_a1')), false)$$, '^ERR 42501$', '^$'),
  (61, 'add_availability',             $$public.add_availability(pg_temp.id('org_a'), 2, '09:00', '17:00', 'available')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (62, 'remove_availability',          $$public.remove_availability(pg_temp.id('avail_m'))$$, '^ERR 42501$', '^$'),
  (63, 'request_time_off',             $$public.request_time_off(pg_temp.id('org_a'), current_date + 60, current_date + 61)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (64, 'cancel_time_off',              $$public.cancel_time_off(pg_temp.id('to_m'))$$, '^ERR 42501$', '^$'),
  (66, 'shift_overrides',              $$(select count(*) from public.shift_overrides(pg_temp.id('sched_a')))$$, '^ERR 42501$', '^[0-9]+$'),
  (67, 'swap_candidates',              $$(select count(*) from public.swap_candidates(pg_temp.id('sm_x')))$$, '^ERR 42501$', '^[0-9]+$'),
  (68, 'position_shifts_missing_qualification', $$public.position_shifts_missing_qualification(pg_temp.id('pos_m'))$$, '^ERR 42501$', '^[0-9]+$'),
  (69, 'set_staffing_switches',        $$public.set_staffing_switches(pg_temp.id('org_a'), null, null)$$, '^ERR 42501$', '^$'),
  (65, 'decide_time_off',              $$public.decide_time_off((select id from public.time_off_requests where person_id = pg_temp.id('p_staff_a1')), true)$$, '^ERR 42501$', '^$'),
  -- Phase 4a (20261208000100): module switches, forms, checklists (the Phase 4a rows: form ft_a, assignment ca_a at A1)
  (70, 'set_location_module',          $$public.set_location_module(pg_temp.id('loc_a2'), 'daily_log', false)$$, '^ERR 42501$', '^$'),
  (71, 'save_form_template',           $$public.save_form_template(pg_temp.id('org_a'), null, 'checklist', 'Matrix form')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (72, 'save_form_draft',              $$public.save_form_draft(pg_temp.id('ft_a'), '[{"key":"x","label":"X","type":"yes_no"}]')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (73, 'publish_form_draft',           $$public.publish_form_draft(pg_temp.id('ft_a'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (74, 'save_checklist_assignment',    $$public.save_checklist_assignment(pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_a'), '{1}', '10:00', 30)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (75, 'archive_checklist_assignment', $$public.archive_checklist_assignment(pg_temp.id('ca_a'))$$, '^ERR 42501$', '^$'),
  (76, 'submit_checklist_run',         $$public.submit_checklist_run('{"x":true}', null, pg_temp.id('ft_a'), pg_temp.id('loc_a1'), null, gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (77, 'archive_form_template',        $$public.archive_form_template(pg_temp.id('ft_a'))$$, '^ERR 42501$', '^$'),
  -- Phase 4b (20261209000100): incidents and accidents (the Phase 4b rows: accident inc_a at A1, in review)
  (78, 'save_incident_lookup',         $$public.save_incident_lookup(pg_temp.id('org_a'), 'activity', 'Matrix activity')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (79, 'reorder_incident_lookups',     $$public.reorder_incident_lookups(pg_temp.id('org_a'), 'severity', array(select k.id from public.incident_lookups k where k.organization_id = pg_temp.id('org_a') and k.kind = 'severity' and k.archived_at is null order by k.sort_order desc))$$, '^ERR 42501$', '^$'),
  (80, 'archive_incident_lookup',      $$public.archive_incident_lookup((select k.id from public.incident_lookups k where k.organization_id = pg_temp.id('org_a') and k.kind = 'activity' and k.key = 'camp'))$$, '^ERR 42501$', '^$'),
  (81, 'submit_incident',              $$public.submit_incident(pg_temp.id('loc_a1'), now(), (select k.id from public.incident_lookups k where k.organization_id = pg_temp.id('org_a') and k.kind = 'incident_type' and k.key = 'theft'), (select k.id from public.incident_lookups k where k.organization_id = pg_temp.id('org_a') and k.kind = 'severity' and k.key = 'low'), 'Matrix incident', gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (82, 'submit_accident',              $$public.submit_accident(pg_temp.id('loc_a1'), now(), 'Matrix accident', '{"injured_name":"Matrix","is_minor":false,"body_parts":["hand_left"],"injury_types":["cut"],"treatment_level":"first_aid","description":"Small cut"}', gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (83, 'transition_incident',          $$public.transition_incident(pg_temp.id('inc_a'), 'resolved')$$, '^ERR 42501$', '^$'),
  (84, 'add_incident_note',            $$public.add_incident_note(pg_temp.id('inc_a'), 'matrix note')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (85, 'accident_summaries',           $$(select count(*) from public.accident_summaries(pg_temp.id('loc_a1')))$$, '^ERR 42501$', '^[1-9][0-9]*$'),
  -- Phase 4b review fixes (20261209000200): the audited read of injury details (accidents admin at aal2 only)
  (86, 'get_accident_details',         $$(select count(*) from public.get_accident_details(pg_temp.id('inc_a')))$$, '^ERR 42501$', '^1$'),
  -- Phase 4c (20261210000100): daily log, headcounts, admin home, starter checklists (the Phase 4c rows: handoff dle_a and
  -- counting point hcp_a at A1)
  (87, 'save_daily_log_category',      $$public.save_daily_log_category(pg_temp.id('org_a'), 'Matrix category')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (88, 'archive_daily_log_category',   $$public.archive_daily_log_category((select c.id from public.daily_log_categories c where c.organization_id = pg_temp.id('org_a') and c.key = 'guest'))$$, '^ERR 42501$', '^$'),
  (89, 'post_daily_log_entry',         $$public.post_daily_log_entry(pg_temp.id('loc_a1'), (select c.id from public.daily_log_categories c where c.organization_id = pg_temp.id('org_a') and c.key = 'general'), 'Matrix entry', gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (90, 'mark_handoff_read',            $$public.mark_handoff_read(pg_temp.id('dle_a'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (91, 'save_headcount_point',         $$public.save_headcount_point(pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Matrix point')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (92, 'archive_headcount_point',      $$public.archive_headcount_point(pg_temp.id('hcp_a'))$$, '^ERR 42501$', '^$'),
  (93, 'record_headcount',             $$public.record_headcount(pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 5, gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (94, 'admin_attention',              $$(select count(*) from public.admin_attention(pg_temp.id('loc_a1')))$$, '^ERR 42501$', '^1$'),
  (95, 'apply_starter_checklists',     $$public.apply_starter_checklists(pg_temp.id('loc_a1'), '{gym_opening}')::text$$, '^ERR 42501$', '^[{][0-9a-f-]{36}[}]$'),
  -- Phase 4c review fixes (20261210000200)
  (96, 'reorder_daily_log_categories', $$public.reorder_daily_log_categories(pg_temp.id('org_a'), array(select c.id from public.daily_log_categories c where c.organization_id = pg_temp.id('org_a') and c.archived_at is null order by c.sort_order desc, c.id))$$, '^ERR 42501$', '^$'),
  -- Phase 5a (20261211000100): facility schedule (the org admin is a facility_schedule and tasks admin; A1's pool has
  -- Monday hours only, so the bookings of its lane pass p_override; the Phase 5a rows: btt_a, cov_a at A1)
  (97,  'create_booking',               $$public.create_booking(pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), 'Matrix booking', 'rental', date_trunc('hour', now()) + interval '3 days', date_trunc('hour', now()) + interval '3 days 1 hour', gen_random_uuid(), p_override => true)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (98,  'update_booking',               $$public.update_booking((select b.id from public.bookings b where b.title = 'Matrix booking'), pg_temp.id('space_a1_lane'), 'Matrix booking', date_trunc('hour', now()) + interval '3 days', date_trunc('hour', now()) + interval '3 days 2 hours', 0, 0, null, null, true)$$, '^ERR 42501$', '^$'),
  (99,  'cancel_booking',               $$public.cancel_booking((select b.id from public.bookings b where b.title = 'Matrix booking'))$$, '^ERR 42501$', '^$'),
  (100, 'create_booking_series',        $$(select s.series_id from public.create_booking_series(pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), 'Matrix series', 'practice', '{1,2,3,4,5,6,7}', '05:00', 60, current_date + 5, current_date + 6, gen_random_uuid(), p_override => true) s)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (101, 'cancel_booking_series',        $$public.cancel_booking_series((select s.id from public.booking_series s where s.title = 'Matrix series'), current_date)$$, '^ERR 42501$', '^2$'),
  (102, 'find_free_spaces',             $$(select count(*) from public.find_free_spaces(pg_temp.id('loc_a1'), date_trunc('hour', now()) + interval '10 days', date_trunc('hour', now()) + interval '10 days 1 hour'))$$, '^ERR 42501$', '^[0-9]+$'),
  (103, 'save_booking_task_template',   $$public.save_booking_task_template(pg_temp.id('loc_a1'), 'game', pg_temp.id('btt_tt_a'), 'after_end', 15)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (104, 'archive_booking_task_template', $$public.archive_booking_task_template(pg_temp.id('btt_a'))$$, '^ERR 42501$', '^$'),
  (105, 'save_coverage_rule',           $$public.save_coverage_rule(pg_temp.id('loc_a1'), pg_temp.id('pos_a'), 1, 'game')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (106, 'archive_coverage_rule',        $$public.archive_coverage_rule(pg_temp.id('cov_a'))$$, '^ERR 42501$', '^$'),
  (107, 'coverage_gaps',                $$(select count(*) from public.coverage_gaps(pg_temp.id('loc_a1'), now(), now() + interval '7 days'))$$, '^ERR 42501$', '^[0-9]+$'),
  -- Phase 5a review fixes (20261211000200): the contact of a booking (facility_schedule edit; the cancelled Matrix booking)
  (108, 'booking_contact',              $$(select count(*) from public.booking_contact((select b.id from public.bookings b where b.title = 'Matrix booking')))$$, '^ERR 42501$', '^1$'),
  -- Phase 5b (20261212000100): equipment and maintenance (the org admin is an equipment and maintenance admin; the Phase 5b
  -- rows: asset ast_a in A1's pool, new request mreq_a, plan mplan_a)
  (109, 'save_asset_category',          $$public.save_asset_category(pg_temp.id('org_a'), 'Matrix category')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (110, 'archive_asset_category',       $$public.archive_asset_category((select c.id from public.asset_categories c where c.organization_id = pg_temp.id('org_a') and c.key = 'other'))$$, '^ERR 42501$', '^$'),
  (111, 'save_asset',                   $$public.save_asset(pg_temp.id('loc_a1'), (select c.id from public.asset_categories c where c.organization_id = pg_temp.id('org_a') and c.key = 'hvac'), 'Matrix asset', pg_temp.id('space_a1'), 'MX-1')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (112, 'set_asset_status',             $$public.set_asset_status((select a.id from public.assets a where a.name = 'Matrix asset'), 'out_of_service', 'Matrix broken')$$, '^ERR 42501$', '^$'),
  (113, 'booking_space_warnings',       $$(select count(*) from public.booking_space_warnings(pg_temp.id('loc_a1'), pg_temp.id('space_a1'), now() + interval '1 day', now() + interval '25 hours'))$$, '^ERR 42501$', '^1$'),
  (114, 'report_maintenance_problem',   $$public.report_maintenance_problem(pg_temp.id('loc_a1'), 'Matrix problem', gen_random_uuid(), 'urgent')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (115, 'decline_maintenance_request',  $$public.decline_maintenance_request((select r.id from public.maintenance_requests r where r.summary = 'Matrix problem'), 'Matrix reason')$$, '^ERR 42501$', '^$'),
  (116, 'create_work_order_from_request', $$public.create_work_order_from_request(pg_temp.id('mreq_a'), 'Matrix from request')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (117, 'create_work_order',            $$public.create_work_order(pg_temp.id('loc_a1'), 'Matrix work order')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (118, 'update_work_order',            $$public.update_work_order((select w.id from public.work_orders w where w.title = 'Matrix work order'), 'Matrix work order', null, 'high', null, null, 'in_progress')$$, '^ERR 42501$', '^$'),
  (119, 'add_work_order_update',        $$public.add_work_order_update((select w.id from public.work_orders w where w.title = 'Matrix work order'), 'Matrix note')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (120, 'cancel_work_order',            $$public.cancel_work_order((select w.id from public.work_orders w where w.title = 'Matrix work order'))$$, '^ERR 42501$', '^$'),
  (121, 'save_maintenance_plan',        $$public.save_maintenance_plan(pg_temp.id('ast_a'), 'Matrix plan', 2, 'week', current_date + 7)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (122, 'archive_maintenance_plan',     $$public.archive_maintenance_plan(pg_temp.id('mplan_a'))$$, '^ERR 42501$', '^$'),
  (123, 'archive_asset',                $$public.archive_asset((select a.id from public.assets a where a.name = 'Matrix asset'))$$, '^ERR 42501$', '^$'),
  -- Phase 5c (20261213000100): time clock (the org admin is a time_clock admin and has been clocked in at A1 for an hour;
  -- the Phase 5c rows: staff A1's punch tp_a)
  (124, 'clock_out',                    $$public.clock_out(pg_temp.id('tp_oa_open'), 0, gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (125, 'clock_in',                     $$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (126, 'admin_fix_punch',              $$public.admin_fix_punch(pg_temp.id('tp_a'), now() - interval '3 hours', now() - interval '1 hour', 0, 'Matrix fix')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (127, 'admin_add_punch',              $$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), now() - interval '30 hours', now() - interval '26 hours', 15, 'Matrix missed')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (128, 'time_clock_day',               $$(select count(*) from public.time_clock_day(pg_temp.id('loc_a1'), current_date))$$, '^ERR 42501$', '^[0-9]+$'),
  (129, 'my_punches',                   $$(select count(*) from public.my_punches(current_date - 1, current_date + 1))$$, '^0$', '^[1-9][0-9]*$'),
  -- Phase 5c review fixes (20261213000200): the caller's own open punches (rows 124 and 125 closed and reopened one at aal2)
  (130, 'my_open_punch',                $$(select count(*) from public.my_open_punch())$$, '^0$', '^1$'),
  -- Slice 4d (20261214000100): photos and the report PDF (the org admin is an accidents and maintenance admin; the Phase 4d
  -- rows: photo iph_a of accident inc_a, photo wph_a of work order wo_a). finish_* and open_* at aal2: allowed, then 22023 (no file is in Storage).
  (131, 'begin_incident_photo',        $$(select photo_id from public.begin_incident_photo(pg_temp.id('inc_a'), gen_random_uuid()))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (132, 'finish_incident_photo',       $$public.finish_incident_photo((select p.id from public.incident_photos p where p.status = 'pending' and p.uploaded_by_person_id = pg_temp.id('p_orgadmin_a') limit 1))$$, '^ERR 42501$', '^ERR 22023$'),
  (133, 'open_incident_photo',         $$public.open_incident_photo(pg_temp.id('iph_a'))$$, '^ERR 42501$', '^ERR 22023$'),
  (134, 'record_incident_export',      $$public.record_incident_export(pg_temp.id('inc_a'))$$, '^ERR 42501$', '^$'),
  (135, 'remove_incident_photo',       $$public.remove_incident_photo(pg_temp.id('iph_a'))$$, '^ERR 42501$', '^[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$'),
  (136, 'begin_work_order_photo',      $$(select photo_id from public.begin_work_order_photo(pg_temp.id('wo_a'), gen_random_uuid()))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (137, 'finish_work_order_photo',     $$public.finish_work_order_photo((select p.id from public.work_order_photos p where p.status = 'pending' and p.uploaded_by_person_id = pg_temp.id('p_orgadmin_a') limit 1))$$, '^ERR 42501$', '^ERR 22023$'),
  (138, 'open_work_order_photo',       $$public.open_work_order_photo(pg_temp.id('wph_a'))$$, '^ERR 42501$', '^ERR 22023$'),
  (139, 'remove_work_order_photo',     $$public.remove_work_order_photo(pg_temp.id('wph_a'))$$, '^ERR 42501$', '^[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}\.jpg$'),
  -- Slice 7a (20261222000100): retention and legal hold (the org admin is an audit_log and accidents admin at organization
  -- scope; the Phase 7A rows: one tasks archive and one pending audit destruction in org A). At aal1 the lookups read nothing.
  (140, 'set_retention_setting',       $$public.set_retention_setting(pg_temp.id('org_a'), null, 'headcounts', 400, false)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (141, 'retention_overview',          $$(select count(*) from public.retention_overview(pg_temp.id('org_a')))$$, '^ERR 42501$', '^[1-9][0-9]*$'),
  (142, 'list_retention_archives',     $$(select count(*) from public.list_retention_archives(pg_temp.id('org_a')))$$, '^ERR 42501$', '^[1-9][0-9]*$'),
  (143, 'download_retention_archive',  $$(select d.sha256 from public.download_retention_archive((select a.id from public.list_retention_archives(pg_temp.id('org_a')) a limit 1)) d)$$, '^ERR 42501$', '^[0-9a-f]{64}$'),
  (144, 'approve_audit_destruction',   $$public.approve_audit_destruction((select d.id from public.audit_destructions d where d.organization_id = pg_temp.id('org_a') and d.status = 'pending'))$$, '^ERR 42501$', '^approved$'),
  (145, 'cancel_audit_destruction',    $$public.cancel_audit_destruction((select d.id from public.audit_destructions d where d.organization_id = pg_temp.id('org_a') and d.status = 'pending'))$$, '^ERR 42501$', '^$'),
  (146, 'place_legal_hold',            $$public.place_legal_hold(pg_temp.id('org_a'), null, null, null, date '2002-01-01', date '2002-01-02', 'Matrix hold')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (147, 'release_legal_hold',          $$public.release_legal_hold((select h.id from public.legal_holds h where h.reason = 'Matrix hold'), 'Matrix release')$$, '^ERR 42501$', '^$'),
  -- Slice 7b (20261222000200) (renumbered 148+ on merge): the org admin is a certifications admin (the expiring list) with a person in org A
  (148, 'expiring_qualifications',     $$(select count(*) from public.expiring_qualifications(pg_temp.id('org_a'), 60))$$, '^ERR 42501$', '^[0-9]+$'),
  (149, 'my_expiring_qualifications',  $$(select count(*) from public.my_expiring_qualifications(pg_temp.id('org_a')))$$, '^0$', '^[0-9]+$'),
  -- Slice 7c (20261222000300): the org admin is a documents admin (the Phase 7c rows: document doc_a of A1, version docv_a).
  -- finish and open at aal2: allowed, then 22023 (no file is in Storage).
  (150, 'create_document',             $$public.create_document(pg_temp.id('org_a'), pg_temp.id('loc_a1'), (select c.id from public.document_categories c where c.organization_id = pg_temp.id('org_a') and c.key = 'policy'), 'Matrix doc', null, 'everyone', null, gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (151, 'update_document',             $$public.update_document(pg_temp.id('doc_a'), (select c.id from public.document_categories c where c.organization_id = pg_temp.id('org_a') and c.key = 'safety'), 'Pool safety plan a', null, 'everyone', date '2030-02-28')$$, '^ERR 42501$', '^$'),
  (152, 'archive_document',            $$public.archive_document((select d.id from public.documents d where d.title = 'Matrix doc'))$$, '^ERR 42501$', '^$'),
  (153, 'begin_document_version',      $$(select version_id from public.begin_document_version(pg_temp.id('doc_a'), 'plan.pdf', 'application/pdf', 1000, gen_random_uuid()))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (154, 'finish_document_version',     $$public.finish_document_version((select v.id from public.document_versions v where v.status = 'pending' and v.uploaded_by_person_id = pg_temp.id('p_orgadmin_a') limit 1))$$, '^ERR 42501$', '^ERR 22023$'),
  (155, 'open_document_version',       $$(select storage_path from public.open_document_version(pg_temp.id('docv_a')))$$, '^ERR 42501$', '^ERR 22023$'),
  -- Slices 7d and 7e (20261222000400, 20261222000500; renumbered 156+ on merge): reports, the export (audited) and the report email settings (the org
  -- admin is a reports admin everywhere; manager A1 has reports view at A1).
  (156, 'report_checklists',           $$public.report_checklists(pg_temp.id('loc_a1'), current_date - 30, current_date)::text$$, '^ERR 42501$', '^\{"days": \['),
  (157, 'report_incidents',            $$public.report_incidents(pg_temp.id('loc_a1'), current_date - 30, current_date)::text$$, '^ERR 42501$', '^\{"days": \['),
  (158, 'report_accidents',            $$public.report_accidents(pg_temp.id('loc_a1'), current_date - 30, current_date)::text$$, '^ERR 42501$', '^\{"days": \['),
  (159, 'report_daily_log',            $$public.report_daily_log(pg_temp.id('loc_a1'), current_date - 30, current_date)::text$$, '^ERR 42501$', '^\{"days": \['),
  (160, 'report_headcounts',           $$public.report_headcounts(pg_temp.id('loc_a1'), current_date - 30, current_date)::text$$, '^ERR 42501$', '^\{"days": \['),
  (161, 'report_tasks',                $$public.report_tasks(pg_temp.id('loc_a1'), current_date - 30, current_date)::text$$, '^ERR 42501$', '^\{"days": \['),
  (162, 'report_bookings',             $$public.report_bookings(pg_temp.id('loc_a1'), current_date - 30, current_date)::text$$, '^ERR 42501$', '^\{"days": \['),
  (163, 'report_work_orders',          $$public.report_work_orders(pg_temp.id('loc_a1'), current_date - 30, current_date)::text$$, '^ERR 42501$', '^\{"days": \['),
  (164, 'report_time_clock',           $$public.report_time_clock(pg_temp.id('loc_a1'), current_date - 30, current_date)::text$$, '^ERR 42501$', '^\{"days": \['),
  (165, 'report_export',               $$public.report_export(pg_temp.id('loc_a1'), 'checklists', current_date - 30, current_date, 'csv') ->> 'truncated'$$, '^ERR 42501$', '^false$'),
  (166, 'period_report_people',        $$(select count(*) from public.period_report_people(pg_temp.id('loc_a1')))$$, '^ERR 42501$', '^[1-9][0-9]*$'),
  (167, 'set_period_report_recipient', $$public.set_period_report_recipient(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), 'month', true)$$, '^ERR 42501$', '^$'),
  -- Billing (20261223000100): the org admin is a billing admin at organization scope; the billing rows: customer cust_a,
  -- contract con_a, booking bk_a on the partly paid invoice inv_a; bk_mx (below) is a priced booking of cust_a at A1 on
  -- no invoice. The Matrix invoice is made, issued, paid, reversed and voided in turn.
  (168, 'save_billing_settings',       $$public.save_billing_settings(pg_temp.id('org_a'), 'INV', 30, 0)$$, '^ERR 42501$', '^$'),
  (169, 'save_customer',               $$public.save_customer(pg_temp.id('org_a'), 'Matrix customer')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (170, 'archive_customer',            $$public.archive_customer((select c.id from public.customers c where c.name = 'Matrix customer'))$$, '^ERR 42501$', '^$'),
  (171, 'save_rate_card',              $$public.save_rate_card(pg_temp.id('loc_a1'), 'Matrix card', 5000, pg_temp.id('space_a1_lane'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (172, 'archive_rate_card',           $$public.archive_rate_card((select r.id from public.rate_cards r where r.name = 'Matrix card'))$$, '^ERR 42501$', '^$'),
  (173, 'quote_booking',               $$(select count(*) from public.quote_booking(pg_temp.id('bk_a')))$$, '^ERR 42501$', '^1$'),
  (174, 'set_booking_customer',        $$(select count(*) from public.set_booking_customer(pg_temp.id('bk_mx'), pg_temp.id('cust_a')))$$, '^ERR 42501$', '^1$'),
  (175, 'set_series_customer',         $$public.set_series_customer(pg_temp.id('bser_a'), pg_temp.id('cust_a'))$$, '^ERR 42501$', '^0$'),
  (176, 'set_booking_price',           $$(select count(*) from public.set_booking_price(pg_temp.id('bk_mx'), 5000))$$, '^ERR 42501$', '^1$'),
  (177, 'create_manual_invoice',       $$public.create_manual_invoice(pg_temp.id('loc_a1'), pg_temp.id('cust_a'), pg_temp.id('mx_inv_csid'), 'Matrix invoice')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (178, 'add_invoice_line',            $$public.add_invoice_line((select i.id from public.invoices i where i.notes = 'Matrix invoice'), 'Matrix line', 1000, 2500)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (179, 'update_invoice_line',         $$public.update_invoice_line((select l.id from public.invoice_lines l where l.description = 'Matrix line'), 'Matrix line', 2000, 2500)$$, '^ERR 42501$', '^$'),
  (180, 'update_invoice_notes',        $$public.update_invoice_notes((select i.id from public.invoices i where i.notes = 'Matrix invoice'), 'Matrix invoice')$$, '^ERR 42501$', '^$'),
  (181, 'issue_invoice',               $$public.issue_invoice((select i.id from public.invoices i where i.notes = 'Matrix invoice'))$$, '^ERR 42501$', '^INV-[0-9]{4}-[0-9]{4}$'),
  (182, 'record_payment',              $$public.record_payment((select i.id from public.invoices i where i.notes = 'Matrix invoice'), 1000, (now() at time zone 'America/New_York')::date, 'cash', null, pg_temp.id('mx_pay_key'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (183, 'reverse_payment',             $$public.reverse_payment((select p.id from public.payments p where p.client_payment_key = pg_temp.id('mx_pay_key')), 'Matrix reversal')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (184, 'void_invoice',                $$public.void_invoice((select i.id from public.invoices i where i.notes = 'Matrix invoice'), 'Matrix void')$$, '^ERR 42501$', '^$'),
  (185, 'create_invoice_from_bookings', $$public.create_invoice_from_bookings(pg_temp.id('loc_a1'), pg_temp.id('cust_a'), array[pg_temp.id('bk_mx')], pg_temp.id('mx_inv2_csid'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (186, 'remove_invoice_line',         $$public.remove_invoice_line((select l.id from public.invoice_lines l where l.booking_id = pg_temp.id('bk_mx') and l.live))$$, '^ERR 42501$', '^$'),
  (187, 'delete_draft_invoice',        $$public.delete_draft_invoice((select i.id from public.invoices i where i.client_submission_id = pg_temp.id('mx_inv2_csid')))$$, '^ERR 42501$', '^$'),
  (188, 'save_season_contract',        $$public.save_season_contract(pg_temp.id('loc_a1'), pg_temp.id('cust_a'), 'Matrix contract', date '2030-02-01', date '2030-04-30', 7000, 5)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (189, 'activate_season_contract',    $$public.activate_season_contract((select c.id from public.season_contracts c where c.name = 'Matrix contract'))$$, '^ERR 42501$', '^$'),
  (190, 'attach_contract_bookings',    $$public.attach_contract_bookings((select c.id from public.season_contracts c where c.name = 'Matrix contract'), array[pg_temp.id('bk_mx')])$$, '^ERR 42501$', '^\(1,0\)$'),
  (191, 'generate_contract_invoice_now', $$public.generate_contract_invoice_now((select c.id from public.season_contracts c where c.name = 'Matrix contract'))$$, '^ERR 42501$', '^ERR 22023$'),
  (192, 'cancel_season_contract',      $$public.cancel_season_contract((select c.id from public.season_contracts c where c.name = 'Matrix contract'))$$, '^ERR 42501$', '^$'),
  (193, 'invoice_detail',              $$jsonb_typeof(public.invoice_detail(pg_temp.id('inv_a')))$$, '^ERR 42501$', '^object$'),
  (194, 'billing_aging',               $$(select count(*) from public.billing_aging(pg_temp.id('loc_a1')))$$, '^ERR 42501$', '^1$'),
  (195, 'uninvoiced_bookings',         $$(select count(*) from public.uninvoiced_bookings(pg_temp.id('loc_a1')))$$, '^ERR 42501$', '^1$'),
  -- Slice 5e (20261221000300): timesheets, payroll, PINs and kiosks (the org admin is a time_clock admin; staff A1 has a closed
  -- punch tp_m_past in the ended pay period 2026-10-25 to 2026-11-07, inserted below; the Slice 5e rows: kiosk kiosk_a).
  -- confirm_timesheet at aal2: allowed, then 22023 (the org admin has no hours in that period).
  (196, 'time_clock_settings_get',       $$(select pay_period_kind from public.time_clock_settings_get(pg_temp.id('org_a')))$$, '^ERR 42501$', '^biweekly$'),
  (197, 'set_time_clock_settings',       $$public.set_time_clock_settings(pg_temp.id('org_a'), 'biweekly', date '2026-01-04', 0, 2400)$$, '^ERR 42501$', '^$'),
  (198, 'time_clock_location_settings_get', $$(select geo_mode from public.time_clock_location_settings_get(pg_temp.id('loc_a1')))$$, '^ERR 42501$', '^off$'),
  (199, 'set_time_clock_location_settings', $$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'off', 44.0, -93.0, 150, true)$$, '^ERR 42501$', '^$'),
  (200, 'pay_period_for',                $$(select starts_on from public.pay_period_for(pg_temp.id('org_a'), date '2026-10-27'))$$, '^ERR 42501$', '^2026-10-25$'),
  (201, 'pay_periods_near',              $$(select count(*) from public.pay_periods_near(pg_temp.id('org_a'), date '2026-10-27'))$$, '^ERR 42501$', '^[1-9][0-9]*$'),
  (202, 'timesheet_summary',             $$(select count(*) from public.timesheet_summary(pg_temp.id('loc_a1'), date '2026-10-25'))$$, '^ERR 42501$', '^[1-9][0-9]*$'),
  (203, 'timesheet_status',              $$(select status from public.timesheet_status(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-10-25'))$$, '^ERR 42501$', '^open$'),
  (204, 'timesheet_detail',              $$(select count(*) from public.timesheet_detail(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-10-25'))$$, '^ERR 42501$', '^1$'),
  (205, 'my_timesheets',                 $$(select count(*) from public.my_timesheets(date '2026-10-25'))$$, '^0$', '^[0-9]+$'),
  (206, 'confirm_timesheet',             $$public.confirm_timesheet(pg_temp.id('loc_a1'), date '2026-10-25')$$, '^ERR 42501$', '^ERR 22023$'),
  (207, 'approve_timesheet',             $$public.approve_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-10-25')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (208, 'approve_timesheets',            $$(select string_agg(result, ',') from public.approve_timesheets(pg_temp.id('loc_a1'), date '2026-10-25', array[pg_temp.id('p_staff_a1')]))$$, '^ERR 42501$', '^[a-z_]+$'),
  (209, 'reopen_timesheet',              $$public.reopen_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-10-25', 'Matrix reopen')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (210, 'payroll_report',                $$(select count(*) from public.payroll_report(pg_temp.id('org_a'), null, date '2026-10-25'))$$, '^ERR 42501$', '^[1-9][0-9]*$'),
  (211, 'set_my_time_clock_pin',         $$public.set_my_time_clock_pin(pg_temp.id('org_a'), '480213')$$, '^ERR 42501$', '^$'),
  (212, 'my_time_clock_pin',             $$(select has_pin from public.my_time_clock_pin(pg_temp.id('org_a')))$$, '^(ERR 42501|false)$', '^true$'),
  (213, 'clear_time_clock_pin',          $$public.clear_time_clock_pin(pg_temp.id('p_staff_a1'))$$, '^ERR 42501$', '^$'),
  (214, 'time_clock_pin_people',         $$(select count(*) from public.time_clock_pin_people(pg_temp.id('loc_a1')))$$, '^ERR 42501$', '^[1-9][0-9]*$'),
  (215, 'create_time_clock_kiosk',       $$(select kiosk_id from public.create_time_clock_kiosk(pg_temp.id('loc_a1'), 'Matrix kiosk'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (216, 'time_clock_kiosks_list',        $$(select count(*) from public.time_clock_kiosks_list(pg_temp.id('loc_a1')))$$, '^ERR 42501$', '^[1-9][0-9]*$'),
  (217, 'revoke_time_clock_kiosk',       $$public.revoke_time_clock_kiosk(pg_temp.id('kiosk_a'))$$, '^ERR 42501$', '^$'),
  (218, 'unlock_time_clock_kiosk',       $$public.unlock_time_clock_kiosk((select k.id from public.time_clock_kiosks k where k.name = 'Matrix kiosk'))$$, '^ERR 42501$', '^$'),
  -- Lane 10 (schedule imports, 20261224000100): facility_schedule admin (the status banner: view) at the source's location
  (219, 'save_import_source',          $$public.save_import_source(null, pg_temp.id('loc_a1'), 'Matrix file', 'file')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (220, 'set_import_source_secret',    $$public.set_import_source_secret(pg_temp.id('isrc_a'), 'https://calendar.example.com/matrix.ics')$$, '^ERR 42501$', '^$'),
  (221, 'save_import_place_rule',      $$public.save_import_place_rule(null, pg_temp.id('isrc_a'), 'exact', 'Matrix', pg_temp.id('space_imp_a'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (222, 'delete_import_place_rule',    $$public.delete_import_place_rule(coalesce((select r.id from public.schedule_import_place_rules r where r.pattern = 'Matrix'), pg_temp.id('iplr_a')))$$, '^ERR 42501$', '^$'),
  (223, 'save_import_kind_rule',       $$public.save_import_kind_rule(null, pg_temp.id('isrc_a'), 'exact', 'Matrix', 'game')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (224, 'delete_import_kind_rule',     $$public.delete_import_kind_rule(pg_temp.id('iknr_a'))$$, '^ERR 42501$', '^$'),
  (225, 'confirm_import_removal',      $$public.confirm_import_removal(pg_temp.id('isrc_a'), 10)$$, '^ERR 42501$', '^ERR 55000$'),
  (226, 'start_import_run',            $$public.start_import_run(pg_temp.id('isrc_a'), 'manual') ->> 'status'$$, '^ERR 42501$', '^started$'),
  (227, 'import_schedule_status',      $$(select count(*) from public.import_schedule_status(pg_temp.id('loc_a1')))$$, '^ERR 42501$', '^2$'),
  (228, 'set_import_source_status',    $$public.set_import_source_status(pg_temp.id('isrc_a'), 'paused')$$, '^ERR 42501$', '^$'),
  -- Phase 8 (20261225000100): drag moves, public titles, public links (the org admin is a facility_schedule admin; the Phase
  -- 5a rows: booking bk_a in series bser_a, in 2030). move_booking at aal2 gets past the permission check to update_booking's
  -- field rules (22023: 2030 is more than 2 years ahead), like the photo rows above.
  (229, 'move_booking',                 $$public.move_booking(pg_temp.id('bk_a'), pg_temp.id('space_a1'), '2030-01-08 10:00-05', '2030-01-08 11:00-05')$$, '^ERR 42501$', '^ERR 22023$'),
  (230, 'set_booking_public_title',     $$public.set_booking_public_title(pg_temp.id('bk_a'), 'Matrix public')$$, '^ERR 42501$', '^$'),
  (231, 'set_booking_series_public_title', $$public.set_booking_series_public_title(pg_temp.id('bser_a'), 'Matrix public')$$, '^ERR 42501$', '^[0-9]+$'),
  (232, 'issue_public_link',            $$public.issue_public_link(pg_temp.id('loc_a1'), 'feed')$$, '^ERR 42501$', '^[A-Za-z0-9_-]{43}$'),
  (233, 'set_public_link_options',      $$public.set_public_link_options(pg_temp.id('loc_a1'), 'feed', false, 14)$$, '^ERR 42501$', '^$'),
  (234, 'turn_off_public_link',         $$public.turn_off_public_link(pg_temp.id('loc_a1'), 'feed')$$, '^ERR 42501$', '^$'),
  -- Phase 8 (20261225000200): booking requests and the waitlist (the org admin is a facility_schedule admin; the Phase 8 rows:
  -- request breq_a by staff, the waitlist entry bwl_a; pg_temp.req_at(n) is 11:00 local on the Monday n weeks ahead, inside
  -- the pool's Monday hours). 235 and 236 ask, 237 withdraws the second, 238 approves the first, 239 declines staff's request,
  -- 241 waits for the booking 238 made.
  (235, 'request_booking',             $$public.request_booking(pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), 'Matrix request', 'rental', pg_temp.req_at(3), pg_temp.req_at(3) + interval '1 hour', gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (236, 'request_booking',             $$public.request_booking(pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), 'Matrix request 2', 'rental', pg_temp.req_at(4), pg_temp.req_at(4) + interval '1 hour', gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (237, 'withdraw_booking_request',    $$public.withdraw_booking_request((select r.id from public.booking_requests r where r.title = 'Matrix request 2'))$$, '^ERR 42501$', '^$'),
  (238, 'approve_booking_request',     $$public.approve_booking_request((select r.id from public.booking_requests r where r.title = 'Matrix request'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (239, 'decline_booking_request',     $$public.decline_booking_request(pg_temp.id('breq_a'), 'Pool closed for a meet')$$, '^ERR 42501$', '^$'),
  (240, 'booking_request_contact',     $$(select count(*) from public.booking_request_contact(pg_temp.id('breq_a')))$$, '^ERR 42501$', '^1$'),
  (241, 'join_booking_waitlist',       $$public.join_booking_waitlist(pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), pg_temp.req_at(3), pg_temp.req_at(3) + interval '1 hour', gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (242, 'leave_booking_waitlist',      $$public.leave_booking_waitlist((select w.id from public.booking_waitlist_entries w where w.person_id = pg_temp.id('p_orgadmin_a')))$$, '^ERR 42501$', '^$'),
  -- Phase 11 (20261225000300): readings (the org admin is a readings admin at A1; the Phase 11 rows: reading type rt_a)
  (243, 'save_reading_type',           $$public.save_reading_type(pg_temp.id('loc_a1'), 'Matrix reading', 'ppm', 1, 3, 1, 'none', null, null, null, null, null, 30)$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (244, 'set_reading_type_status',     $$public.set_reading_type_status((select t.id from public.reading_types t where t.name = 'Matrix reading'), 'draft')$$, '^ERR 42501$', '^$'),
  (245, 'archive_reading_type',        $$public.archive_reading_type((select t.id from public.reading_types t where t.name = 'Matrix reading'))$$, '^ERR 42501$', '^$'),
  (246, 'apply_starter_reading_types', $$public.apply_starter_reading_types(pg_temp.id('loc_a1'), array['food_cooler'])$$, '^ERR 42501$', '^\{[0-9a-f-]{36}\}$'),
  (247, 'record_reading',              $$public.record_reading(pg_temp.id('rt_a'), 5, gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (248, 'readings_day',                $$(select count(*) from public.readings_day(pg_temp.id('loc_a1'), current_date))$$, '^ERR 42501$', '^[0-9]+$'),
  (249, 'missed_logs_day',             $$(select count(*) from public.missed_logs_day(pg_temp.id('loc_a1'), current_date))$$, '^ERR 42501$', '^[0-9]+$'),
  -- Staffing areas (20261226000100): clearing the space of the published shift shift_a1 (staff_schedule edit)
  (250, 'set_shift_space',             $$public.set_shift_space(pg_temp.id('shift_a1'), null)$$, '^ERR 42501$', '^$'),
  -- Staffing areas on templates (20261226000200): clearing the area of a template line (staff_schedule edit)
  (251, 'set_shift_template_item_space', $$public.set_shift_template_item_space(pg_temp.id('stpl_item_m2'), null)$$, '^ERR 42501$', '^$'),
  -- Staff calendar sync (20261227000100): the caller's own shift feed
  (252, 'issue_my_shift_feed',          $$public.issue_my_shift_feed(pg_temp.id('org_a'))$$, '^ERR 42501$', '^[A-Za-z0-9_-]{43}$'),
  (253, 'turn_off_my_shift_feed',       $$public.turn_off_my_shift_feed(pg_temp.id('org_a'))$$, '^ERR 42501$', '^$'),
  -- Payroll file (20261227000200)
  (254, 'payroll_export',               $$public.payroll_export(pg_temp.id('org_a'), null, date '2026-10-25', 'people', 'csv')$$, '^ERR 42501$', '"left_out"'),
  -- Push to other locations (20261227000300), as previews
  (255, 'push_form',                    $$(select string_agg(x.outcome, ',') from public.push_form(pg_temp.id('ft_a'), array[pg_temp.id('loc_a2')], false) x)$$, '^ERR 42501$', '^(new|ERR 22023)$'),   -- 22023: a row above archived the form
  (256, 'push_workflow_rule',           $$(select string_agg(x.outcome, ',') from public.push_workflow_rule(pg_temp.id('rule_a'), array[pg_temp.id('loc_a2')], false) x)$$, '^ERR 42501$', 'new'),
  -- Phase 15 (20261227000400 to 000600). An organization admin at aal2 cannot make a customer: that is for platform admins (980).
  (257, 'record_lost_item', $$public.record_lost_item(pg_temp.id('loc_a1'), 'keys', 'Matrix keys', gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (258, 'update_lost_item', $$public.update_lost_item(pg_temp.id('li_a'), 'bag', 'Blue backpack')$$, '^ERR 42501$', '^$'),
  (259, 'return_lost_item', $$public.return_lost_item(pg_temp.id('li_a'), 'Matrix guest')$$, '^ERR 42501$', '^$'),
  (260, 'reopen_lost_item', $$public.reopen_lost_item(pg_temp.id('li_a'))$$, '^ERR 42501$', '^$'),
  (261, 'dispose_lost_item', $$public.dispose_lost_item(pg_temp.id('li_a'), 'police')$$, '^ERR 42501$', '^$'),
  (262, 'set_lost_found_settings', $$public.set_lost_found_settings(pg_temp.id('loc_a1'), 14)$$, '^ERR 42501$', '^$'),
  (263, 'lost_item_details', $$(select count(*) from public.lost_item_details(pg_temp.id('li_a')))$$, '^ERR 42501$', '^1$'),
  (264, 'set_asset_lending', $$public.set_asset_lending(pg_temp.id('lend_a'), true, 60)$$, '^ERR 42501$', '^$'),
  (265, 'checkout_desk', $$(select count(*) from public.checkout_desk(pg_temp.id('loc_a1')))$$, '^ERR 42501$', '^1$'),
  (266, 'extend_checkout', $$public.extend_checkout(pg_temp.id('co_a'), now() + interval '2 hours')$$, '^ERR 42501$', '^$'),
  (267, 'return_asset', $$public.return_asset(pg_temp.id('co_a'))$$, '^ERR 42501$', '^$'),
  (268, 'check_out_asset', $$public.check_out_asset(pg_temp.id('lend_a'), 'guest', 'Matrix guest', gen_random_uuid())$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (269, 'save_reminder', $$public.save_reminder(pg_temp.id('loc_a1'), 'Matrix reminder', 'everyone', 'weekly', time '09:00', '{1}')$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (270, 'set_reminder_status', $$public.set_reminder_status(pg_temp.id('rem_a'), 'paused')$$, '^ERR 42501$', '^$'),
  (271, 'create_customer_organization', $$(select count(*) from public.create_customer_organization('Matrix org', 'Main', 'America/New_York', 'Ann', 'Admin', 'ann@test.invalid'))$$, '^ERR 42501$', '^ERR 42501$'),
  (273, 'lending_list', $$(select count(*) > 0 from public.lending_list(pg_temp.id('loc_a1')))$$, '^ERR 42501$', '^true$'),
  (272, 'apply_quick_setup', $$(select sum(x.added) from public.apply_quick_setup(pg_temp.id('loc_a1'), '{"positions": ["Matrix position"]}') x)$$, '^ERR 42501$', '^1$'),
  -- RinkReports add-on (20261228000100; the rink link rows: active link rl_a at A1). The org admin is a rink_modules admin at
  -- organization scope; the add-on switch is for platform admins only (995). Linking, passes and the health read need
  -- the admin tier's two-step sign-in; signing out of rink sessions only needs a signed-in person.
  (274, 'set_rink_addon',             $$public.set_rink_addon(pg_temp.id('org_a'), true)$$, '^ERR 42501$', '^ERR 42501$'),
  (275, 'can_link_rink',              $$public.can_link_rink(pg_temp.id('loc_a2'))$$, '^false$', '^true$'),
  (276, 'rink_link_health',           $$(select count(*) from public.rink_link_health(pg_temp.id('org_a')))$$, '^0$', '^1$'),
  (277, 'start_rink_link',            $$public.start_rink_link(pg_temp.id('rl_mx'), pg_temp.id('loc_a2'), 'rink-mx', 'Matrix rink', rpad('mxsend', 43, 'q'), rpad('mxcheck', 43, 'r'))$$, '^ERR 42501$', '^[0-9a-f-]{36}$'),
  (278, 'set_rink_alert_work_orders', $$public.set_rink_alert_work_orders(pg_temp.id('rl_mx'), '{alarm}')$$, '^ERR 42501$', '^$'),
  (279, 'end_rink_link',              $$public.end_rink_link(pg_temp.id('rl_mx'))$$, '^ERR 42501$', '^$'),
  (280, 'issue_rink_pass',            $$public.issue_rink_pass(pg_temp.id('rl_a'), 'ice_operations', 'matrix-nonce-0123456789ab')$$, '^ERR 42501$', '^[A-Za-z0-9_-]{43}$'),
  (281, 'end_my_rink_sessions',       $$public.end_my_rink_sessions()$$, '^$', '^$');
-- bk_mx: a booking of the lane at A1 (far future) with a charge for cust_a and a price by hand, on no invoice (owner rights).
insert into public.bookings (id, organization_id, location_id, space_id, title, kind, start_at, end_at, created_by_person_id,
                             client_submission_id)
values (pg_temp.id('bk_mx'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), 'Billing matrix', 'rental',
        '2030-02-05 18:00-05', '2030-02-05 19:00-05', pg_temp.id('p_orgadmin_a'), pg_temp.id('bk_mx_csid'));
insert into public.booking_charges (organization_id, location_id, booking_id, customer_id, amount_cents, price_source, priced_at)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('bk_mx'), pg_temp.id('cust_a'), 5000, 'manual', now());
insert into public.time_punches (id, organization_id, location_id, person_id, clock_in_at, clock_out_at, break_minutes, source, client_submission_id)
values (pg_temp.id('tp_m_past'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), timestamptz '2026-10-27 09:00-04',
        timestamptz '2026-10-27 13:00-04', 0, 'app', gen_random_uuid());
insert into public.time_punches (id, organization_id, location_id, person_id, clock_in_at, source, client_submission_id)
values (pg_temp.id('tp_oa_open'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_orgadmin_a'), now() - interval '1 hour', 'app', gen_random_uuid());

-- Every function a signed-in user can call through /rpc is in the table above (a new one must be added on purpose).
select is((select coalesce(string_agg(p.proname, ', ' order by p.proname), '') from pg_proc p
           where p.pronamespace = 'public'::regnamespace and p.prosecdef and has_function_privilege('authenticated', p.oid, 'execute')
             and p.proname not in (select fn from cases)),
  '', 'every authenticated-callable function is covered by the aal1/aal2 matrix');
select is((select coalesce(string_agg(c.fn, ', '), '') from cases c
           where not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = c.fn
                             and has_function_privilege('authenticated', p.oid, 'execute'))),
  '', 'the aal1/aal2 matrix has no stale entries');

select pg_temp.act_as('u_orgadmin_a', 'aal1');
select matches(pg_temp.val(c.expr), c.e1, 'org admin A at aal1: ' || c.fn || ' -> ' || c.e1)
  from (select * from cases order by n offset 0) c;
select pg_temp.act_as('postgres');
-- No call at aal1 changed anything (the same notification is still unread, the task untouched).
select is((select count(*) from public.notifications where id in (pg_temp.id('notif_oa1'), pg_temp.id('notif_oa2')) and read_at is null), 2::bigint, 'the aal1 attempts marked nothing read');
select is((select status from public.tasks where id = pg_temp.id('task_a')), 'open', 'the aal1 attempts left the task open');
select is((select status from public.notices where id = pg_temp.id('notice_a')), 'draft', 'the aal1 attempts left the notice a draft');
select is((select status from public.outbox_events where id = pg_temp.id('ev_a')), 'dead', 'the aal1 attempts left the dead event dead');
select is((select count(*) from public.people where organization_id = pg_temp.id('org_a') and first_name = 'Nia'), 0::bigint, 'the aal1 attempts created no person');
-- (cancel_shift_swap, cancel_time_off and cancel_shift_claim are refused at aal1 like everything else: 20261113000200 M5 made them
-- require real membership under the MFA rules; they are rows 53, 59 and 64 of the matrix.)
select pg_temp.act_as('postgres');

select pg_temp.act_as('u_orgadmin_a', 'aal2');
select matches(pg_temp.val(c.expr), c.e2, 'twin, org admin A at aal2: ' || c.fn || ' -> ' || c.e2)
  from (select * from cases order by n offset 0) c;

-- Platform admin: same story for the platform shortcut.
select pg_temp.act_as('u_platform', 'aal1');
select is(pg_temp.val('public.is_platform_admin()'), 'false', 'platform admin at aal1: is_platform_admin() is false');
select is(pg_temp.val($$public.has_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks', 'view')$$), 'false', 'platform admin at aal1: no permission anywhere');
select is(pg_temp.val($$public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks')$$), 'none', 'platform admin at aal1: effective permission is none');
select is(pg_temp.val($$public.create_task(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Platform task')$$), 'ERR 42501', 'platform admin at aal1: cannot create a task');
select is(pg_temp.val($$public.retry_dead_outbox_event(pg_temp.id('ev_a'))$$), 'ERR 42501', 'platform admin at aal1: cannot retry a dead event');
select is(pg_temp.val($$public.publish_notice(pg_temp.id('notice_a'))$$), 'ERR 42501', 'platform admin at aal1: cannot publish a notice');
select pg_temp.act_as('u_platform', 'aal2');
select is(pg_temp.val('public.is_platform_admin()'), 'true', 'twin, platform admin at aal2: is_platform_admin() is true');
select is(pg_temp.val($$public.effective_permission(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'tasks')$$), 'admin', 'twin, platform admin at aal2: effective permission is admin');
select matches(pg_temp.val($$public.create_task(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Platform task')$$), '^[0-9a-f-]{36}$', 'twin, platform admin at aal2: can create a task');

-- The same org admin at aal1 cannot reach what only the admin tier can see, at aal2 can: audit log and people.
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.cnt('audit_log'), 0::bigint, 'org admin A at aal1 reads no audit log rows');
select pg_temp.act_as('u_orgadmin_a', 'aal2');
select cmp_ok(pg_temp.cnt('audit_log'), '>', 0::bigint, 'twin: org admin A at aal2 reads audit log rows');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
