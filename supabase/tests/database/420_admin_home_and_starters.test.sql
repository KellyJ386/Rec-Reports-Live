-- Phase 4c (20261210000100): admin_attention (one row of counts, null for every count the caller lacks the level
-- for, module switches respected, correct counts) and apply_starter_checklists (forms admin at the location,
-- draft versions with valid fields, idempotent per location and key).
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
-- att: admin_attention for a location as one row literal, columns in order:
-- (overdue_tasks, uncovered_shifts_48h, missed_checklists_today, open_checklists_now, incidents_waiting,
--  accidents_waiting, pending_time_off, pending_swaps_and_claims, handoffs_unread_by_me, over_capacity_today, coverage_gaps_48h (20261211000100: facility_schedule admin only), ...,
--  overdue_invoices, unpriced_bookings (20261223000100: billing view only))
create function pg_temp.att(p_loc text) returns text language plpgsql as $f$
declare r text;
begin
  select row(a.*)::text into r from public.admin_attention(pg_temp.id(p_loc)) a;
  return r;
exception when others then return 'ERR ' || sqlstate || ' ' || sqlerrm;
end $f$;
grant execute on function pg_temp.att(text) to public;
create function pg_temp.reset_limits() returns void language sql as $f$ delete from private.rate_limit_counters $f$;
create function pg_temp.mk_shift(p_loc text, p_person uuid, p_start timestamptz, p_end timestamptz, p_status text default 'published')
returns uuid language plpgsql as $f$
declare v_tz text; v_org uuid; v_wk date; v_sc uuid; v_id uuid;
begin
  select l.timezone, l.organization_id into v_tz, v_org from public.locations l where l.id = pg_temp.id(p_loc);
  v_wk := (p_start at time zone v_tz)::date;
  v_wk := v_wk - (extract(isodow from v_wk)::int - 1);
  select sc.id into v_sc from public.schedules sc where sc.location_id = pg_temp.id(p_loc) and sc.week_start = v_wk;
  if v_sc is null then
    insert into public.schedules (organization_id, location_id, week_start, status, published_at)
    values (v_org, pg_temp.id(p_loc), v_wk, p_status, case when p_status = 'published' then now() end) returning id into v_sc;
  end if;
  insert into public.positions (id, organization_id, name) values (pg_temp.id('pos_t_' || v_org::text), v_org, 'Test desk')
  on conflict do nothing;
  insert into public.shifts (organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id)
  values (v_org, pg_temp.id(p_loc), v_sc, pg_temp.id('pos_t_' || v_org::text), p_start, p_end, p_person) returning id into v_id;
  return v_id;
end $f$;
create temp table ids (k text, id uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $f$ select id from ids where k = p_k $f$;
grant execute on function pg_temp.gid(text) to public;
-- the start of today at A1 (America/New_York)
create function pg_temp.a1_today() returns timestamptz language sql stable as $f$
  select date_trunc('day', now() at time zone 'America/New_York') at time zone 'America/New_York' $f$;

-- ===========================================================================
-- Rows that need attention (owner-written)
-- ===========================================================================
-- tasks: 2 overdue at A1 (open, in progress), 1 done and overdue, 1 open not yet due; 1 overdue at A2
insert into public.tasks (organization_id, location_id, title, status, due_at, completed_at) values
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'overdue open', 'open', now() - interval '1 hour', null),
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'overdue started', 'in_progress', now() - interval '1 day', null),
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'done late', 'done', now() - interval '1 hour', now()),
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'not due', 'open', now() + interval '1 hour', null),
  (pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'overdue A2', 'open', now() - interval '1 hour', null);
-- shifts at A1: open in 10 hours (uncovered), open in 60 hours (too far), open 2 hours ago (started), assigned in 10 hours,
-- open and cancelled in 5 hours; a second assigned shift of staff A1 in 30 hours
insert into ids values
  ('sh_open', pg_temp.mk_shift('loc_a1', null, now() + interval '10 hours', now() + interval '12 hours')),
  ('sh_far', pg_temp.mk_shift('loc_a1', null, now() + interval '60 hours', now() + interval '62 hours')),
  ('sh_past', pg_temp.mk_shift('loc_a1', null, now() - interval '2 hours', now() + interval '1 hours')),
  ('sh_staff', pg_temp.mk_shift('loc_a1', pg_temp.id('p_staff_a1'), now() + interval '10 hours', now() + interval '12 hours')),
  ('sh_cancel', pg_temp.mk_shift('loc_a1', null, now() + interval '5 hours', now() + interval '6 hours')),
  ('sh_staff2', pg_temp.mk_shift('loc_a1', pg_temp.id('p_staff_a1'), now() + interval '30 hours', now() + interval '32 hours'));
