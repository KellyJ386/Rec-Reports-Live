-- Phase 15 (20261227000500): recurring reminders. When one is due (time zone, short months, the hour that does not exist), that it
-- goes out once and never late or early, who gets it, and who may set one.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(42);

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

create function pg_temp.v(p_sql text) returns text language plpgsql as $$
declare r text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.v(text) to public;
-- val: a value read with the owner's rights.
create function pg_temp.val(p_sql text) returns text language plpgsql security definer set search_path = '' as $$
declare r text;
begin
  execute 'select (' || p_sql || ')::text' into r;
  return coalesce(r, '');
end $$;
grant execute on function pg_temp.val(text) to public;
create temp table ids (k text primary key, id uuid);
grant all on ids to public;
create function pg_temp.g(p_k text) returns uuid language sql stable as $$ select id from ids where k = p_k $$;
grant execute on function pg_temp.g(text) to public;
-- keep: run a call that returns an id, remember it, and answer 'id' (or the error).
create function pg_temp.keep(p_k text, p_sql text) returns text language plpgsql as $$
declare r text := pg_temp.v(p_sql);
begin
  if r ~ '^[0-9a-f-]{36}$' then
    insert into ids values (p_k, r::uuid) on conflict (k) do update set id = excluded.id;
    return 'id';
  end if;
  return r;
end $$;
grant execute on function pg_temp.keep(text, text) to public;

-- times: the due times of a repeat between two instants, in UTC.
create function pg_temp.times(p_repeats text, p_days int[], p_dom int, p_at time, p_tz text, p_from text, p_to text) returns text language sql as $$
  select coalesce(string_agg(to_char(t at time zone 'UTC', 'MM-DD HH24:MI'), ' ' order by t), '')
  from private.reminder_times(p_repeats, p_days, p_dom, p_at, p_tz, p_from::timestamptz, p_to::timestamptz) t $$;
select is(pg_temp.times('weekly', '{1,3}', null, '09:00', 'America/New_York', '2027-01-03 00:00-05', '2027-01-10 00:00-05'), '01-04 14:00 01-06 14:00', 'Monday and Wednesday at 9 in New York');
select is(pg_temp.times('weekly', '{7}', null, '23:30', 'America/Los_Angeles', '2027-01-03 00:00-08', '2027-01-04 12:00-08'), '01-04 07:30', 'a late local time is the next day in UTC');
select is(pg_temp.times('weekly', '{7}', null, '02:30', 'America/New_York', '2027-03-14 00:00-05', '2027-03-15 00:00-04'), '03-14 07:30', 'an hour that does not exist lands an hour later, once');
select is(pg_temp.times('weekly', '{7}', null, '01:30', 'America/New_York', '2027-11-07 00:00-04', '2027-11-08 00:00-05'), '11-07 06:30', 'an hour that comes twice counts once');
select is(pg_temp.times('monthly', null, 31, '08:00', 'America/New_York', '2027-01-15 00:00-05', '2027-04-30 23:00-04'), '01-31 13:00 02-28 13:00 03-31 12:00 04-30 12:00', 'day 31 is the last day of a short month');
select is(pg_temp.times('weekly', '{1}', null, '09:00', 'America/New_York', '2027-01-04 09:00-05', '2027-01-04 10:00-05'), '', 'the start is not included');
select is(pg_temp.times('weekly', '{1}', null, '09:00', 'America/New_York', '2027-01-04 08:00-05', '2027-01-04 09:00-05'), '01-04 14:00', 'the end is');

