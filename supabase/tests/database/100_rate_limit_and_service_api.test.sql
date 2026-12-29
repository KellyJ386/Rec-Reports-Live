-- Phase 2 / auth hardening: consume_rate_limit (service_role only; fixed window; keys stored only as an HMAC),
-- the invite pre-check can_manage_person_account (full truth table), and the guard that every function
-- documented as service_role-only is out of reach for authenticated and anon and refuses a caller that
-- carries a user JWT.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(638);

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


create function pg_temp.val(p_expr text) returns text language plpgsql as $$
declare v text;
begin
  execute 'select (' || p_expr || ')::text' into v;
  return coalesce(v, 'null');
exception when others then return 'ERR ' || sqlstate;
end $$;
grant execute on function pg_temp.val(text) to public;

-- ===========================================================================
-- consume_rate_limit
-- ===========================================================================
select pg_temp.act_as('service_role');
select is(pg_temp.val($$public.consume_rate_limit('signin', 'Victim@Example.com', 3, 60)$$), 'true', 'rate limit: call 1 of 3 is allowed');
select is(pg_temp.val($$public.consume_rate_limit('signin', 'victim@example.com', 3, 60)$$), 'true', 'rate limit: call 2 of 3 is allowed (the key is case-insensitive)');
select is(pg_temp.val($$public.consume_rate_limit('signin', '  victim@example.com  ', 3, 60)$$), 'true', 'rate limit: call 3 of 3 is allowed (the key is trimmed)');
select is(pg_temp.val($$public.consume_rate_limit('signin', 'victim@example.com', 3, 60)$$), 'false', 'rate limit: call 4 is refused');
select is(pg_temp.val($$public.consume_rate_limit('signin', 'victim@example.com', 3, 60)$$), 'false', 'rate limit: call 5 is still refused');
select is(pg_temp.val($$public.consume_rate_limit('signin', 'other@example.com', 3, 60)$$), 'true', 'rate limit: another key has its own count');
select is(pg_temp.val($$public.consume_rate_limit('reset', 'victim@example.com', 3, 60)$$), 'true', 'rate limit: another bucket has its own count');
select is(pg_temp.val($$public.consume_rate_limit('signin', 'victim@example.com', 4, 60)$$), 'false', 'rate limit: a different max on the same key and window sees the same 5 hits, so 4 is still exceeded');
select is(pg_temp.val($$public.consume_rate_limit('onceonly', 'k', 1, 60)$$), 'true', 'rate limit: a limit of 1 allows the first hit');
select is(pg_temp.val($$public.consume_rate_limit('onceonly', 'k', 1, 60)$$), 'false', 'rate limit: and refuses the second');
select pg_temp.act_as('postgres');
select is((select hits from private.rate_limit_counters where bucket = 'signin' and key_hash = extensions.hmac(convert_to('signin', 'UTF8') || '\x00'::bytea || convert_to('victim@example.com', 'UTF8'), (select secret from private.rate_limit_secret), 'sha256')),
  6, 'rate limit: the counter holds every hit (6) under the HMAC of bucket + 0x00 + lower(trim(key))');
select is((select count(*) from private.rate_limit_counters where bucket = 'signin'), 2::bigint, 'rate limit: one row per key per window (two keys in signin)');
select ok((select bool_and(window_start <= now() and now() < window_end and window_end - window_start = interval '60 seconds') from private.rate_limit_counters where bucket = 'signin'),
  'rate limit: the window is the 60-second fixed window containing now');
select ok((select bool_and(window_start = to_timestamp(floor(extract(epoch from window_start) / 60) * 60)) from private.rate_limit_counters where bucket = 'signin'),
  'rate limit: windows are aligned to multiples of the window length');
-- no plain key anywhere
select is((select count(*) from private.rate_limit_counters c where c::text ilike '%victim%' or c::text ilike '%example.com%' or c::text ilike '%other@%'), 0::bigint,
  'rate limit: no counter row contains the key in clear');
select is((select count(*) from private.rate_limit_secret s where s::text ilike '%victim%'), 0::bigint, 'rate limit: the secret row does not contain the key either');
select is((select count(*) from private.rate_limit_counters where octet_length(key_hash) <> 32), 0::bigint, 'rate limit: every stored hash is 32 bytes (SHA-256)');
select is((select octet_length(secret) from private.rate_limit_secret), 32, 'rate limit: the per-database secret is 32 bytes');
select is((select count(*) from private.rate_limit_secret), 1::bigint, 'rate limit: exactly one secret row');
select is((select count(distinct key_hash) from private.rate_limit_counters where bucket in ('signin', 'reset')), 3::bigint,
  'rate limit: the same key in two buckets hashes differently (3 distinct hashes for 3 bucket/key pairs)');
select is((select count(*) from private.rate_limit_counters where key_hash = convert_to('victim@example.com', 'UTF8')), 0::bigint, 'rate limit: the hash is not just the key bytes');
-- an expired window starts again at 1, and the old row of that key is removed
update private.rate_limit_counters set window_start = window_start - interval '1 hour', window_end = window_end - interval '1 hour'
  where bucket = 'signin';
select pg_temp.act_as('service_role');
select is(pg_temp.val($$public.consume_rate_limit('signin', 'victim@example.com', 3, 60)$$), 'true', 'rate limit: after the window ended the key is allowed again');
select pg_temp.act_as('postgres');
select is((select count(*) from private.rate_limit_counters where bucket = 'signin' and key_hash = extensions.hmac(convert_to('signin', 'UTF8') || '\x00'::bytea || convert_to('victim@example.com', 'UTF8'), (select secret from private.rate_limit_secret), 'sha256')),
  1::bigint, 'rate limit: the expired row of that key was dropped, one fresh row remains');
select is((select hits from private.rate_limit_counters where bucket = 'signin' and window_end > now() and key_hash = extensions.hmac(convert_to('signin', 'UTF8') || '\x00'::bytea || convert_to('victim@example.com', 'UTF8'), (select secret from private.rate_limit_secret), 'sha256')),
  1, 'rate limit: the fresh window counts from 1');
select is((select count(*) from private.rate_limit_counters where bucket = 'signin' and window_end <= now()), 1::bigint,
  'rate limit: another key''s expired row is left for the purge job (consume only cleans its own key)');