update public.shifts set status = 'cancelled', cancelled_at = now() where id = pg_temp.gid('sh_cancel');
-- checklists at A1: a form, its version, one assignment; runs missed today, missed yesterday, open now, open and late,
-- open and not yet opened, open and long past
insert into public.form_templates (id, organization_id, location_id, kind, name) values (pg_temp.id('ft'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Opening');
insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at)
values (pg_temp.id('fv'), pg_temp.id('org_a'), pg_temp.id('ft'), 1, '[{"key":"ok","label":"OK","type":"pass_fail"}]', 'published', now());
insert into public.checklist_assignments (id, organization_id, location_id, template_id, days_of_week, due_time, window_minutes)
values (pg_temp.id('ca'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft'), '{1,2,3,4,5,6,7}', '09:00', 60);
insert into public.checklist_runs (organization_id, location_id, assignment_id, template_version_id, due_at, opens_at, status, missed_at)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ca'), pg_temp.id('fv'), v.due, v.due - interval '30 minutes', v.st,
       case when v.st = 'missed' then now() end
from (values (pg_temp.a1_today() + interval '1 minute', 'missed'), (pg_temp.a1_today() - interval '1 hour', 'missed'),
             (now() + interval '20 minutes', 'open'), (now() - interval '25 minutes', 'open'),
             (now() + interval '2 hours', 'open'), (now() - interval '2 hours', 'open')) v (due, st);
-- incidents: submitted incident at A1, incident in review at A1, submitted accident at A1, submitted incident at A2
insert into public.incidents (id, organization_id, location_id, kind, occurred_at, reported_by_person_id, incident_type_id, severity_id, summary,
                              client_submission_id, status, status_changed_at)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id(v.loc), v.kind, now() - interval '1 hour', pg_temp.id('p_staff_a1'),
       case when v.kind = 'incident' then (select id from public.incident_lookups where organization_id = pg_temp.id('org_a') and kind = 'incident_type' and key = 'theft') end,
       case when v.kind = 'incident' then (select id from public.incident_lookups where organization_id = pg_temp.id('org_a') and kind = 'severity' and key = 'low') end,
       'summary ' || v.k, gen_random_uuid(), v.st, case when v.st <> 'submitted' then now() end
from (values ('inc_sub', 'loc_a1', 'incident', 'submitted'), ('inc_rev', 'loc_a1', 'incident', 'in_review'),
             ('acc_sub', 'loc_a1', 'accident', 'submitted'), ('inc_a2', 'loc_a2', 'incident', 'submitted')) v (k, loc, kind, st);
insert into public.incident_sensitive_details (organization_id, location_id, incident_id, injured_name, is_minor, body_parts, injury_types, treatment_level, description)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('acc_sub'), 'Hurt', false, '{knee_left}', '{bruise}', 'first_aid', 'Bruise');
set constraints public.incidents_accident_details immediate;
set constraints public.incidents_accident_details deferred;
-- time off: pending for staff A1 and the manager (both assigned at A1), pending for staff A2 (A2), approved for staff A1
insert into public.time_off_requests (organization_id, person_id, starts_on, ends_on, status, decided_at) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), current_date + 30, current_date + 31, 'pending', null),
  (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), current_date + 30, current_date + 31, 'pending', null),
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a2'), current_date + 30, current_date + 31, 'pending', null),
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), current_date + 40, current_date + 41, 'approved', now());
-- swaps and claims at A1: a drop waiting for approval, a swap still waiting for the other person, a claim waiting
insert into public.shift_swaps (organization_id, location_id, kind, shift_id, from_person_id, to_person_id) values
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'drop', pg_temp.gid('sh_staff'), pg_temp.id('p_staff_a1'), null),
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'swap', pg_temp.gid('sh_staff2'), pg_temp.id('p_staff_a1'), pg_temp.id('p_manager_a1'));
insert into public.shift_claims (organization_id, location_id, shift_id, person_id)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('sh_open'), pg_temp.id('p_staff_a1'));
-- daily log at A1: handoffs by the manager (now) and staff A1 (now, read by the org admin), one by the manager 30 hours ago,
-- and an ordinary entry
insert into public.daily_log_entries (id, organization_id, location_id, business_date, author_person_id, category_id, body, is_handoff, client_submission_id)
select pg_temp.id(v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), current_date, pg_temp.id(v.who),
       (select id from public.daily_log_categories where organization_id = pg_temp.id('org_a') and key = 'general'), 'note ' || v.k, v.h, gen_random_uuid()