-- ---------------------------------------------------------------------------
-- Who may set one
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.save_reminder(pg_temp.id('loc_a1'), 'x', 'everyone', 'weekly', time '09:00', '{1}')$$), 'ERR 42501 not allowed', 'staff cannot');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v($$public.save_reminder(pg_temp.id('loc_a2'), 'x', 'everyone', 'weekly', time '09:00', '{1}')$$), 'ERR 42501 not allowed', 'an admin of A1 cannot at A2');
select is(pg_temp.keep('r', $$public.save_reminder(pg_temp.id('loc_a1'), ' Check the first aid kits ', 'everyone', 'weekly', time '09:00', '{3,1,3}', null, 'Sign the card', null, 'checklists')$$), 'id', 'at A1 they can');
select is(pg_temp.v($$public.save_reminder(pg_temp.id('loc_a1'), 'Check the first aid kits', 'everyone', 'weekly', time '09:00', '{1,3}', null, 'Sign the card', null, 'checklists') = pg_temp.g('r')$$), 'true', 'the same one again (a retry) is the one that is there');
select is((select title || '/' || days_of_week::text || '/' || status || '/' || (starts_at = now()) from public.reminders), 'Check the first aid kits/{1,3}/active/true', 'trimmed, days in order, from now on');
select is(pg_temp.v($$public.save_reminder(pg_temp.id('loc_a1'), 'x', 'everyone', 'weekly', time '09:00', '{}')$$), 'ERR 22023 choose the days of the week', 'weekly needs days');
select is(pg_temp.v($$public.save_reminder(pg_temp.id('loc_a1'), 'x', 'everyone', 'weekly', time '09:00', '{8}')$$), 'ERR 22023 choose the days of the week', 'real ones');
select is(pg_temp.v($$public.save_reminder(pg_temp.id('loc_a1'), 'x', 'everyone', 'monthly', time '09:00')$$), 'ERR 22023 choose a day of the month', 'monthly needs a day');
select is(pg_temp.v($$public.save_reminder(pg_temp.id('loc_a1'), 'x', 'job_title', 'weekly', time '09:00', '{1}')$$), 'ERR 22023 choose a job title only for a job title reminder', 'a job title reminder needs one');
select is(pg_temp.v($$public.save_reminder(pg_temp.id('loc_a1'), 'x', 'job_title', 'weekly', time '09:00', '{1}', null, null, pg_temp.id('jt_b'))$$), 'ERR 22023 unknown job title', 'not another organization''s');
select is(pg_temp.v($$public.save_reminder(pg_temp.id('loc_a1'), 'x', 'everyone', 'weekly', time '09:00', '{1}', null, null, null, 'https://evil')$$), 'ERR 22023 unknown screen', 'only a screen from the list opens');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('reminders'), 0::bigint, 'another organization sees none');
select is(pg_temp.v($$public.set_reminder_status(pg_temp.g('r'), 'paused')$$), 'ERR 42501 not allowed', 'and cannot pause one');

-- ---------------------------------------------------------------------------
-- Going out, once
-- ---------------------------------------------------------------------------
-- due: make a reminder due p_ago ago, today, in the location's own time (owner).
create function pg_temp.due(p_id uuid, p_ago interval, p_since interval default interval '1 day') returns void language sql as $$
  update public.reminders r
  set repeats = 'weekly', day_of_month = null, days_of_week = array[extract(isodow from x.t)::int], at_time = x.t::time, starts_at = now() - p_since
  from public.locations l, lateral (select date_trunc('minute', now() - p_ago) at time zone l.timezone as t) x
  where r.id = p_id and l.id = r.location_id $$;
select pg_temp.act_as('postgres');
select pg_temp.due(pg_temp.g('r'), interval '10 minutes');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.emit_due_reminders()$$), 'ERR 42501 permission denied for function emit_due_reminders', 'a person cannot run the sweep');
select pg_temp.act_as('service_role');
select is(public.emit_due_reminders(), 1, 'one is due');
select is(public.emit_due_reminders(), 0, 'and goes out once');
select pg_temp.act_as('postgres');
select is((select count(*) || '/' || min(e.payload ->> 'reminder_id') from public.outbox_events e where e.type = 'reminder.due'), '1/' || pg_temp.g('r'), 'one event');
select is((select count(*) from public.outbox_events e where e.type = 'reminder.due' and e.payload::text ~* 'first aid|sign'), 0::bigint, 'with ids and times only');
insert into ids select 'ev', e.id from public.outbox_events e where e.type = 'reminder.due';
grant select on ids to service_role;
select pg_temp.act_as('service_role');
select is((select title || '/' || body || '/' || screen || '/' || location_name from public.worker_reminder_for_event(pg_temp.g('ev'))), 'Check the first aid kits/Sign the card/checklists/A1 Arena', 'the worker reads the words');
create function pg_temp.who(p_ev text) returns text language sql as $$
  select coalesce(string_agg(p.k, ' ' order by p.k), '') from public.worker_reminder_recipients(pg_temp.g(p_ev)) r
  join (values ('orgadmin_a'), ('locadmin_a1'), ('manager_a1'), ('staff_a1'), ('staff_a2'), ('disabled_a'), ('orgadmin_b'), ('staff_b1')) p (k) on pg_temp.id('p_' || p.k) = r.person_id $$;
