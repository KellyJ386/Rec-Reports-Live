-- Phase 5c (20261213000100_time_clock): clock_in and clock_out (time_clock edit, server time only, a required submission id
-- with replay, one open punch per person, shift links), the table rules (no overlap, at most 24 hours, the break), RLS reads
-- by level and organization, no direct writes, the module switch, and the time_clock_punch write limit.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(97);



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
delete from public.time_punch_edits;
delete from public.time_clock_no_shows;
delete from public.time_punches;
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

-- BEGIN P5C SETUP: byte-identical in every Phase 5c file (520-550). Helpers.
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
-- One position per location: id('pos_<loc>').
insert into public.positions (id, organization_id, location_id, name)
select pg_temp.id('pos_' || v.k), l.organization_id, l.id, 'Guard ' || v.k
from (values ('loc_a1'), ('loc_a2'), ('loc_b1')) v (k) join public.locations l on l.id = pg_temp.id(v.k);
-- mkshift: a shift id(p_key) at a location for a person (null: open), in the published (or draft) schedule of the week
-- (Sunday to Saturday, local dates) that holds its start. Owner rights.
create function pg_temp.mkshift(p_key text, p_loc text, p_person text, p_start timestamptz, p_end timestamptz,
                                p_status text default 'published') returns uuid language plpgsql as $f$
declare v_l public.locations; v_week date; v_sched uuid;
begin
  select * into v_l from public.locations l where l.id = pg_temp.id(p_loc);
  v_week := (p_start at time zone v_l.timezone)::date;
  v_week := v_week - extract(dow from v_week)::int;
  select sc.id into v_sched from public.schedules sc where sc.location_id = v_l.id and sc.week_start = v_week;
  if v_sched is null then
    insert into public.schedules (organization_id, location_id, week_start, status, published_at)
    values (v_l.organization_id, v_l.id, v_week, p_status, case when p_status = 'published' then now() end)
    returning id into v_sched;
  end if;
  insert into public.shifts (id, organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id)
  values (pg_temp.id(p_key), v_l.organization_id, v_l.id, v_sched, pg_temp.id('pos_' || p_loc), p_start, p_end,
          case when p_person is not null then pg_temp.id(p_person) end);
  return pg_temp.id(p_key);
end $f$;
-- punch: a punch id(p_key) written with the owner's rights (source app, a fresh submission id), linked to shift id(p_shift).
create function pg_temp.punch(p_key text, p_person text, p_loc text, p_in timestamptz, p_out timestamptz,
                              p_break integer default 0, p_shift text default null) returns uuid language sql as $f$
  insert into public.time_punches (id, organization_id, location_id, person_id, shift_id, clock_in_at, clock_out_at, break_minutes,
                                   source, client_submission_id)
  select pg_temp.id(p_key), l.organization_id, l.id, pg_temp.id(p_person), case when p_shift is not null then pg_temp.id(p_shift) end,
         p_in, p_out, p_break, 'app', gen_random_uuid()
  from public.locations l where l.id = pg_temp.id(p_loc)
  returning id $f$;
-- back: move a person's open punch back in time (owner), as if it was made p_by earlier (now() is fixed in a transaction).
create function pg_temp.back(p_person text, p_by interval) returns void language sql as $f$
  update public.time_punches p set clock_in_at = p.clock_in_at - p_by where p.person_id = pg_temp.id(p_person) and p.clock_out_at is null $f$;
-- END P5C SETUP

