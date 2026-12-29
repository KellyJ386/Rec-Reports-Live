-- Slice 5e (20261221000300_timesheets_and_kiosk): overtime and the payroll printout. Weekly overtime per person across every
-- location of the organization, over the whole workweek even when it crosses a pay period boundary, attributed to the punch
-- (and so the location and period) where it falls; payroll_report by location or for the whole organization, live or the
-- approved snapshot; who may read it.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(47);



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
delete from public.timesheet_events;
delete from public.timesheets;
delete from public.time_punches;
delete from public.time_clock_kiosks;
delete from public.time_clock_pins;
delete from public.time_clock_location_settings;
delete from public.time_clock_settings;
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

-- BEGIN P5E SETUP: byte-identical in every slice 5e file (580-610). Helpers.
-- tok: a kiosk device token (64 hex characters) made from a name.
create function pg_temp.tok(p_k text) returns text language sql immutable
as $f$ select encode(sha256(convert_to('kiosk-device:' || p_k, 'UTF8')), 'hex') $f$;
grant execute on function pg_temp.tok(text) to public;
-- kiosk: a kiosk id(p_key) at a location whose token is tok(p_key), made by p_by (owner rights).
create function pg_temp.kiosk(p_key text, p_loc text, p_by text) returns uuid language sql as $f$
  insert into public.time_clock_kiosks (id, organization_id, location_id, name, token_hash, created_by_person_id)
  select pg_temp.id(p_key), l.organization_id, l.id, 'Kiosk ' || p_key, sha256(convert_to(pg_temp.tok(p_key), 'UTF8')),
         pg_temp.id(p_by)
  from public.locations l where l.id = pg_temp.id(p_loc)
  returning id $f$;
-- pin: set a person's kiosk PIN with the owner's rights (bcrypt cost 4 keeps the tests fast); clears failures and locks.
create function pg_temp.pin(p_person text, p_pin text) returns void language sql as $f$
  insert into public.time_clock_pins (organization_id, person_id, pin_hash)
  select pe.organization_id, pe.id, extensions.crypt(p_pin, extensions.gen_salt('bf', 4))
  from public.people pe where pe.id = pg_temp.id(p_person)
  on conflict (organization_id, person_id) do update
    set pin_hash = excluded.pin_hash, failed_count = 0, locked_until = null, day_failed_count = 0, day_window_start = null $f$;
-- anon_sub: the anon role with a JWT that carries a user's sub (what the kiosk functions must refuse).
create function pg_temp.anon_sub(p_who text) returns void language plpgsql as $f$
begin
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', pg_temp.id(p_who), 'role', 'anon')::text, true);
  perform set_config('role', 'anon', true);
end $f$;
grant execute on function pg_temp.anon_sub(text) to public;
-- locset: a location's time clock settings (owner rights).
create function pg_temp.locset(p_loc text, p_mode text, p_lat numeric, p_lng numeric, p_radius integer default 150,
                               p_phone boolean default true) returns void language sql as $f$
  insert into public.time_clock_location_settings (location_id, organization_id, geo_mode, latitude, longitude, radius_m,
                                                   phone_clock_in)
  select l.id, l.organization_id, p_mode, p_lat, p_lng, p_radius, p_phone from public.locations l where l.id = pg_temp.id(p_loc)
  on conflict (location_id) do update
    set geo_mode = excluded.geo_mode, latitude = excluded.latitude, longitude = excluded.longitude,
        radius_m = excluded.radius_m, phone_clock_in = excluded.phone_clock_in $f$;
-- lpunch: a closed punch id(p_key) from p_from to p_to local time on p_day at the location (owner rights).
create function pg_temp.lpunch(p_key text, p_person text, p_loc text, p_day date, p_from time, p_to time,
                               p_break integer default 0) returns uuid language sql as $f$
  select pg_temp.punch(p_key, p_person, p_loc, (p_day + p_from) at time zone l.timezone, (p_day + p_to) at time zone l.timezone,
                       p_break)
  from public.locations l where l.id = pg_temp.id(p_loc) $f$;
-- shove: move a person's closed punches p_days back (owner), so a new clock in at now() is free.
create function pg_temp.shove(p_person text, p_days integer) returns void language sql as $f$
  update public.time_punches p
  set clock_in_at = p.clock_in_at - make_interval(days => p_days), clock_out_at = p.clock_out_at - make_interval(days => p_days)
  where p.person_id = pg_temp.id(p_person) and p.clock_out_at is not null $f$;
-- END P5E SETUP