from (values ('h_mgr', 'p_manager_a1', true), ('h_staff', 'p_staff_a1', true), ('e_plain', 'p_manager_a1', false)) v (k, who, h);
set session_replication_role = replica;   -- so created_at can be set in the past (the timestamp trigger would reset it)
insert into public.daily_log_entries (organization_id, location_id, business_date, author_person_id, category_id, body, is_handoff, client_submission_id, created_at, updated_at)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), current_date - 2, pg_temp.id('p_manager_a1'),
        (select id from public.daily_log_categories where organization_id = pg_temp.id('org_a') and key = 'general'), 'old handoff', true, gen_random_uuid(),
        now() - interval '30 hours', now() - interval '30 hours');
set session_replication_role = origin;
insert into public.daily_log_reads (organization_id, location_id, entry_id, person_id) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('h_staff'), pg_temp.id('p_orgadmin_a'));
-- headcounts: over capacity today at A1, over capacity 2 days ago at A1, within capacity at A1, over capacity at A2
update public.spaces set capacity = 50 where id = pg_temp.id('space_a1');
update public.spaces set capacity = 30 where id = pg_temp.id('space_a2');
insert into public.headcounts (organization_id, location_id, space_id, counted_at, count, capacity, over_capacity, entered_by_person_id, client_submission_id)
select pg_temp.id('org_a'), pg_temp.id(v.loc), pg_temp.id(v.sp), v.at, v.n, v.cap, v.n > v.cap, pg_temp.id('p_staff_a1'), gen_random_uuid()
from (values ('loc_a1', 'space_a1', now(), 60, 50), ('loc_a1', 'space_a1', now() - interval '2 days', 70, 50),
             ('loc_a1', 'space_a1', now(), 20, 50), ('loc_a2', 'space_a2', now(), 40, 30)) v (loc, sp, at, n, cap);

-- ===========================================================================
-- admin_attention: counts and nulls by level
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,1,1,0,0,0,0,0,0,0,0)',
  'org admin A at A1: 2 overdue tasks, 1 uncovered shift, 1 missed and 2 open checklists, 1 incident and 1 accident waiting, 2 time off, 2 swaps/claims, 1 unread handoff, 1 over capacity');
select is(pg_temp.att('loc_a2'), '(1,0,0,0,1,0,1,0,0,1,0,0,0,0,0,0,0,0)', 'org admin A at A2: only A2 rows count');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,,1,2,1,1,0,0,0,0,0,,0,)',
  'manager A1: accidents_waiting is null (accidents edit, not admin); their own time off is not counted; staff A1''s handoff is unread');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,2,1,0,0,0,0,0,,0,0)', 'location admin A1: everything, and both current handoffs are unread by them');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.att('loc_a1'), '(,,,,,,,,1,1,,,,,,,,)', 'staff A1: only handoffs (daily_log view) and over capacity (headcounts view); their own handoff is not counted');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,1,1,0,0,0,0,0,0)',
  'org admin A at A1: 2 overdue tasks, 1 uncovered shift, 1 missed and 2 open checklists, 1 incident and 1 accident waiting, 2 time off, 2 swaps/claims, 1 unread handoff, 1 over capacity');
select is(pg_temp.att('loc_a2'), '(1,0,0,0,1,0,1,0,0,1,0,0,0,0,0,0)', 'org admin A at A2: only A2 rows count');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,,1,2,1,1,0,0,0,0,0,0)',
  'manager A1: accidents_waiting is null (accidents edit, not admin); their own time off is not counted; staff A1''s handoff is unread');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,2,1,0,0,0,0,0,0)', 'location admin A1: everything, and both current handoffs are unread by them');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.att('loc_a1'), '(,,,,,,,,1,1,,,,,,)', 'staff A1: only handoffs (daily_log view) and over capacity (headcounts view); their own handoff is not counted');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,1,1,0,0,0,0,0,0,0)',
  'org admin A at A1: 2 overdue tasks, 1 uncovered shift, 1 missed and 2 open checklists, 1 incident and 1 accident waiting, 2 time off, 2 swaps/claims, 1 unread handoff, 1 over capacity');