-- Shifts (published unless said otherwise). now() is fixed for the whole transaction.
select pg_temp.mkshift('s_cur',   'loc_a1', 'p_staff_a1', now() - interval '30 minutes', now() + interval '7 hours 30 minutes');
select pg_temp.mkshift('s_soon',  'loc_a2', 'p_staff_a2', now() + interval '45 minutes', now() + interval '4 hours');
select pg_temp.mkshift('s_later', 'loc_a2', 'p_staff_a2', now() + interval '5 hours', now() + interval '9 hours');
select pg_temp.mkshift('s_open',  'loc_a2', null, now() + interval '10 minutes', now() + interval '2 hours');
select pg_temp.mkshift('s_draft', 'loc_b1', 'p_staff_b1', now() + interval '20 minutes', now() + interval '3 hours', 'draft');
insert into public.shifts (id, organization_id, location_id, schedule_id, position_id, starts_at, ends_at, assigned_person_id, status, cancelled_at)
select pg_temp.id('s_cancel'), s.organization_id, s.location_id, s.schedule_id, s.position_id, now() + interval '9 hours 30 minutes',
       now() + interval '10 hours', s.assigned_person_id, 'cancelled', now()
from public.shifts s where s.id = pg_temp.id('s_later');

-- ===========================================================================
-- clock_in: allow
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select matches(pg_temp.keep('p1', $$public.clock_in(pg_temp.id('loc_a1'), null, pg_temp.id('csid1'))$$), '^[0-9a-f-]{36}$',
  'staff A1 clocks in at A1 (time_clock edit)');
select is(pg_temp.oval(format($$(select row(p.person_id = pg_temp.id('p_staff_a1'), p.location_id = pg_temp.id('loc_a1'), p.shift_id = pg_temp.id('s_cur'),
                                         p.clock_in_at = now(), p.clock_out_at is null, p.break_minutes, p.source, p.client_submission_id = pg_temp.id('csid1'))
                                  from public.time_punches p where p.id = %L)$$, pg_temp.gid('p1'))),
  '(t,t,t,t,t,0,app,t)', 'the punch: their person, A1, the current shift linked, server time now, open, no break, source app, the submission id');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, pg_temp.id('csid1'))$$), pg_temp.gid('p1')::text,
  'replay: the same submission id gives the same punch back');
select is(pg_temp.ocnt('time_punches', format('person_id = %L', pg_temp.id('p_staff_a1'))), 1::bigint, 'and writes nothing (one punch)');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$), 'ERR 22023 you are already clocked in at A1 Arena',
  'a second clock-in while one punch is open is refused (naming where the open punch is)');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, null)$$), 'ERR 22023 a punch needs a submission id',
  'a clock-in without a submission id is refused');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'))$$), 'ERR 22023 a punch needs a submission id',
  'the submission id has no default');

-- ===========================================================================
-- clock_in: deny
-- ===========================================================================
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$), 'ERR 42501 not allowed', 'staff A2 (not at A1) cannot clock in at A1');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$), 'ERR 42501 not allowed', 'staff B1 (other organization) cannot clock in at A1');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$), 'ERR 42501 not allowed', 'a user without an account cannot clock in');
select pg_temp.act_as('u_disabled_a');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$), 'ERR 42501 not allowed', 'a disabled account cannot clock in');
select pg_temp.act_as('u_platform');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$), 'ERR 42501 not allowed', 'a platform admin (no person here) cannot clock in');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.clock_in(gen_random_uuid(), null, gen_random_uuid())$$), 'ERR 42501 not allowed', 'an unknown location gets the same answer');
select pg_temp.act_as('anon');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$), 'ERR 42501 permission denied for function clock_in', 'anon cannot call clock_in');
select is(pg_temp.v($$public.clock_out(gen_random_uuid(), 0, gen_random_uuid())$$), 'ERR 42501 permission denied for function clock_out', 'nor clock_out');
select pg_temp.act_as('service_role');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$), 'ERR 42501 not signed in', 'the server key without a user is refused');
select is(pg_temp.v($$public.clock_out(gen_random_uuid(), 0, gen_random_uuid())$$), 'ERR 42501 not signed in', 'clock_out too');
-- time_clock view only: no clocking in
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level)
values (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), 'time_clock', 'view');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$), 'ERR 42501 not allowed', 'manager A1 lowered to time_clock view cannot clock in');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_manager_a1') and module_key = 'time_clock';
select pg_temp.act_as('u_manager_a1');
select matches(pg_temp.keep('pm', $$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$), '^[0-9a-f-]{36}$',
  'twin: manager A1 back at time_clock admin clocks in (admin includes edit), with no shift to link');