-- Organization A: biweekly from Sunday 2026-01-04, workweeks from Wednesday, 40 hours. Pay periods P1 = 2026-10-25 to
-- 2026-11-07 and P2 = 2026-11-08 to 2026-11-21. The workweek Wed 2026-11-04 to Tue 2026-11-10 crosses the boundary.
-- Staff A1 works at A1 (New York) and A2 (Chicago):
--   w1 A1 Wed 11-04 08-18 (600)  w2 A1 Thu 11-05 08-18 (600)  w3 A1 Fri 11-06 08-18 break 30 (570)
--   w4 A2 Sat 11-07 08-18 (600, running 2370)  | P2: w5 A1 Sun 11-08 08-16 (480, running 2850: 450 overtime)
--   w6 A2 Mon 11-09 08-10 (120, all overtime)  w7 A1 Wed 11-11 09-17 (480, a new workweek: none)
insert into public.time_clock_settings (organization_id, pay_period_kind, pay_period_anchor, week_starts_on, weekly_overtime_minutes)
values (pg_temp.id('org_a'), 'biweekly', date '2026-01-04', 3, 2400);
select pg_temp.lpunch('w1', 'p_staff_a1', 'loc_a1', date '2026-11-04', time '08:00', time '18:00');
select pg_temp.lpunch('w2', 'p_staff_a1', 'loc_a1', date '2026-11-05', time '08:00', time '18:00');
select pg_temp.lpunch('w3', 'p_staff_a1', 'loc_a1', date '2026-11-06', time '08:00', time '18:00', 30);
select pg_temp.lpunch('w4', 'p_staff_a1', 'loc_a2', date '2026-11-07', time '08:00', time '18:00');
select pg_temp.lpunch('w5', 'p_staff_a1', 'loc_a1', date '2026-11-08', time '08:00', time '16:00');
select pg_temp.lpunch('w6', 'p_staff_a1', 'loc_a2', date '2026-11-09', time '08:00', time '10:00');
select pg_temp.lpunch('w7', 'p_staff_a1', 'loc_a1', date '2026-11-11', time '09:00', time '17:00');
-- Staff A2 at A2 in P2: one short shift, and an open punch (no overtime counted while open).
select pg_temp.lpunch('x1', 'p_staff_a2', 'loc_a2', date '2026-11-10', time '09:00', time '13:00');
insert into public.time_punches (id, organization_id, location_id, person_id, clock_in_at, source, client_submission_id)
values (pg_temp.id('x_open'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('p_staff_a2'),
        timestamptz '2026-11-12 09:00-06', 'app', gen_random_uuid());
-- Staff B1 in organization B in P2 (never in A's report).
select pg_temp.lpunch('y1', 'p_staff_b1', 'loc_b1', date '2026-11-09', time '09:00', time '17:00');
-- employee numbers on the printout
update public.people set employee_number = 'E-100' where id = pg_temp.id('p_staff_a1');

-- ===========================================================================
-- Overtime per punch
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$(select string_agg(worked_minutes || '/' || overtime_minutes, ',' order by clock_in_at)
                       from public.timesheet_detail(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-10-25'))$$),
  '600/0,600/0,570/0', 'P1 at A1: no overtime yet (running 1770)');
select is(pg_temp.v($$(select string_agg(worked_minutes || '/' || overtime_minutes, ',' order by clock_in_at)
                       from public.timesheet_detail(pg_temp.id('loc_a2'), pg_temp.id('p_staff_a1'), date '2026-10-25'))$$),
  '600/0', 'P1 at A2: none (running 2370)');
select is(pg_temp.v($$(select string_agg(worked_minutes || '/' || overtime_minutes, ',' order by clock_in_at)
                       from public.timesheet_detail(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08'))$$),
  '480/450,480/0', 'P2 at A1: the Sunday after the boundary goes past 40 hours (450 overtime); the next workweek starts again');
select is(pg_temp.v($$(select string_agg(worked_minutes || '/' || overtime_minutes, ',' order by clock_in_at)
                       from public.timesheet_detail(pg_temp.id('loc_a2'), pg_temp.id('p_staff_a1'), date '2026-11-08'))$$),
  '120/120', 'P2 at A2: the Monday is all overtime (the week counts both locations)');
select is(pg_temp.v($$(select row(worked_minutes, regular_minutes, overtime_minutes, break_minutes, punch_count)::text
                       from public.timesheet_status(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08'))$$),
  '(960,510,450,0,2)', 'P2 at A1 totals: 960 worked = 510 regular + 450 overtime');
select is(pg_temp.v($$(select row(worked_minutes, regular_minutes, overtime_minutes, break_minutes, punch_count)::text
                       from public.timesheet_status(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-10-25'))$$),
  '(1770,1770,0,30,3)', 'P1 at A1 totals, with the break');
select is(pg_temp.v($$(select row(punch_count, open_punches, worked_minutes, overtime_minutes)::text
                       from public.timesheet_status(pg_temp.id('loc_a2'), pg_temp.id('p_staff_a2'), date '2026-11-08'))$$),
  '(2,1,240,0)', 'an open punch counts as 0 minutes and shows in open_punches');

-- ===========================================================================
-- payroll_report
-- ===========================================================================
select is(pg_temp.v($$(select string_agg(row(location_name, first_name, employee_number, regular_minutes, overtime_minutes, break_minutes,
                                             worked_minutes, status, approved_by_name, open_punches)::text, ';'
                                         order by location_name, last_name)
                       from public.payroll_report(pg_temp.id('org_a'), null, date '2026-11-08'))$$),
  '("A1 Arena",Sam,E-100,510,450,0,960,open,,0);("A2 Centre",Sam,E-100,0,120,0,120,open,,0);("A2 Centre",Sue,,240,0,0,240,open,,1)',
  'the organization''s printout: one row per person and location, live totals, open punches');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), pg_temp.id('loc_a1'), date '2026-11-08'))$$), '1',
  'one location only');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), null, date '2026-11-09'))$$),
  'ERR 22023 that is not the start of a pay period', 'the printout needs the start of a period');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), pg_temp.id('loc_b1'), date '2026-11-08'))$$),
  'ERR 42501 not allowed', 'a location of another organization is refused');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_b'), null, date '2026-11-08'))$$),
  'ERR 42501 not allowed', 'and another organization''s printout');