-- purge
select pg_temp.act_as('service_role');
select is(pg_temp.val($$private.purge_rate_limit_counters()$$), '1', 'purge: removes the one expired row and returns 1');
select is(pg_temp.val($$private.purge_rate_limit_counters()$$), '0', 'purge: a second run removes nothing');
select pg_temp.act_as('postgres');
select is((select count(*) from private.rate_limit_counters where window_end > now()), 3::bigint, 'purge: live windows were kept (3 live counters)');
-- validation (the same refusal shape for every bad input)
select pg_temp.act_as('service_role');
select is(pg_temp.val($$public.consume_rate_limit('Signin', 'k', 3, 60)$$), 'ERR 22023', 'validation: bucket with an uppercase letter is refused');
select is(pg_temp.val($$public.consume_rate_limit('', 'k', 3, 60)$$), 'ERR 22023', 'validation: empty bucket is refused');
select is(pg_temp.val($$public.consume_rate_limit(null, 'k', 3, 60)$$), 'ERR 22023', 'validation: null bucket is refused');
select is(pg_temp.val($$public.consume_rate_limit('1abc', 'k', 3, 60)$$), 'ERR 22023', 'validation: bucket starting with a digit is refused');
select is(pg_temp.val($$public.consume_rate_limit('a b', 'k', 3, 60)$$), 'ERR 22023', 'validation: bucket with a space is refused');
select is(pg_temp.val($$public.consume_rate_limit(repeat('a', 64), 'k', 3, 60)$$), 'ERR 22023', 'validation: bucket of 64 characters is refused');
select is(pg_temp.val($$public.consume_rate_limit(repeat('a', 63), 'k', 3, 60)$$), 'true', 'validation: twin, a 63-character bucket is accepted');
select is(pg_temp.val($$public.consume_rate_limit('a:b.c_d-e', 'k', 3, 60)$$), 'true', 'validation: twin, a bucket with : . _ - is accepted');
select is(pg_temp.val($$public.consume_rate_limit('b', null, 3, 60)$$), 'ERR 22023', 'validation: null key is refused');
select is(pg_temp.val($$public.consume_rate_limit('b', '', 3, 60)$$), 'ERR 22023', 'validation: empty key is refused');
select is(pg_temp.val($$public.consume_rate_limit('b', '   ', 3, 60)$$), 'ERR 22023', 'validation: blank key is refused');
select is(pg_temp.val($$public.consume_rate_limit('b', repeat('k', 513), 3, 60)$$), 'ERR 22023', 'validation: a 513-character key is refused');
select is(pg_temp.val($$public.consume_rate_limit('b', repeat('k', 512), 3, 60)$$), 'true', 'validation: twin, a 512-character key is accepted');
select is(pg_temp.val($$public.consume_rate_limit('b', 'k', 0, 60)$$), 'ERR 22023', 'validation: max 0 is refused');
select is(pg_temp.val($$public.consume_rate_limit('b', 'k', null, 60)$$), 'ERR 22023', 'validation: null max is refused');
select is(pg_temp.val($$public.consume_rate_limit('b', 'k', 1000001, 60)$$), 'ERR 22023', 'validation: max above one million is refused');
select is(pg_temp.val($$public.consume_rate_limit('b', 'k', 3, 0)$$), 'ERR 22023', 'validation: window of 0 seconds is refused');
select is(pg_temp.val($$public.consume_rate_limit('b', 'k', 3, null)$$), 'ERR 22023', 'validation: null window is refused');
select is(pg_temp.val($$public.consume_rate_limit('b', 'k', 3, 86401)$$), 'ERR 22023', 'validation: window above one day is refused');
select is(pg_temp.val($$public.consume_rate_limit('b2', 'k', 3, 86400)$$), 'true', 'validation: twin, a window of exactly one day is accepted');
-- nobody but service_role (the grant is the only control: the function does not look at auth.uid())
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.val($$public.consume_rate_limit('x', 'k', 3, 60)$$), 'ERR 42501', 'deny: an org admin (authenticated) cannot call consume_rate_limit');
select is(pg_temp.val($$private.purge_rate_limit_counters()$$), 'ERR 42501', 'deny: an org admin cannot run the purge');
select pg_temp.act_as('u_platform');
select is(pg_temp.val($$public.consume_rate_limit('x', 'k', 3, 60)$$), 'ERR 42501', 'deny: a platform admin cannot call consume_rate_limit');
select pg_temp.act_as('anon');
select is(pg_temp.val($$public.consume_rate_limit('x', 'k', 3, 60)$$), 'ERR 42501', 'deny: anon cannot call consume_rate_limit');
select is(pg_temp.val($$private.purge_rate_limit_counters()$$), 'ERR 42501', 'deny: anon cannot run the purge');
-- the tables themselves: no role reads or writes them
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.try('select * from private.rate_limit_counters'), '42501', 'deny: authenticated cannot read the counters');
select is(pg_temp.try('select * from private.rate_limit_secret'), '42501', 'deny: authenticated cannot read the HMAC secret');
select pg_temp.act_as('anon');
select is(pg_temp.try('select * from private.rate_limit_counters'), '42501', 'deny: anon cannot read the counters');
select is(pg_temp.try('select * from private.rate_limit_secret'), '42501', 'deny: anon cannot read the HMAC secret');
select pg_temp.act_as('service_role');
select is(pg_temp.try('select * from private.rate_limit_counters'), '42501', 'deny: not even service_role reads the counters directly (only the functions do)');
select is(pg_temp.try('select * from private.rate_limit_secret'), '42501', 'deny: not even service_role reads the HMAC secret');
select is(pg_temp.try('insert into private.rate_limit_counters (bucket, key_hash, window_start, window_end) values (''x'', ''\x00'', now(), now())'), '42501', 'deny: service_role cannot write counters directly');
select is(pg_temp.try('delete from private.rate_limit_counters'), '42501', 'deny: service_role cannot delete counters directly');
select pg_temp.act_as('postgres');
select ok((select bool_and(c.relrowsecurity) from pg_class c where c.relnamespace = 'private'::regnamespace and c.relname in ('rate_limit_counters', 'rate_limit_secret')),
  'both rate limit tables have RLS on');