select is(pg_temp.oval(format('(select shift_id is null from public.time_punches where id = %L)', pg_temp.gid('pm'))), 'true',
  'a punch with no shift of the person is unscheduled (no shift id)');

-- ===========================================================================
-- clock_out
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('p1'), 0, gen_random_uuid())$$), 'ERR 22023 the break must be shorter than the time worked',
  'clock-out the same instant as clock-in is refused (no time worked)');
select pg_temp.act_as('postgres');
select pg_temp.back('p_staff_a1', interval '3 hours');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('p1'), 481, gen_random_uuid())$$), 'ERR 22023 a break is 0 to 480 minutes', 'a break over 480 minutes is refused');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('p1'), -1, gen_random_uuid())$$), 'ERR 22023 a break is 0 to 480 minutes', 'a negative break is refused');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('p1'), 180, gen_random_uuid())$$), 'ERR 22023 the break must be shorter than the time worked',
  'a break as long as the time worked is refused');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('p1'), 30, null)$$), 'ERR 22023 a punch needs a submission id', 'a clock-out without a submission id is refused');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('p1'), 30, pg_temp.id('csid_o1'))$$), pg_temp.gid('p1')::text, 'staff A1 clocks out of their open punch');
select is(pg_temp.oval(format($$(select row(p.clock_out_at = now(), p.break_minutes, p.clock_out_submission_id = pg_temp.id('csid_o1'),
                                         p.clock_out_at - p.clock_in_at) from public.time_punches p where p.id = %L)$$, pg_temp.gid('p1'))),
  '(t,30,t,03:00:00)', 'closed at server time now, with the break and the submission id');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('p1'), 45, pg_temp.id('csid_o1'))$$), pg_temp.gid('p1')::text, 'replay: the same clock-out id gives the same punch back');
select is(pg_temp.oval(format('(select break_minutes from public.time_punches where id = %L)', pg_temp.gid('p1'))), '30',
  'and changes nothing (the first break stays)');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('p1'), 0, gen_random_uuid())$$), 'ERR 22023 you are not clocked in', 'a second clock-out is refused');
select matches(pg_temp.keep('p2', $$public.clock_in(pg_temp.id('loc_a1'), null, pg_temp.id('csid2'))$$), '^[0-9a-f-]{36}$',
  'staff A1 clocks in again right away (the first punch ended now: no overlap)');
select is(pg_temp.oval(format('(select shift_id = pg_temp.id(%L) from public.time_punches where id = %L)', 's_cur', pg_temp.gid('p2'))), 'true',
  'the second punch links the same current shift (a split shift)');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v($$public.clock_out(gen_random_uuid(), 0, gen_random_uuid())$$), 'ERR 22023 you are not clocked in', 'staff A2 has nothing to clock out of');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('p1'), 0, pg_temp.id('csid_o1'))$$), 'ERR 22023 you are not clocked in',
  'staff A2 cannot replay staff A1''s clock-out id (it finds nothing of theirs)');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('p2'), 0, gen_random_uuid())$$), 'ERR 42501 not allowed', 'a user without an account cannot clock out');

-- ===========================================================================
-- Shift links
-- ===========================================================================
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a2'), pg_temp.id('s_later'), gen_random_uuid())$$), 'ERR 22023 that is not your shift here',
  'a shift of their own that starts in 5 hours cannot be linked');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a2'), pg_temp.id('s_cur'), gen_random_uuid())$$), 'ERR 22023 that is not your shift here',
  'nor someone else''s shift (at another location)');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a2'), pg_temp.id('s_open'), gen_random_uuid())$$), 'ERR 22023 that is not your shift here',
  'nor an open shift');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a2'), pg_temp.id('s_cancel'), gen_random_uuid())$$), 'ERR 22023 that is not your shift here',
  'nor a cancelled shift');