select is(pg_temp.v($$public.approve_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08')$$) ~ '^[0-9a-f-]{36}$', true,
  'the organization admin approves staff A1''s P2 at A1');
select is(pg_temp.v($$(select row(status, regular_minutes, overtime_minutes, approved_by_name, approved_at is not null)::text
                       from public.payroll_report(pg_temp.id('org_a'), pg_temp.id('loc_a1'), date '2026-11-08'))$$),
  '(approved,510,450,"Olive OrgAdminA",t)', 'the printout shows approved, the snapshot and who approved');
select pg_temp.act_as('postgres');
update public.time_punches set clock_out_at = clock_out_at + interval '1 hour' where id = pg_temp.id('w7');  -- behind the rules
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$(select worked_minutes::text from public.payroll_report(pg_temp.id('org_a'), pg_temp.id('loc_a1'), date '2026-11-08'))$$),
  '960', 'an approved row prints the frozen snapshot, not the live punches');

-- ===========================================================================
-- No overtime setting; a different workweek
-- ===========================================================================
select pg_temp.act_as('postgres');
update public.time_clock_settings set weekly_overtime_minutes = null where organization_id = pg_temp.id('org_a');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$(select row(regular_minutes, overtime_minutes)::text
                       from public.timesheet_status(pg_temp.id('loc_a2'), pg_temp.id('p_staff_a1'), date '2026-11-08'))$$),
  '(120,0)', 'no weekly limit: no overtime');
select pg_temp.act_as('postgres');
update public.time_clock_settings set weekly_overtime_minutes = 2400, week_starts_on = 0 where organization_id = pg_temp.id('org_a');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$(select row(regular_minutes, overtime_minutes)::text
                       from public.timesheet_status(pg_temp.id('loc_a2'), pg_temp.id('p_staff_a1'), date '2026-11-08'))$$),
  '(120,0)', 'Sunday workweeks: the boundary splits the week, so no overtime on the Monday');

-- ===========================================================================
-- Who may read it
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), pg_temp.id('loc_a1'), date '2026-11-08'))$$), '1',
  'a time_clock admin at A1 prints A1');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), pg_temp.id('loc_a2'), date '2026-11-08'))$$),
  'ERR 42501 not allowed', 'but not A2');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), null, date '2026-11-08'))$$),
  'ERR 42501 not allowed', 'and not every location (organization scope only)');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), null, date '2026-11-08'))$$),
  'ERR 42501 not allowed', 'a location-scope admin cannot print the whole organization');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), null, date '2026-11-08'))$$),
  'ERR 42501 not allowed', 'the organization admin at aal1 cannot print');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), pg_temp.id('loc_a1'), date '2026-11-08'))$$),
  'ERR 42501 not allowed', 'staff cannot print payroll');
select is(pg_temp.v($$(select string_agg(location_name || ':' || worked_minutes || '/' || overtime_minutes || ':' || status, ',' order by location_name)
                       from public.my_timesheets(date '2026-11-08'))$$),
  'A1 Arena:960/450:approved', 'staff A1''s own timesheets show A1 only (time_clock view at A1; none at A2)');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$(select string_agg(first_name, ',') from public.payroll_report(pg_temp.id('org_b'), null, date '2026-11-08'))$$),
  'Bo', 'organization B''s printout has only organization B');
select pg_temp.act_as('u_platform');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), null, date '2026-11-08'))$$), '3',
  'a platform admin (aal2) can print it');
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), null, date '2026-11-08'))$$),
  'ERR 42501 permission denied for function payroll_report', 'anon cannot call payroll_report');