select is((select count(*) from pg_policy p join pg_class c on c.oid = p.polrelid where c.relnamespace = 'private'::regnamespace and c.relname in ('rate_limit_counters', 'rate_limit_secret')), 0::bigint,
  'and no policy at all (deny by default)');
select is((select count(*) from public.audit_log where table_name like 'rate_limit%'), 0::bigint, 'the rate limit tables are not audited (no hashes copied into audit_log)');

-- ===========================================================================
-- can_manage_person_account: full truth table (aal2). Rows: person; columns: actor.
-- ===========================================================================
insert into public.people (id, organization_id, first_name, last_name, archived_at) values (pg_temp.id('p_archived_a'), pg_temp.id('org_a'), 'Ari', 'Archived', now());
insert into public.people (id, organization_id, first_name, last_name) values
  (pg_temp.id('p_noacct_staff_a1'),    pg_temp.id('org_a'), 'N', 'StaffA1'),
  (pg_temp.id('p_noacct_mgr_a1'),      pg_temp.id('org_a'), 'N', 'MgrA1'),
  (pg_temp.id('p_noacct_locadmin_a1'), pg_temp.id('org_a'), 'N', 'LocAdminA1'),
  (pg_temp.id('p_noacct_orgadmin_a'),  pg_temp.id('org_a'), 'N', 'OrgAdminA'),
  (pg_temp.id('p_noacct_staff_a2'),    pg_temp.id('org_a'), 'N', 'StaffA2');
insert into public.role_assignments (organization_id, person_id, role_id, location_id) values
  (pg_temp.id('org_a'), pg_temp.id('p_noacct_staff_a1'),    pg_temp.sys_role('staff'),   pg_temp.id('loc_a1')),
  (pg_temp.id('org_a'), pg_temp.id('p_noacct_mgr_a1'),      pg_temp.sys_role('manager'), pg_temp.id('loc_a1')),
  (pg_temp.id('org_a'), pg_temp.id('p_noacct_locadmin_a1'), pg_temp.sys_role('admin'),   pg_temp.id('loc_a1')),
  (pg_temp.id('org_a'), pg_temp.id('p_noacct_orgadmin_a'),  pg_temp.sys_role('admin'),   null),
  (pg_temp.id('org_a'), pg_temp.id('p_noacct_staff_a2'),    pg_temp.sys_role('staff'),   pg_temp.id('loc_a2'));

-- expected: 'org admin A, location admin A1, manager A1, staff A1, org admin B, platform, no account, disabled' as t/f
create temp table can_cases (subj text, expected text[]);
grant all on can_cases to public;
insert into can_cases values
  ('p_unassigned_a',       array['t','f','f','f','f','t','f','f']),  -- no login, no assignment: only org-wide admins and platform see them
  ('p_noacct_staff_a1',    array['t','t','f','f','f','t','f','f']),  -- staff at A1: org admin and A1 admin
  ('p_noacct_staff_a2',    array['t','f','f','f','f','t','f','f']),  -- staff at A2: only the org admin (A1 admin cannot reach A2)
  ('p_noacct_mgr_a1',      array['t','t','f','f','f','t','f','f']),  -- manager at A1: admin above manager
  ('p_noacct_locadmin_a1', array['t','f','f','f','f','t','f','f']),  -- admin at A1 (80): the A1 admin is not strictly above; the org admin (90) is
  ('p_noacct_orgadmin_a',  array['f','f','f','f','f','t','f','f']),  -- org admin (90): nobody but the platform is above
  ('p_archived_a',         array['f','f','f','f','f','f','f','f']),  -- archived: nobody
  ('p_staff_a1',           array['f','f','f','f','f','f','f','f']),  -- already has a login: nobody
  ('p_orgadmin_a',         array['f','f','f','f','f','f','f','f']);  -- already has a login (and is the actor themselves)
create temp table can_actors (n int, who text);
insert into can_actors values (1, 'u_orgadmin_a'), (2, 'u_locadmin_a1'), (3, 'u_manager_a1'), (4, 'u_staff_a1'), (5, 'u_orgadmin_b'), (6, 'u_platform'), (7, 'u_noaccount'), (8, 'u_disabled_a');
grant all on can_actors to public;
create temp table can_got (subj text, who text, got text);
grant all on can_got to public;
do $$
declare w record;
begin
  for w in select who from can_actors order by n loop
    perform pg_temp.act_as(w.who);
    insert into can_got select c.subj, w.who, public.can_manage_person_account(pg_temp.id('org_a'), pg_temp.id(c.subj))::text from can_cases c;
  end loop;
  perform pg_temp.act_as('postgres');
end $$;
select is((select left(g.got, 1) from can_got g where g.subj = c.subj and g.who = a.who), c.expected[a.n],
  'can_manage_person_account(' || c.subj || ') as ' || a.who || ' = ' || c.expected[a.n])
from can_cases c cross join can_actors a order by c.subj, a.n;