select is(pg_temp.ocnt('time_punches', format('person_id = %L', pg_temp.id('p_staff_a2'))), 0::bigint, 'none of those wrote a punch');
select matches(pg_temp.keep('pa2', $$public.clock_in(pg_temp.id('loc_a2'), null, pg_temp.id('csid_a2'))$$), '^[0-9a-f-]{36}$',
  'staff A2 clocks in at A2 with no shift named');
select is(pg_temp.oval(format('(select shift_id = pg_temp.id(%L) from public.time_punches where id = %L)', 's_soon', pg_temp.gid('pa2'))), 'true',
  'the shift starting in 45 minutes is linked (within 60 minutes); not the one in 5 hours');
select pg_temp.act_as('postgres');
select pg_temp.back('p_staff_a2', interval '25 hours');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('pa2'), 0, gen_random_uuid())$$), 'ERR 22023 this punch is over 24 hours long; ask a manager to fix it',
  'a punch open more than 24 hours cannot be clocked out by its person');
select pg_temp.act_as('u_staff_b1');
select matches(pg_temp.keep('pb1', $$public.clock_in(pg_temp.id('loc_b1'), null, pg_temp.id('csid_b1'))$$), '^[0-9a-f-]{36}$',
  'staff B1 clocks in at B1');
select is(pg_temp.oval(format('(select shift_id is null from public.time_punches where id = %L)', pg_temp.gid('pb1'))), 'true',
  'their shift in a draft schedule is not linked');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_b1'), pg_temp.id('s_draft'), gen_random_uuid())$$), 'ERR 22023 you are already clocked in at B1 Pool',
  'already clocked in');

-- Explicit link of a current shift by the org admin, and the submission id used at another location
select pg_temp.act_as('postgres');
select pg_temp.mkshift('s_oa', 'loc_a2', 'p_orgadmin_a', now() - interval '2 hours', now() + interval '1 hour');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.keep('poa', $$public.clock_in(pg_temp.id('loc_a2'), pg_temp.id('s_oa'), pg_temp.id('csid_oa'))$$), '^[0-9a-f-]{36}$',
  'the org admin clocks in at A2 naming their current shift');
select is(pg_temp.oval(format('(select shift_id = pg_temp.id(%L) from public.time_punches where id = %L)', 's_oa', pg_temp.gid('poa'))), 'true',
  'that shift is linked');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, pg_temp.id('csid_oa'))$$), 'ERR 22023 that submission id was already used',
  'the same submission id for another location is refused');

-- ===========================================================================
-- Table rules (owner writes; the RPCs check first)
-- ===========================================================================
select pg_temp.act_as('postgres');
select is(pg_temp.v($$pg_temp.punch('x1', 'p_staff_a2', 'loc_a2', now() - interval '1 hour', null)$$) ~ '^ERR 23(505|P01)', true,
  'one open punch per person (partial unique index; the open one also overlaps any later start)');
select is(pg_temp.try($$drop index public.time_punches_one_open_key$$), 'ok', '(the open-punch index alone, without the overlap rule:)');
select is(pg_temp.try($$alter table public.time_punches drop constraint time_punches_no_overlap$$), 'ok', '(overlap rule dropped inside this transaction)');
select is(pg_temp.try($$create unique index time_punches_one_open_key on public.time_punches (person_id) where clock_out_at is null$$), 'ok', '(index back)');
select is(pg_temp.v($$pg_temp.punch('x1', 'p_staff_a2', 'loc_a2', now() - interval '1 hour', null)$$) ~ '^ERR 23505', true,
  'a second open punch is refused by the partial unique index on its own');
select is(pg_temp.try($$alter table public.time_punches add constraint time_punches_no_overlap exclude using gist (
    organization_id with =, person_id with =, tstzrange(clock_in_at, clock_out_at, '[)') with &&)$$), 'ok', '(overlap rule back)');