select is(pg_temp.att('loc_a2'), '(1,0,0,0,1,0,1,0,0,1,0,0,0,0,0,0,0)', 'org admin A at A2: only A2 rows count');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,,1,2,1,1,0,0,0,0,0,,)',
  'manager A1: accidents_waiting is null (accidents edit, not admin); their own time off is not counted; staff A1''s handoff is unread');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,2,1,0,0,0,0,0,0,0)', 'location admin A1: everything, and both current handoffs are unread by them');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.att('loc_a1'), '(,,,,,,,,1,1,,,,,,,)', 'staff A1: only handoffs (daily_log view) and over capacity (headcounts view); their own handoff is not counted');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'tasks', 'admin'),
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'staff_schedule', 'edit'),
  (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'headcounts', 'none');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.att('loc_a1'), '(2,1,,,,,,,1,,,,,,,,,)', 'staff A1 with tasks admin and staff_schedule edit (and headcounts none) at A1 sees exactly those counts');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_staff_a1') and module_key in ('tasks', 'staff_schedule', 'headcounts');
select pg_temp.act_as('u_platform');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,,1,0,0,0,0,0,0,0,0)', 'a platform admin sees every count except handoffs unread by them (no person here)');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.att('loc_b1'), '(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)', 'org admin B at B1: all zero (nothing of org A)');
select is(pg_temp.att('loc_a1'), '(2,1,,,,,,,1,,,,,,,)', 'staff A1 with tasks admin and staff_schedule edit (and headcounts none) at A1 sees exactly those counts');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_staff_a1') and module_key in ('tasks', 'staff_schedule', 'headcounts');
select pg_temp.act_as('u_platform');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,,1,0,0,0,0,0,0)', 'a platform admin sees every count except handoffs unread by them (no person here)');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.att('loc_b1'), '(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)', 'org admin B at B1: all zero (nothing of org A)');
select is(pg_temp.att('loc_a1'), '(2,1,,,,,,,1,,,,,,,,)', 'staff A1 with tasks admin and staff_schedule edit (and headcounts none) at A1 sees exactly those counts');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_staff_a1') and module_key in ('tasks', 'staff_schedule', 'headcounts');
select pg_temp.act_as('u_platform');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,,1,0,0,0,0,0,0,0)', 'a platform admin sees every count except handoffs unread by them (no person here)');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.att('loc_b1'), '(0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)', 'org admin B at B1: all zero (nothing of org A)');

-- module switches
select pg_temp.act_as('postgres');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incidents', false), (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklists', false),
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'daily_log', false);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.att('loc_a1'), '(2,1,,,,1,2,2,,1,0,0,0,0,0,0,0,0)', 'with incidents, checklists and daily_log turned off at A1 their counts are null, also for the org admin');
select is(pg_temp.att('loc_a2'), '(1,0,0,0,1,0,1,0,0,1,0,0,0,0,0,0,0,0)', 'twin: A2 is not affected');
select is(pg_temp.att('loc_a1'), '(2,1,,,,1,2,2,,1,0,0,0,0,0,0)', 'with incidents, checklists and daily_log turned off at A1 their counts are null, also for the org admin');
select is(pg_temp.att('loc_a2'), '(1,0,0,0,1,0,1,0,0,1,0,0,0,0,0,0)', 'twin: A2 is not affected');
select is(pg_temp.att('loc_a1'), '(2,1,,,,1,2,2,,1,0,0,0,0,0,0,0)', 'with incidents, checklists and daily_log turned off at A1 their counts are null, also for the org admin');
select is(pg_temp.att('loc_a2'), '(1,0,0,0,1,0,1,0,0,1,0,0,0,0,0,0,0)', 'twin: A2 is not affected');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1');

-- marking a handoff read takes it off the count
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.v(format('public.mark_handoff_read(%L)', pg_temp.id('h_mgr'))), '^[0-9a-f-]{36}$', 'org admin A marks the manager''s handoff read');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,0,1,0,0,0,0,0,0,0,0)', 'and has no unread handoff left');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,0,1,0,0,0,0,0,0)', 'and has no unread handoff left');
select is(pg_temp.att('loc_a1'), '(2,1,1,2,1,1,2,2,0,1,0,0,0,0,0,0,0)', 'and has no unread handoff left');