select pg_temp.act_as('service_role');
select is(pg_temp.v($$(select count(*) from public.payroll_report(pg_temp.id('org_a'), null, date '2026-11-08'))$$),
  'ERR 42501 not signed in', 'the server key without a user is refused');

-- ===========================================================================
-- payroll_export (20261227000200): the same rows as a file, unapproved hours left out, every file audited
-- ===========================================================================
select pg_temp.act_as('postgres');
create function pg_temp.pe(p_loc text, p_unapproved boolean default false, p_layout text default 'people', p_format text default 'csv',
                           p_org text default 'org_a', p_start date default date '2026-11-08') returns text language sql volatile as $f$
  select pg_temp.v(format('public.payroll_export(%L, %L, %L, %L, %L, %L)', pg_temp.id(p_org),
                          case when p_loc is not null then pg_temp.id(p_loc) end, p_start, p_layout, p_format, p_unapproved)) $f$;
grant execute on function pg_temp.pe(text, boolean, text, text, text, date) to public;
create function pg_temp.exports() returns bigint language sql stable security definer set search_path = '' as $f$
  select count(*) from public.audit_log a where a.action = 'view' and a.new_row ->> 'report' = 'payroll' $f$;
grant execute on function pg_temp.exports() to public;

select pg_temp.act_as('u_orgadmin_a');
create temp table pe_got as select pg_temp.pe(null)::jsonb as j;
select is((select string_agg(x ->> 'first_name' || '/' || (x ->> 'location_name') || '/' || (x ->> 'employee_number') || '/'
                             || (x ->> 'regular_minutes') || '/' || (x ->> 'overtime_minutes') || '/' || (x ->> 'status'), ',')
           from pe_got, jsonb_array_elements(j -> 'rows') x), 'Sam/A1 Arena/E-100/510/450/approved',
  'only approved hours go in the file, from the frozen snapshot');
select is((select j ->> 'left_out' || ' ' || (j ->> 'period_start') || ' ' || (j ->> 'period_end') from pe_got), '2 2026-11-08 2026-11-21',
  'it says how many lines were left out, and the period');
select is((select string_agg(k, ',' order by k collate "C") from pe_got, jsonb_object_keys(j -> 'rows' -> 0) k),
  'employee_number,first_name,last_name,location_name,open_punches,overtime_minutes,regular_minutes,status,worked_minutes', 'no id and no approver in a row');
select is(jsonb_array_length(pg_temp.pe(null, true)::jsonb -> 'rows'), 3, 'asked for, the lines that are not approved are in it');
select is(pg_temp.pe('loc_a2')::jsonb ->> 'location_name', 'A2 Centre', 'one location: its name');
select is(pg_temp.exports(), 3::bigint, 'each file wrote one audit row');
select pg_temp.act_as('postgres');
select is((select new_row - 'include_unapproved' from public.audit_log a where a.new_row ->> 'report' = 'payroll' order by a.id limit 1),
  '{"exported": "csv", "report": "payroll", "layout": "people", "from": "2026-11-08", "rows": 1, "left_out": 2}'::jsonb,
  'the audit row holds the period and counts, no name and no hours');
select is((select actor_person_id from public.audit_log a where a.new_row ->> 'report' = 'payroll' order by a.id limit 1), pg_temp.id('p_orgadmin_a'), 'and who took it');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.pe('loc_a1', p_layout => 'other'), 'ERR 22023 unknown payroll file', 'an unknown layout is refused');
select is(pg_temp.pe('loc_a1', p_format => 'pdf'), 'ERR 22023 unknown file type', 'an unknown file type is refused');
select is(pg_temp.pe('loc_a1', p_start => date '2026-11-09'), 'ERR 22023 that is not the start of a pay period', 'the period must start a pay period');
select is(pg_temp.pe('loc_b1'), 'ERR 42501 not allowed', 'a location of another organization is refused');
select is(pg_temp.pe(null, p_org => 'org_b'), 'ERR 42501 not allowed', 'and another organization');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.pe(null), 'ERR 42501 not allowed', 'the organization admin at aal1 gets no file');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.pe(null), 'ERR 42501 not allowed', 'a manager without organization scope gets no file for every location');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.pe('loc_a1'), 'ERR 42501 not allowed', 'staff get no payroll file');
select pg_temp.act_as('anon');
select is(pg_temp.pe('loc_a1'), 'ERR 42501 permission denied for function payroll_export', 'anon cannot call it');
select pg_temp.act_as('service_role');
select is(pg_temp.pe('loc_a1'), 'ERR 42501 not signed in', 'the server key without a user is refused');
select is(pg_temp.exports(), 3::bigint, 'no refused call wrote an audit row');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