-- other shapes
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.val($$public.can_manage_person_account(pg_temp.id('org_b'), pg_temp.id('p_unassigned_a'))$$), 'false', 'can_manage_person_account: the right person with the wrong organization -> false');
select is(pg_temp.val($$public.can_manage_person_account(pg_temp.id('org_b'), pg_temp.id('p_orgadmin_b'))$$), 'false', 'can_manage_person_account: another organization''s person -> false (no error, nothing revealed)');
select is(pg_temp.val($$public.can_manage_person_account(null, pg_temp.id('p_unassigned_a'))$$), 'false', 'can_manage_person_account: null organization -> false');
select is(pg_temp.val($$public.can_manage_person_account(pg_temp.id('org_a'), null)$$), 'false', 'can_manage_person_account: null person -> false');
select is(pg_temp.val($$public.can_manage_person_account(pg_temp.id('org_a'), gen_random_uuid())$$), 'false', 'can_manage_person_account: an unknown person -> false');
select is(pg_temp.val($$public.can_manage_person_account(gen_random_uuid(), gen_random_uuid())$$), 'false', 'can_manage_person_account: an unknown organization -> false');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.val($$public.can_manage_person_account(pg_temp.id('org_a'), pg_temp.id('p_unassigned_a'))$$), 'false', 'can_manage_person_account: the org admin at aal1 -> false');
select pg_temp.act_as('u_orgadmin_a', 'aal2');
select is(pg_temp.val($$public.can_manage_person_account(pg_temp.id('org_a'), pg_temp.id('p_unassigned_a'))$$), 'true', 'can_manage_person_account: twin, the org admin at aal2 -> true');
select pg_temp.act_as('anon');
select is(pg_temp.val($$public.can_manage_person_account(pg_temp.id('org_a'), pg_temp.id('p_unassigned_a'))$$), 'ERR 42501', 'can_manage_person_account: anon cannot call it');
select pg_temp.act_as('service_role');
select is(pg_temp.val($$public.can_manage_person_account(pg_temp.id('org_a'), pg_temp.id('p_unassigned_a'))$$), 'false', 'can_manage_person_account: the server key with no user -> false (identity comes from auth.uid() only)');
-- once the person has a login the answer flips
select pg_temp.act_as('postgres');
insert into auth.users (id, email) values (pg_temp.id('u_new_login'), 'new-login@test.invalid');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.val($$public.can_manage_person_account(pg_temp.id('org_a'), pg_temp.id('p_unassigned_a'))$$), 'true', 'before the login exists: true');
select pg_temp.act_as('postgres');
insert into public.accounts (organization_id, person_id, user_id) values (pg_temp.id('org_a'), pg_temp.id('p_unassigned_a'), pg_temp.id('u_new_login'));
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.val($$public.can_manage_person_account(pg_temp.id('org_a'), pg_temp.id('p_unassigned_a'))$$), 'false', 'after the login exists: false');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- Service-only functions: out of reach for authenticated and anon, and they refuse a caller carrying a user JWT.
-- (The list is the one in 000_catalog_guards; consume_rate_limit and the purge are covered above: their only control is the grant.)
-- ===========================================================================
-- Fixtures the calls need: a matching event + enabled rule (match_workflow_rules), a pending delivery, a push subscription.
update public.workflow_rules set enabled = true where id = pg_temp.id('rule_a');
insert into public.outbox_events (id, organization_id, location_id, type, entity_table, entity_id, correlation_id, payload)
values (pg_temp.id('ev_book'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'booking.confirmed', 'bookings', pg_temp.id('booking_1'), pg_temp.id('ev_book'), '{"x":"1"}');
insert into public.notification_deliveries (id, organization_id, notification_id, person_id, channel, status)
values (pg_temp.id('del_a_email'), pg_temp.id('org_a'), pg_temp.id('notif_a'), pg_temp.id('p_staff_a1'), 'email', 'pending');
-- 000600 fixtures: a live notice, events about a task and a notice, an overdue event, a pending push delivery
insert into public.notices (id, organization_id, location_id, title, body) values (pg_temp.id('notice_live_a'), pg_temp.id('org_a'), null, 'Live A', 'x');
insert into public.notice_audiences (organization_id, notice_id, location_id) values (pg_temp.id('org_a'), pg_temp.id('notice_live_a'), null);
update public.notices set status = 'published', publish_at = now() - interval '1 hour', published_at = now() - interval '1 hour' where id = pg_temp.id('notice_live_a');
-- 20261210000200 (L3): worker_over_capacity_recipients answers only for a count that is over capacity and not capped, so
-- ev_over points at a real over-capacity count (60 counted, capacity 50).
insert into public.headcounts (id, organization_id, location_id, space_id, counted_at, count, capacity, over_capacity,
                               entered_by_person_id, client_submission_id)
values (pg_temp.id('hc_over_a'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), now(), 60, 50, true,
        pg_temp.id('p_staff_a1'), pg_temp.id('hc_over_csid_a'));
insert into public.maintenance_requests (id, organization_id, location_id, space_id, summary, urgency, reported_by_person_id,
                                         client_submission_id)
values (pg_temp.id('mreq_urg_a'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Pool pump leaking', 'urgent',
        pg_temp.id('p_staff_a1'), pg_temp.id('mreq_urg_csid_a'));
insert into public.time_punches (id, organization_id, location_id, person_id, clock_in_at, source, client_submission_id)
values (pg_temp.id('tp_open_a'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('p_staff_a2'), now() - interval '20 hours', 'app',
        pg_temp.id('tp_open_csid_a'));
insert into public.outbox_events (id, organization_id, location_id, type, entity_table, entity_id, correlation_id, payload) values
  (pg_temp.id('ev_tk'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'task.created', 'tasks', pg_temp.id('task_a'), pg_temp.id('ev_tk'), '{}'),
  (pg_temp.id('ev_nt'), pg_temp.id('org_a'), null, 'notice.published', 'notices', pg_temp.id('notice_live_a'), pg_temp.id('ev_nt'), '{}'),
  (pg_temp.id('ev_od'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'task.overdue', 'tasks', pg_temp.id('task_a'), pg_temp.id('ev_od'), '{}'),
  (pg_temp.id('ev_ms'), pg_temp.id('org_a'), null, 'message.sent', 'messages', pg_temp.id('msg_a'), pg_temp.id('ev_ms'), jsonb_build_object('message_id', pg_temp.id('msg_a'))),
  (pg_temp.id('ev_sh'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'shift.assigned', 'shifts', pg_temp.id('shift_a1'), pg_temp.id('ev_sh'), jsonb_build_object('shift_id', pg_temp.id('shift_a1'), 'person_id', pg_temp.id('p_staff_a1'))),
  (pg_temp.id('ev_acc'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'accident.submitted', 'incidents', pg_temp.id('inc_a'), pg_temp.id('ev_acc'), jsonb_build_object('incident_id', pg_temp.id('inc_a'), 'location_id', pg_temp.id('loc_a1'))),
  (pg_temp.id('ev_hand'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'handoff.posted', 'daily_log_entries', pg_temp.id('dle_a'), pg_temp.id('ev_hand'), jsonb_build_object('entry_id', pg_temp.id('dle_a'), 'location_id', pg_temp.id('loc_a1'))),
  (pg_temp.id('ev_over'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'headcount.over_capacity', 'headcounts', pg_temp.id('hc_over_a'), pg_temp.id('ev_over'), jsonb_build_object('headcount_id', pg_temp.id('hc_over_a'), 'location_id', pg_temp.id('loc_a1'))),
  -- 20261211000100: the coverage gap event of the Phase 5a alert (its event_id is bca_ev_a)
  (pg_temp.id('bca_ev_a'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'booking.coverage_gap', 'bookings', pg_temp.id('bk_a'), pg_temp.id('bca_ev_a'), jsonb_build_object('booking_id', pg_temp.id('bk_a'), 'location_id', pg_temp.id('loc_a1'))),
  -- 20261212000100: an urgent new request (the maintenance admins at A1 are told) and the Phase 5b work order wo_a, owned by staff A1
  (pg_temp.id('ev_mreq'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'maintenance.requested', 'maintenance_requests', pg_temp.id('mreq_urg_a'), pg_temp.id('ev_mreq'), jsonb_build_object('request_id', pg_temp.id('mreq_urg_a'), 'location_id', pg_temp.id('loc_a1'), 'urgency', 'urgent')),
  (pg_temp.id('ev_wo'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'work_order.assigned', 'work_orders', pg_temp.id('wo_a'), pg_temp.id('ev_wo'), jsonb_build_object('work_order_id', pg_temp.id('wo_a'), 'location_id', pg_temp.id('loc_a1'), 'assigned_person_id', pg_temp.id('p_staff_a1'))),
  -- 20261213000100: staff A2 has been clocked in at A2 for 20 hours (they and the time_clock admins at A2 are told)
  (pg_temp.id('ev_tp'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'time_punch.missed_clock_out', 'time_punches', pg_temp.id('tp_open_a'), pg_temp.id('ev_tp'), jsonb_build_object('punch_id', pg_temp.id('tp_open_a'), 'location_id', pg_temp.id('loc_a2'), 'person_id', pg_temp.id('p_staff_a2'))),
  -- 20261222000200: staff A1's Phase 3 qualification (last valid day 2031-01-01) is in its 30-day step (they and the
  -- certifications admins over them are told)
  (pg_temp.id('ev_qx'), pg_temp.id('org_a'), null, 'qualification.expiring', 'person_qualifications',
   (select x.id from public.person_qualifications x where x.person_id = pg_temp.id('p_staff_a1') and x.qualification_id = pg_temp.id('q_a')),
   pg_temp.id('ev_qx'), jsonb_build_object('person_qualification_id', (select x.id from public.person_qualifications x where x.person_id = pg_temp.id('p_staff_a1') and x.qualification_id = pg_temp.id('q_a')),
                                           'person_id', pg_temp.id('p_staff_a1'), 'qualification_id', pg_temp.id('q_a'), 'expires_on', '2031-01-01', 'step', 30)),
  -- 20261222000300: the Phase 7c document doc_a of A1 (last valid day 2030-01-31; the documents admins at A1 are told)
  (pg_temp.id('ev_doc'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'document.expiring', 'documents', pg_temp.id('doc_a'), pg_temp.id('ev_doc'),
   jsonb_build_object('document_id', pg_temp.id('doc_a'), 'location_id', pg_temp.id('loc_a1'), 'expires_on', '2030-01-31', 'step', 30)),
  -- 20261224000100: the A1 league feed failed (the facility_schedule admins at A1 are told)
  (pg_temp.id('ev_imp'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'schedule_import.failed', 'schedule_import_sources', pg_temp.id('isrc_a'), pg_temp.id('ev_imp'), jsonb_build_object('source_id', pg_temp.id('isrc_a'), 'location_id', pg_temp.id('loc_a1'), 'run_id', pg_temp.id('irun_a'), 'status', 'failed')),
  -- 20261225000300: the Phase 11 out-of-range reading rd_a by staff A1 (the readings admins at A1 are told)
  -- 20261227000500: the reminder rem_a was due (everyone at A1 who reads communications is told)
  (pg_temp.id('ev_rem'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'reminder.due', 'reminder_runs', pg_temp.id('remrun_a'), pg_temp.id('ev_rem'), jsonb_build_object('reminder_run_id', pg_temp.id('remrun_a'), 'location_id', pg_temp.id('loc_a1'))),
  (pg_temp.id('ev_rd'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'reading.out_of_range', 'readings', pg_temp.id('rd_a'), pg_temp.id('ev_rd'), jsonb_build_object('reading_id', pg_temp.id('rd_a'), 'reading_type_id', pg_temp.id('rt_a'), 'location_id', pg_temp.id('loc_a1')));
update public.schedule_import_sources set last_status = 'failed', last_error = 'The feed could not be read.', consecutive_failures = 1, alerted_at = now()
where id = pg_temp.id('isrc_a');
-- 20261225000200 (Phase 8): a request event for the Phase 8 request breq_a, and a cancelled booking that overlapped the
-- Phase 8 waitlist entry bwl_a with its booking.cancelled event
insert into public.bookings (id, organization_id, location_id, space_id, title, kind, start_at, end_at, created_by_person_id,
                             client_submission_id, status, cancelled_at)
values (pg_temp.id('bk_wl_cx'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Gone', 'rental',
        '2030-01-08 10:15-05', '2030-01-08 10:45-05', pg_temp.id('p_orgadmin_a'), gen_random_uuid(), 'cancelled', now());
insert into public.outbox_events (id, organization_id, location_id, type, entity_table, entity_id, correlation_id, payload) values
  (pg_temp.id('ev_breq'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'booking_request.submitted', 'booking_requests', pg_temp.id('breq_a'), pg_temp.id('ev_breq'), jsonb_build_object('request_id', pg_temp.id('breq_a'), 'location_id', pg_temp.id('loc_a1'))),
  (pg_temp.id('ev_bkc'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'booking.cancelled', 'bookings', pg_temp.id('bk_wl_cx'), pg_temp.id('ev_bkc'), jsonb_build_object('booking_id', pg_temp.id('bk_wl_cx'), 'location_id', pg_temp.id('loc_a1')));
insert into public.push_subscriptions (organization_id, person_id, endpoint, p256dh, auth_secret) values (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), 'https://fcm.googleapis.com/fcm/send/extra', 'BPextraextraextraextra1', 'extraauth1');
insert into public.notification_deliveries (id, organization_id, notification_id, person_id, channel, status)
values (pg_temp.id('del_a_push'), pg_temp.id('org_a'), pg_temp.id('notif_a'), pg_temp.id('p_staff_a1'), 'push', 'pending');
-- the server key cannot read push_subscriptions since 20261221000100: take the id now, as the owner
create temp table svc_push_id as select id from public.push_subscriptions order by id limit 1;
grant all on svc_push_id to public;
-- 20261222000500: the period_report.due event of org A's run (the org admin, a reports admin at A1, is a recipient)
insert into public.outbox_events (id, organization_id, location_id, type, entity_table, entity_id, correlation_id, payload)
values (pg_temp.id('ev_prr'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'period_report.due', 'period_report_runs', pg_temp.id('prr_a'),
        pg_temp.id('ev_prr'), jsonb_build_object('run_id', pg_temp.id('prr_a'), 'location_id', pg_temp.id('loc_a1'), 'period', 'week',
                                                 'start_date', '2030-01-07', 'end_date', '2030-01-13'));
create temp table svc_calls (n int, fn text, expr text, is_set boolean);
grant all on svc_calls to public;
insert into svc_calls values
  (1,  'claim_outbox_events',            $$(select count(*) from public.claim_outbox_events('w1', 1, 60))$$, true),
  (2,  'complete_outbox_event',          $$public.complete_outbox_event(pg_temp.id('ev_a'), 'w1')$$, false),
  (3,  'fail_outbox_event',              $$public.fail_outbox_event(pg_temp.id('ev_a'), 'w1', 'boom')$$, false),
  (4,  'record_outbox_handler',          $$public.record_outbox_handler(pg_temp.id('ev_a'), 'newhandler')$$, false),
  (5,  'outbox_handlers_done',           $$(select count(*) from public.outbox_handlers_done(pg_temp.id('ev_a')))$$, true),
  (6,  'match_workflow_rules',           $$(select count(*) from public.match_workflow_rules(pg_temp.id('ev_book')))$$, true),
  (7,  'create_task_from_event',         $$public.create_task_from_event(pg_temp.id('ev_book'), pg_temp.id('rule_a'))$$, false),
  (8,  'emit_overdue_task_events',       $$public.emit_overdue_task_events(10)$$, false),
  (9,  'create_notification',            $$public.create_notification(pg_temp.id('ev_book'), pg_temp.id('p_staff_a1'), 'booking.confirmed', 'Hello')$$, false),
  (10, 'notice_audience_person_ids',     $$(select count(*) from public.notice_audience_person_ids(pg_temp.id('notice_live_a')))$$, true),
  (11, 'task_recipient_person_ids',      $$(select count(*) from public.task_recipient_person_ids(pg_temp.id('task_a')))$$, true),
  (12, 'claim_notification_deliveries',  $$(select count(*) from public.claim_notification_deliveries('w1', 5, 60))$$, true),
  (13, 'complete_notification_delivery', $$public.complete_notification_delivery(pg_temp.id('del_a_email'), 'w1')$$, false),
  (14, 'fail_notification_delivery',     $$public.fail_notification_delivery(pg_temp.id('del_a_email'), 'w1', 'boom')$$, false),
  (15, 'skip_notification_delivery',     $$public.skip_notification_delivery(pg_temp.id('del_a_email'), 'w1', 'nothing to send')$$, false),
  (16, 'disable_push_subscription',      $$public.disable_push_subscription((select id from svc_push_id))$$, false),
  (17, 'create_notifications',           $$public.create_notifications(pg_temp.id('ev_book'), array[pg_temp.id('p_staff_a1'), pg_temp.id('p_manager_a1')], 'booking.confirmed', 'Hello all')$$, false),
  (18, 'worker_task_for_event',          $$(select count(*) from public.worker_task_for_event(pg_temp.id('ev_tk')))$$, true),
  (19, 'worker_notice_for_event',        $$(select count(*) from public.worker_notice_for_event(pg_temp.id('ev_nt')))$$, true),
  (20, 'worker_notification_for_delivery', $$(select count(*) from public.worker_notification_for_delivery(pg_temp.id('del_a_email')))$$, true),
  (21, 'worker_email_for_delivery',      $$public.worker_email_for_delivery(pg_temp.id('del_a_email'))$$, false),
  (22, 'worker_push_subscriptions_for_delivery', $$(select count(*) from public.worker_push_subscriptions_for_delivery(pg_temp.id('del_a_push')))$$, true),
  (23, 'release_outbox_event',           $$public.release_outbox_event(pg_temp.id('ev_a'), 'w1')$$, false),
  (24, 'release_notification_delivery',  $$public.release_notification_delivery(pg_temp.id('del_a_email'), 'w1')$$, false),
  (25, 'extend_outbox_lock',             $$public.extend_outbox_lock(pg_temp.id('ev_a'), 'w1', 60)$$, false),
  (26, 'escalate_overdue_task',          $$(select count(*) from public.escalate_overdue_task(pg_temp.id('ev_od')))$$, false),
  -- 000700
  (27, 'worker_message_recipients_for_event', $$(select count(*) from public.worker_message_recipients_for_event(pg_temp.id('ev_ms')))$$, true),
  -- 20261113000100 (staff scheduling)
  (28, 'emit_uncovered_shift_events',   $$public.emit_uncovered_shift_events(interval '1 minute', 10)$$, false),
  (29, 'worker_shift_for_event',        $$(select count(*) from public.worker_shift_for_event(pg_temp.id('ev_sh')))$$, true),
  (30, 'worker_shift_event_recipients', $$(select count(*) from public.worker_shift_event_recipients(pg_temp.id('ev_sh')))$$, true),
  -- 20261208000100 (checklists)
  (31, 'generate_checklist_runs',       $$public.generate_checklist_runs(24)$$, false),
  (32, 'mark_missed_checklist_runs',    $$public.mark_missed_checklist_runs()$$, false),
  -- 20261209000100 (incidents and accidents)
  (33, 'worker_incident_for_event',     $$(select count(*) from public.worker_incident_for_event(pg_temp.id('ev_acc')))$$, true),
  (34, 'worker_incident_event_recipients', $$(select count(*) from public.worker_incident_event_recipients(pg_temp.id('ev_acc')))$$, true),
  -- 20261210000100 (daily log and headcounts)
  (35, 'worker_handoff_recipients',     $$(select count(*) from public.worker_handoff_recipients(pg_temp.id('ev_hand')))$$, true),
  (36, 'worker_over_capacity_recipients', $$(select count(*) from public.worker_over_capacity_recipients(pg_temp.id('ev_over')))$$, true),
  -- 20261210000200 (Phase 4c review fixes)
  (37, 'worker_place_for_event',        $$(select count(*) from public.worker_place_for_event(pg_temp.id('ev_over')))$$, true),
  -- 20261211000100 (facility schedule): the booking task handlers, the coverage sweep, the booking worker reads
  (38, 'create_booking_tasks',          $$public.create_booking_tasks(pg_temp.id('ev_book'))$$, false),
  (39, 'move_booking_tasks',            $$public.move_booking_tasks(pg_temp.id('ev_book'))$$, false),
  (40, 'cancel_booking_tasks',          $$public.cancel_booking_tasks(pg_temp.id('ev_book'))$$, false),
  (41, 'emit_coverage_gap_events',      $$public.emit_coverage_gap_events(interval '1 minute', 10)$$, false),
  (42, 'worker_booking_for_event',      $$(select count(*) from public.worker_booking_for_event(pg_temp.id('bca_ev_a')))$$, true),
  (43, 'worker_coverage_gap_recipients', $$(select count(*) from public.worker_coverage_gap_recipients(pg_temp.id('bca_ev_a')))$$, true),
  -- 20261212000100 (equipment and maintenance): the checklist work order handler, the preventive sweep, the worker reads
  (44, 'create_work_order_from_checklist_event', $$public.create_work_order_from_checklist_event(pg_temp.id('ev_book'))$$, false),
  (45, 'open_preventive_work_orders',   $$public.open_preventive_work_orders(1)$$, false),
  (46, 'worker_maintenance_request_for_event', $$(select count(*) from public.worker_maintenance_request_for_event(pg_temp.id('ev_mreq')))$$, true),
  (47, 'worker_maintenance_request_recipients', $$(select count(*) from public.worker_maintenance_request_recipients(pg_temp.id('ev_mreq')))$$, true),
  (48, 'worker_work_order_for_event',   $$(select count(*) from public.worker_work_order_for_event(pg_temp.id('ev_wo')))$$, true),
  (49, 'worker_work_order_recipients',  $$(select count(*) from public.worker_work_order_recipients(pg_temp.id('ev_wo')))$$, true),
  -- 20261212000200 (Phase 5b review fixes): the recovery of checklist work orders a cap held back
  (50, 'open_missed_checklist_work_orders', $$public.open_missed_checklist_work_orders(1)$$, false),
  -- 20261213000100 (time clock): the sweep and the worker reads
  (51, 'flag_time_clock_exceptions',    $$public.flag_time_clock_exceptions(1)$$, false),
  (52, 'worker_time_clock_for_event',   $$(select count(*) from public.worker_time_clock_for_event(pg_temp.id('ev_tp')))$$, true),
  (53, 'worker_time_clock_recipients',  $$(select count(*) from public.worker_time_clock_recipients(pg_temp.id('ev_tp')))$$, true),
  -- 20261221000100 (service-role lockdown): mock logins for scripts/seed-users.mjs (rows checked in 580)
  (54, 'worker_seed_login_candidates',  $$(select count(*) from public.worker_seed_login_candidates())$$, false),
  -- 20261222000100 (retention and legal hold): the retention job
  (55, 'worker_run_retention',          $$(select count(*) from public.worker_run_retention(1, 1))$$, false),
  -- 20261222000200 (certification expiry): the sweep and the worker reads
  (56, 'emit_qualification_expiry_reminders', $$public.emit_qualification_expiry_reminders(1)$$, false),
  (57, 'worker_qualification_for_event', $$(select count(*) from public.worker_qualification_for_event(pg_temp.id('ev_qx')))$$, true),
  (58, 'worker_qualification_expiry_recipients', $$(select count(*) from public.worker_qualification_expiry_recipients(pg_temp.id('ev_qx')))$$, true),
  -- 20261222000300 (documents): the sweep and the worker reads
  (59, 'emit_document_expiry_reminders', $$public.emit_document_expiry_reminders(1)$$, false),
  (60, 'worker_document_for_event',     $$(select count(*) from public.worker_document_for_event(pg_temp.id('ev_doc')))$$, true),
  (61, 'worker_document_expiry_recipients', $$(select count(*) from public.worker_document_expiry_recipients(pg_temp.id('ev_doc')))$$, true),
  -- 20261222000500 (report emails): the sweep, the worker reads and the send
  (62, 'emit_period_report_events',     $$public.emit_period_report_events(1)$$, false),
  (63, 'worker_period_report_for_event', $$(select count(*) from public.worker_period_report_for_event(pg_temp.id('ev_prr')))$$, true),
  (64, 'worker_period_report_recipients', $$(select count(*) from public.worker_period_report_recipients(pg_temp.id('ev_prr')))$$, true),
  (65, 'worker_period_report_summary',  $$jsonb_typeof(public.worker_period_report_summary(pg_temp.id('ev_prr')))$$, false),
  (66, 'worker_send_period_report',     $$public.worker_send_period_report(pg_temp.id('ev_prr'), array[]::uuid[], 'Weekly report', null, '/app/reports')$$, false),
  -- 20261222000700 (records review fixes): who to tell about a first approval of an audit log deletion (cases in 700)
  (67, 'worker_audit_destruction_recipients', $$(select count(*) from public.worker_audit_destruction_recipients(pg_temp.id('ev_a')))$$, false),
  -- 20261223000100 (billing): the contract-invoice job (a far-past day: nothing is due, so it drafts nothing)
  (68, 'make_contract_invoices',        $$public.make_contract_invoices(date '2000-01-01')$$, false),
  -- 20261223000100 (billing review fixes, L5): the locations the job visits (none in this file: an empty list)
  (69, 'billing_job_locations',         $$(select count(*) from public.billing_job_locations(10))$$, false),
  -- Lane 10 (20261224000100): the sync and the failure notification lookups. irun_a is finished, so the server key
  -- gets "not running" (55000) from import_run_secret and the stored answer from apply_import_run.
  (70, 'import_run_secret',             $$public.import_run_secret(pg_temp.id('irun_a'))$$, false),
  (71, 'apply_import_run',              $$public.apply_import_run(pg_temp.id('irun_a'), '[]'::jsonb, now(), now() + interval '1 day', false)$$, false),
  (72, 'fail_import_run',               $$public.fail_import_run(pg_temp.id('irun_a'), 'matrix')$$, false),
  (73, 'import_sources_due',            $$(select count(*) from public.import_sources_due(1))$$, false),
  (74, 'worker_import_alert_for_event', $$(select count(*) from public.worker_import_alert_for_event(pg_temp.id('ev_imp')))$$, true),
  (75, 'worker_import_alert_recipients', $$(select count(*) from public.worker_import_alert_recipients(pg_temp.id('ev_imp')))$$, true),
  -- 20261225000200 (Phase 8): the booking request and waitlist worker reads
  (76, 'worker_booking_request_for_event', $$(select count(*) from public.worker_booking_request_for_event(pg_temp.id('ev_breq')))$$, true),
  (77, 'worker_booking_request_recipients', $$(select count(*) from public.worker_booking_request_recipients(pg_temp.id('ev_breq')))$$, true),
  (78, 'worker_waitlist_recipients',    $$(select count(*) from public.worker_waitlist_recipients(pg_temp.id('ev_bkc')))$$, true),
  -- 20261225000300 (readings): the missed-log watch and the worker reads
  (79, 'flag_missed_readings',          $$public.flag_missed_readings(1)$$, false),
  (80, 'worker_reading_for_event',      $$(select count(*) from public.worker_reading_for_event(pg_temp.id('ev_rd')))$$, true),
  (81, 'worker_reading_recipients',     $$(select count(*) from public.worker_reading_recipients(pg_temp.id('ev_rd')))$$, true),
  -- 20261227000500 (reminders): the sweep and the worker reads (ev_rem: the reminder rem_a was due)
  (82, 'emit_due_reminders',            $$public.emit_due_reminders(1)$$, false),
  (83, 'worker_reminder_for_event',     $$(select count(*) from public.worker_reminder_for_event(pg_temp.id('ev_rem')))$$, true),
  (84, 'worker_reminder_recipients',    $$(select count(*) from public.worker_reminder_recipients(pg_temp.id('ev_rem')))$$, true),
  -- 20261227000700: waiting tasks go to whoever is on shift
  (85, 'give_on_shift_tasks',           $$public.give_on_shift_tasks(1)$$, false),
  -- 20261228000100 (RinkReports add-on): the link job, the alert lookups and the work order of an alert (ev_a is not a
  -- rink alert, so the lookups read nothing and no work order is made; 1000 covers them in full)
  (86, 'worker_rink_links_due',         $$(select count(*) from public.worker_rink_links_due(1))$$, false),
  (87, 'worker_rink_link_answer',       $$coalesce(public.worker_rink_link_answer(pg_temp.id('rl_none'), 'network', null, null, null, null)::text, 'null')$$, false),
  (88, 'worker_rink_alert_recipients',  $$(select count(*) from public.worker_rink_alert_recipients(pg_temp.id('ev_a')))$$, false),
  (89, 'worker_rink_alert_for_event',   $$(select count(*) from public.worker_rink_alert_for_event(pg_temp.id('ev_a')))$$, false),
  (90, 'create_work_order_from_rink_alert', $$coalesce(public.create_work_order_from_rink_alert(pg_temp.id('ev_a'))::text, 'null')$$, false);
-- every one of them is in the call list (the catalog list minus the two grant-only ones)
select is((select coalesce(string_agg(p.proname, ', ' order by p.proname), '') from pg_proc p
           where p.pronamespace = 'public'::regnamespace and has_function_privilege('service_role', p.oid, 'execute')
             and not has_function_privilege('authenticated', p.oid, 'execute') and p.proname <> 'consume_rate_limit'
             and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'i')
             and p.proname not in (select fn from svc_calls)),
  '', 'every service_role-only function in public is exercised below');

-- as an ordinary signed-in user (an org admin, so a missing grant is the only thing that can stop it): permission denied
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.val(c.expr), 'ERR 42501', 'authenticated (org admin A) cannot call ' || c.fn) from (select * from svc_calls order by n offset 0) c;
select pg_temp.act_as('u_platform');
select is(pg_temp.val(c.expr), 'ERR 42501', 'authenticated (platform admin) cannot call ' || c.fn) from (select * from svc_calls order by n offset 0) c;
select pg_temp.act_as('anon');
select is(pg_temp.val(c.expr), 'ERR 42501', 'anon cannot call ' || c.fn) from (select * from svc_calls order by n offset 0) c;

-- a service_role connection that carries a user's JWT: refused (an error, or nothing at all for the read-only helpers)
select pg_temp.act_as_service('u_orgadmin_a');
select is(pg_temp.val(c.expr),
          case when c.fn in ('outbox_handlers_done', 'match_workflow_rules', 'notice_audience_person_ids', 'task_recipient_person_ids') then '0' else 'ERR 42501' end,
  'service_role carrying a user JWT is refused by ' || c.fn) from (select * from svc_calls order by n offset 0) c;
-- twin: the same calls from the server key with no user are not refused; the read-only helpers return rows
select pg_temp.act_as('service_role');
select isnt(pg_temp.val(c.expr), 'ERR 42501', 'twin: the server key (no user) is allowed to call ' || c.fn) from (select * from svc_calls order by n offset 0) c;
select cmp_ok(pg_temp.val(c.expr)::bigint, '>', 0::bigint, 'twin: ' || c.fn || ' returns rows for the server key (so the "0" above is a refusal, not an empty table)')
  from (select * from svc_calls where is_set and fn <> 'claim_outbox_events' and fn <> 'claim_notification_deliveries' order by n offset 0) c;

select pg_temp.act_as('postgres');
select * from finish();
rollback;