-- who may call it
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.att('loc_a1'), 'ERR 42501 not allowed', 'staff A2 (not at A1) is refused');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.att('loc_a1'), 'ERR 42501 not allowed', 'staff B1 (other organization) is refused');
select is(pg_temp.att('nowhere'), 'ERR 42501 not allowed', 'an unknown location gets the same answer');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.att('loc_a1'), 'ERR 42501 not allowed', 'a user without an account is refused');
select pg_temp.act_as('u_disabled_a');
select is(pg_temp.att('loc_a1'), 'ERR 42501 not allowed', 'a disabled account is refused');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.att('loc_a1'), 'ERR 42501 not allowed', 'the org admin at aal1 (no second factor) is refused');
select pg_temp.act_as('anon');
select is(pg_temp.att('loc_a1'), 'ERR 42501 permission denied for function admin_attention', 'anon cannot call it');
select pg_temp.act_as('service_role');
select is(pg_temp.att('loc_a1'), 'ERR 42501 not signed in', 'the server key without a user is refused');
select pg_temp.act_as('postgres');
select is((select provolatile from pg_proc where oid = 'public.admin_attention(uuid)'::regprocedure), 's', 'admin_attention is STABLE (reads only)');
select is((select string_agg(table_name || ' ' || action, ', ') from public.audit_log where actor_role = 'authenticated'), 'daily_log_reads insert',
  'admin_attention wrote nothing: the only audit row written by a signed-in caller here is the handoff read');

-- ===========================================================================
-- apply_starter_checklists
-- ===========================================================================
select pg_temp.act_as('u_locadmin_a1');
insert into ids select 'st1', unnest(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{pool_opening,gym_closing}'))::uuid[]);
select is((select count(*) from ids where k = 'st1'), 2::bigint, 'a forms admin at A1 applies two starter checklists: two forms');
select pg_temp.act_as('postgres');
select is((select string_agg(t.starter_key || ':' || t.name || ':' || t.kind || ':' || (t.location_id = pg_temp.id('loc_a1')) || ':' || (t.created_by_person_id = pg_temp.id('p_locadmin_a1')), ', ' order by t.starter_key)
           from public.form_templates t where t.id in (select id from ids where k = 'st1')),
  'gym_closing:Gym closing:checklist:true:true, pool_opening:Pool opening:checklist:true:true', 'checklist forms at A1, named, with their starter key and creator');
select is((select string_agg(v.status || ':' || v.version || ':' || private.validate_form_fields(v.fields), ', ') from public.form_template_versions v
           where v.template_id in (select id from ids where k = 'st1')), 'draft:1:true, draft:1:true', 'each has one draft version 1 with valid fields');
select is((select string_agg(f ->> 'key', ',' order by f ->> 'key') from public.form_template_versions v
           join public.form_templates t on t.id = v.template_id, jsonb_array_elements(v.fields) f
           where t.starter_key = 'pool_opening' and (f ->> 'fail_creates_task')::boolean),
  'aed_ready,emergency_exits,emergency_phone,main_drain_visible,pool_chemistry,rescue_equipment', 'pool opening: the items whose failure creates a task');
select is((select count(*) from public.form_template_versions where status = 'published' and template_id in (select id from ids where k = 'st1')), 0::bigint, 'nothing is published');
select is((select count(*) from public.outbox_events where created_at = now() and type like 'checklist.%'), 0::bigint, 'and no checklist event is emitted');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{pool_opening,gym_closing}')), '{}', 'a second call with the same keys creates nothing');
insert into ids select 'st2', unnest(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{gym_closing,building_close}'))::uuid[]);
select is((select count(*) from ids where k = 'st2'), 1::bigint, 'a call with one new key creates only that one');
select is((select starter_key from public.form_templates where id = pg_temp.gid('st2')), 'building_close', 'building close');
select pg_temp.act_as('postgres');
select is((select count(*) from public.form_templates where location_id = pg_temp.id('loc_a1') and starter_key is not null), 3::bigint, 'three starter forms at A1');
-- a renamed or archived starter is still "applied"
update public.form_templates set name = 'Pool open (ours)', archived_at = now() where location_id = pg_temp.id('loc_a1') and starter_key = 'pool_opening';
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{pool_opening}')), '{}', 'a renamed and archived starter is not applied again');
-- a name already taken
select pg_temp.act_as('postgres');
insert into public.form_templates (organization_id, location_id, kind, name) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Gym opening');
select pg_temp.act_as('u_locadmin_a1');
insert into ids select 'st3', unnest(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{gym_opening}'))::uuid[]);
select is((select name from public.form_templates where id = pg_temp.gid('st3')), 'Gym opening (starter)', 'when the name is taken, " (starter)" is added');
-- the draft can be published as it is
select matches(pg_temp.v(format('public.publish_form_draft(%L)', pg_temp.gid('st3'))), '^[0-9a-f-]{36}$', 'a starter draft can be published as it is');
-- other locations are separate
select pg_temp.act_as('u_orgadmin_a');
select is(cardinality(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a2'), '{pool_opening,pool_closing,gym_opening,gym_closing,fitness_floor_walk,building_close}'))::uuid[]), 6,
  'org admin A applies all six at A2 (A1''s do not count there)');
select pg_temp.act_as('postgres');
select is((select count(*) from public.form_template_versions v join public.form_templates t on t.id = v.template_id
           where t.location_id = pg_temp.id('loc_a2') and t.starter_key is not null and private.validate_form_fields(v.fields)), 6::bigint, 'all six starter forms have valid fields');
select is((select count(*) from public.form_template_versions v join public.form_templates t on t.id = v.template_id, jsonb_array_elements(v.fields) f
           where t.location_id = pg_temp.id('loc_a2') and f ->> 'label' in ('AED present and green light on', 'Pool chemistry within range', 'Emergency exits clear', 'Lights and HVAC off')), 11::bigint,
  'the starter items include the AED, pool chemistry, emergency exits and lights/HVAC checks');

-- bad input
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{}')), 'ERR 22023 choose starter checklists from the list', 'an empty list is refused');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{sauna_opening}')), 'ERR 22023 choose starter checklists from the list', 'an unknown key is refused');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{gym_opening,gym_opening}')), 'ERR 22023 choose starter checklists from the list', 'a repeated key is refused');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, null)', pg_temp.id('loc_a1'))), 'ERR 22023 choose starter checklists from the list', 'no keys is refused');