select is(pg_temp.v($$pg_temp.punch('x2', 'p_staff_a2', 'loc_a2', now() - interval '30 hours', now() - interval '20 hours')$$) ~ '^ERR 23P01', true,
  'a person''s punches never overlap (the open one runs on)');
select is(pg_temp.v($$pg_temp.punch('x3', 'p_staff_b1', 'loc_b1', now() - interval '2 hours', now() - interval '3 hours')$$) ~ '^ERR 23514', true,
  'clock-out before clock-in is refused');
select is(pg_temp.v($$pg_temp.punch('x4', 'p_staff_b1', 'loc_b1', now() - interval '60 hours', now() - interval '35 hours')$$) ~ '^ERR 23514', true,
  'a punch longer than 24 hours is refused');
select is(pg_temp.v($$pg_temp.punch('x5', 'p_staff_b1', 'loc_b1', now() - interval '40 hours', now() - interval '39 hours', 60)$$) ~ '^ERR 23514', true,
  'a break as long as the punch is refused');
select is(pg_temp.v($$pg_temp.punch('x6', 'p_staff_b1', 'loc_b1', now() - interval '40 hours', now() - interval '39 hours', 481)$$) ~ '^ERR 23514', true,
  'a break over 480 minutes is refused');
select is(pg_temp.v($$pg_temp.punch('x7', 'p_staff_b1', 'loc_b1', now() - interval '40 hours', now() - interval '39 hours', 0, 's_cur')$$) ~ '^ERR 23503', true,
  'a shift of another organization cannot be linked (composite foreign key)');
select is(pg_temp.v($$pg_temp.punch('x8', 'p_staff_a1', 'loc_a2', now() - interval '40 hours', now() - interval '39 hours', 0, 's_cur')$$) ~ '^ERR 23503', true,
  'nor a shift of another location');
select is(pg_temp.try($$insert into public.time_punches (organization_id, location_id, person_id, clock_in_at, clock_out_at, source) values
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_unassigned_a'), now() - interval '40 hours', now() - interval '39 hours', 'app')$$), '23514',
  'an app punch needs a submission id');
select is(pg_temp.try($$insert into public.time_punches (organization_id, location_id, person_id, clock_in_at, clock_out_at, source) values
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_unassigned_a'), now() - interval '40 hours', now() - interval '39 hours', 'admin_fix')$$), '23514',
  'an admin punch needs the admin who added it');
select is(pg_temp.try(format($$update public.time_punches set person_id = pg_temp.id('p_staff_a2') where id = %L$$, pg_temp.gid('p1'))), '23514',
  'the person of a punch never changes');
select is(pg_temp.try(format($$update public.time_punches set clock_out_at = 'infinity' where id = %L$$, pg_temp.gid('p1'))), '23514',
  'no infinite time');

-- ===========================================================================
-- Reads (RLS) and direct writes
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('time_punches'), 2::bigint, 'staff A1 reads their own two punches');
select is(pg_temp.cnt('time_punches', format('person_id <> %L', pg_temp.id('p_staff_a1'))), 0::bigint, 'and nobody else''s');
select is(pg_temp.cnt('time_clock_no_shows'), 0::bigint, 'and no no-show rows (admins only)');
select is(pg_temp.try($$insert into public.time_punches (organization_id, location_id, person_id, clock_in_at, source, client_submission_id)
  values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), now() - interval '50 hours', 'app', gen_random_uuid())$$), '42501',
  'staff cannot insert a punch directly');
select is(pg_temp.affected(format('update public.time_punches set break_minutes = 0 where id = %L', pg_temp.gid('p1'))), -1::bigint,
  'nor update one');