select is(pg_temp.who('ev'), 'locadmin_a1 manager_a1 orgadmin_a staff_a1', 'everyone with a role at A1, not A2, a disabled login or another organization');
select pg_temp.act_as('postgres');
update public.reminders set audience = 'job_title', job_title_id = pg_temp.id('jt_a') where id = pg_temp.g('r');
select pg_temp.act_as('service_role');
select is(pg_temp.who('ev'), 'staff_a1', 'only the people with the job title');
select pg_temp.act_as('postgres');
update public.reminders set audience = 'on_shift', job_title_id = null where id = pg_temp.g('r');
select pg_temp.act_as('service_role');
select is(pg_temp.who('ev'), '', 'nobody is on shift');
select pg_temp.act_as('postgres');
insert into public.positions (id, organization_id, location_id, name) values (pg_temp.id('pos'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Guard');
insert into public.schedules (id, organization_id, location_id, week_start, status, published_at)
select pg_temp.id('sched'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), d - extract(dow from d)::int, 'published', now() from (select ((now() - interval '1 hour') at time zone 'America/New_York')::date d) x;  -- the week the shift below starts in
insert into public.shifts (organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('sched'), pg_temp.id('pos'), now() - interval '1 hour', now() + interval '1 hour', pg_temp.id('p_manager_a1'));
select pg_temp.act_as('service_role');
select is(pg_temp.who('ev'), 'manager_a1', 'whoever is on shift');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v($$public.set_reminder_status(pg_temp.g('r'), 'paused')$$), '', 'it is paused');
select pg_temp.act_as('service_role');
select is(pg_temp.who('ev'), '', 'a paused reminder tells nobody, also when it was already on its way');

-- Not late, not early
select pg_temp.act_as('postgres');
delete from public.reminder_runs;
select pg_temp.due(pg_temp.g('r'), interval '5 minutes');
select pg_temp.act_as('service_role');
select is(public.emit_due_reminders(), 0, 'a paused one is not sent');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v($$(select public.save_reminder(r.location_id, r.title, r.audience, r.repeats, r.at_time, r.days_of_week, r.day_of_month, r.body, r.job_title_id, r.screen) = r.id from public.reminders r where r.id = pg_temp.g('r'))$$), 'false', 'adding the same one while it is paused makes a new one that is on');
select is(pg_temp.v($$public.set_reminder_status(pg_temp.g('r'), 'active')$$), '', 'switched on again');
select pg_temp.act_as('service_role');
select is(public.emit_due_reminders(), 0, 'it does not send for the time that passed while it was paused');
select pg_temp.act_as('postgres');
select pg_temp.due(pg_temp.g('r'), interval '3 hours');
select pg_temp.act_as('service_role');
select is(public.emit_due_reminders(), 0, 'one that is three hours old is not sent late');
select pg_temp.act_as('postgres');
select pg_temp.due(pg_temp.g('r'), interval '-20 minutes');
select pg_temp.act_as('service_role');
select is(public.emit_due_reminders(), 0, 'nor one that is still to come');
select pg_temp.act_as('postgres');
select pg_temp.due(pg_temp.g('r'), interval '5 minutes');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'communications', false);
select pg_temp.act_as('service_role');
select is(public.emit_due_reminders(), 0, 'nor where communications is switched off');
select pg_temp.act_as('postgres');
delete from public.location_modules;
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v($$public.set_reminder_status(pg_temp.g('r'), 'archived')$$), '', 'archived');
select is(pg_temp.v($$public.set_reminder_status(pg_temp.g('r'), 'active')$$), 'ERR 22023 this reminder is archived', 'it stays archived');
select pg_temp.act_as('service_role');
select is(public.emit_due_reminders(), 0, 'and is not sent');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