-- who may apply
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{fitness_floor_walk}')), 'ERR 42501 not allowed', 'a manager (forms view) cannot');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{fitness_floor_walk}')), 'ERR 42501 not allowed', 'staff (forms none) cannot');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a2'), '{fitness_floor_walk}')), 'ERR 42501 not allowed', 'the A1 admin cannot at A2');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{fitness_floor_walk}')), 'ERR 42501 not allowed', 'org admin B cannot at A1');
select pg_temp.act_as('anon');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{fitness_floor_walk}')), 'ERR 42501 permission denied for function apply_starter_checklists', 'anon cannot call it');
select pg_temp.act_as('service_role');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{fitness_floor_walk}')), 'ERR 42501 not signed in', 'the server key without a user cannot');
select pg_temp.act_as('postgres');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'forms', false);
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{fitness_floor_walk}')), 'ERR 42501 not allowed', 'with forms turned off at A1 nobody there can');
select pg_temp.act_as('postgres');
delete from public.location_modules where location_id = pg_temp.id('loc_a1');
select is((select count(*) from public.form_templates where location_id = pg_temp.id('loc_a1') and starter_key = 'fitness_floor_walk'), 0::bigint, 'none of those calls made anything');

-- the starter key on the table
select throws_ok(format('update public.form_templates set starter_key = %L where id = %L', 'pool_closing', pg_temp.gid('st2')), '23514', 'form_templates.starter_key cannot be changed', 'the starter key of a form never changes');
select throws_ok(format($q$insert into public.form_templates (organization_id, location_id, kind, name, starter_key) values (%L, %L, 'checklist', 'Copy', 'building_close')$q$,
                        pg_temp.id('org_a'), pg_temp.id('loc_a1')), '23505', null, 'one form per location and starter key');
select throws_ok(format($q$insert into public.form_templates (organization_id, location_id, kind, name, starter_key) values (%L, null, 'checklist', 'Org wide', 'gym_opening')$q$,
                        pg_temp.id('org_a')), '23514', null, 'a starter key needs a location');
select throws_ok(format($q$insert into public.form_templates (organization_id, location_id, kind, name, starter_key) values (%L, %L, 'checklist', 'Odd', 'sauna')$q$,
                        pg_temp.id('org_a'), pg_temp.id('loc_a2')), '23514', null, 'an unknown starter key is refused by the table');
select is((select count(*) from public.audit_log where table_name = 'form_templates' and row_id = pg_temp.gid('st2')::text and new_row ->> 'name' = '[redacted]'), 1::bigint,
  'the audit row of a starter form has its name redacted, like every form');

-- write limit: 10 per hour
select pg_temp.reset_limits();
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{gym_opening}')), '{}', 'call ' || n || ' of 10 this hour') from generate_series(1, 10) n;
select is(pg_temp.v(format('public.apply_starter_checklists(%L, %L)', pg_temp.id('loc_a1'), '{gym_opening}')), 'ERR PT429 slow down', 'the 11th call in an hour is refused');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