select is(pg_temp.affected(format('delete from public.time_punches where id = %L', pg_temp.gid('p1'))), -1::bigint, 'nor delete one');
select is(pg_temp.try($$insert into public.time_clock_no_shows (organization_id, location_id, shift_id, person_id, shift_starts_at)
  values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('s_cur'), pg_temp.id('p_staff_a1'), now())$$), '42501', 'nor write a no-show row');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('time_punches'), 3::bigint, 'manager A1 (time_clock admin at A1) reads the three A1 punches');
select is(pg_temp.cnt('time_punches', format('location_id <> %L', pg_temp.id('loc_a1'))), 0::bigint, 'and none at A2');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('time_punches'), 5::bigint, 'the org admin reads every org A punch');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('time_punches', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint, 'org admin B reads no org A punch');
select is(pg_temp.cnt('time_punches'), 1::bigint, 'and reads staff B1''s');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.cnt('time_punches', format('organization_id = %L', pg_temp.id('org_a'))), 0::bigint, 'staff B1 reads no org A punch');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('time_punches'), 1::bigint, 'staff A2 reads only their own punch');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.cnt('time_punches'), 0::bigint, 'the org admin at aal1 reads nothing (admin tier needs aal2)');
select pg_temp.act_as('service_role');
select is(pg_temp.cnt('time_punches'), -1::bigint, 'service_role cannot read time_punches');
select is(pg_temp.cnt('time_punch_edits'), -1::bigint, 'nor time_punch_edits');
select is(pg_temp.cnt('time_clock_no_shows'), -1::bigint, 'nor time_clock_no_shows');
select pg_temp.act_as('anon');
select is(pg_temp.cnt('time_punches'), -1::bigint, 'anon cannot read time_punches');

-- ===========================================================================
-- Module switch off at A1
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'time_clock', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('time_punches'), 0::bigint, 'with time_clock off at A1, staff A1 reads none of their A1 punches');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('p2'), 0, gen_random_uuid())$$), 'ERR 22023 the break must be shorter than the time worked',
  'but may still close their own open A1 punch (20261213000200 L6: it reaches the break rule; the close itself is in 560)');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, pg_temp.id('csid2'))$$), 'ERR 42501 not allowed', 'nor replay a clock-in there');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.cnt('time_punches', format('location_id = %L', pg_temp.id('loc_a1'))), 0::bigint, 'the org admin reads no A1 punch either');
select is(pg_temp.cnt('time_punches', format('location_id = %L', pg_temp.id('loc_a2'))), 2::bigint, 'twin: A2 is not affected');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'time_clock', true);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('time_punches'), 2::bigint, 'turned back on, staff A1 reads their punches again');

-- ===========================================================================
-- Write limits (time_clock_punch 20 per hour; a replay is free)
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.fill('time_clock_punch', 'u_staff_b1');
select pg_temp.back('p_staff_b1', interval '1 hour');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('pb1'), 0, gen_random_uuid())$$), 'ERR PT429 slow down', 'over the limit, clock_out is refused with PT429');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_b1'), null, pg_temp.id('csid_b1'))$$), pg_temp.gid('pb1')::text,
  'but replaying the clock-in still answers with the first punch');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('pb1'), 0, pg_temp.id('csid_ob1'))$$), pg_temp.gid('pb1')::text, 'after the window, clock_out works');
select pg_temp.act_as('postgres');
select pg_temp.fill('time_clock_punch', 'u_staff_b1');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.v($$public.clock_out(pg_temp.gid('pb1'), 0, pg_temp.id('csid_ob1'))$$), pg_temp.gid('pb1')::text, 'a clock-out replay is free too');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_b1'), null, gen_random_uuid())$$), 'ERR PT429 slow down', 'a new clock-in over the limit is refused');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- Audit: punches are audited
-- ===========================================================================
select cmp_ok(pg_temp.ocnt('audit_log', format('table_name = %L and row_id = %L', 'time_punches', pg_temp.gid('p1')::text)), '>=', 2::bigint,
  'clocking in and out wrote audit rows for the punch');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
