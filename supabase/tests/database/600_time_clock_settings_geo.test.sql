-- Slice 5e (20261221000300_timesheets_and_kiosk): the pay period and overtime settings (organization) and the clock settings
-- of a location (the location check, phones may clock in), pay periods, and the location check at clock in and clock out:
-- off / record / require, inside / outside / unavailable, distances and accuracy kept as whole metres, never a coordinate.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(91);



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

-- The location check fixture: A1's map point (New York), radius 150 m. 0.001 degree of latitude is about 111 m.
-- ===========================================================================
-- time_clock_settings_get / set_time_clock_settings
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select row(pay_period_kind, pay_period_anchor, week_starts_on, weekly_overtime_minutes, is_default)::text
                       from public.time_clock_settings_get(pg_temp.id('org_a')))$$),
  '(biweekly,2026-01-04,0,2400,t)', 'staff A1 reads the defaults (biweekly from Sunday 2026-01-04, 40 hours, is_default)');
select is(pg_temp.v($$(select count(*) from public.time_clock_settings_get(pg_temp.id('org_b')))$$), 'ERR 42501 not allowed',
  'staff A1 cannot read organization B''s settings');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'weekly', date '2026-01-04', 0, 2400)$$),
  'ERR 42501 not allowed', 'staff cannot change the pay period');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'weekly', date '2026-01-04', 0, 2400)$$),
  'ERR 42501 not allowed', 'a location-scope admin cannot change the organization''s pay period');
select pg_temp.act_as('u_noaccount');
select is(pg_temp.v($$(select count(*) from public.time_clock_settings_get(pg_temp.id('org_a')))$$), 'ERR 42501 not allowed',
  'a user without an account cannot read the settings');
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select count(*) from public.time_clock_settings_get(pg_temp.id('org_a')))$$),
  'ERR 42501 permission denied for function time_clock_settings_get', 'anon cannot call time_clock_settings_get');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'weekly', date '2026-01-04', 0, 2400)$$),
  'ERR 42501 not allowed', 'the organization admin at aal1 cannot change the settings');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'fortnightly', date '2026-01-04', 0, 2400)$$),
  'ERR 22023 choose a pay period', 'an unknown pay period kind is refused');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'biweekly', null, 0, 2400)$$),
  'ERR 22023 choose the first day of a pay period', 'a biweekly pay period needs its first day');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'weekly', 'infinity'::date, 0, 2400)$$),
  'ERR 22023 choose the first day of a pay period', 'an infinite first day is refused');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'weekly', date '2026-01-04', 7, 2400)$$),
  'ERR 22023 choose a week start', 'a week start outside 0..6 is refused');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'weekly', date '2026-01-04', 0, 59)$$),
  'ERR 22023 overtime is 1 to 168 hours a week, or none', 'overtime under one hour a week is refused');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'weekly', date '2026-01-04', 0, 10081)$$),
  'ERR 22023 overtime is 1 to 168 hours a week, or none', 'overtime over 168 hours a week is refused');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'semimonthly', null, 1, null)$$), '',
  'the organization admin sets semimonthly periods, Monday weeks, no overtime (the anchor is kept)');
select is(pg_temp.oval($$(select row(pay_period_kind, pay_period_anchor, week_starts_on, weekly_overtime_minutes)::text
                          from public.time_clock_settings where organization_id = pg_temp.id('org_a'))$$),
  '(semimonthly,2026-01-04,1,)', 'one settings row for organization A, as set');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select is_default::text from public.time_clock_settings_get(pg_temp.id('org_a')))$$), 'false',
  'staff A1 now reads the organization''s own settings (is_default false)');
select is(pg_temp.v($$(select row(starts_on, ends_on)::text from public.pay_period_for(pg_temp.id('org_a'), date '2026-02-16'))$$),
  '(2026-02-16,2026-02-28)', 'semimonthly: the 16th to the end of the month');
select is(pg_temp.v($$(select row(starts_on, ends_on)::text from public.pay_period_for(pg_temp.id('org_a'), date '2026-02-15'))$$),
  '(2026-02-01,2026-02-15)', 'semimonthly: the 1st to the 15th');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'monthly', null, 0, 2400)$$), '', 'monthly periods');
select is(pg_temp.v($$(select row(starts_on, ends_on)::text from public.pay_period_for(pg_temp.id('org_a'), date '2028-02-10'))$$),
  '(2028-02-01,2028-02-29)', 'monthly: the calendar month (a leap February)');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'weekly', date '2026-01-04', 0, 2400)$$), '', 'weekly periods');
select is(pg_temp.v($$(select row(starts_on, ends_on)::text from public.pay_period_for(pg_temp.id('org_a'), date '2026-01-03'))$$),
  '(2025-12-28,2026-01-03)', 'weekly: a date before the anchor falls in the week before it');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'biweekly', date '2026-01-04', 0, 2400)$$), '',
  'back to biweekly');
select is(pg_temp.v($$(select row(starts_on, ends_on)::text from public.pay_period_for(pg_temp.id('org_a'), date '2026-11-21'))$$),
  '(2026-11-08,2026-11-21)', 'biweekly: the last day of a period');
select is(pg_temp.v($$(select row(starts_on, ends_on)::text from public.pay_period_for(pg_temp.id('org_a'), date '2026-11-22'))$$),
  '(2026-11-22,2026-12-05)', 'biweekly: the first day of the next');
select is(pg_temp.v($$(select count(*) from public.pay_period_for(pg_temp.id('org_a'), null))$$), 'ERR 22023 invalid date',
  'pay_period_for: a null date is refused');
select is(pg_temp.v($$(select count(*) from public.pay_period_for(pg_temp.id('org_a'), '-infinity'::date))$$), 'ERR 22023 invalid date',
  'pay_period_for: an infinite date is refused');
select is(pg_temp.v($$(select string_agg(starts_on::text || ':' || is_current::text, ',' order by starts_on desc)
                       from public.pay_periods_near(pg_temp.id('org_a'), date '2026-11-10'))$$),
  '2026-11-22:false,2026-11-08:true,2026-10-25:false,2026-10-11:false,2026-09-27:false,2026-09-13:false,2026-08-30:false,2026-08-16:false',
  'pay_periods_near: one after, the one holding the date (is_current), six before');
select is(pg_temp.v($$(select string_agg(starts_on::text, ',') from public.pay_periods_near(pg_temp.id('org_a'), date '2026-11-10'))$$),
  '2026-11-22,2026-11-08,2026-10-25,2026-10-11,2026-09-27,2026-09-13,2026-08-30,2026-08-16', 'pay_periods_near: newest first');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$(select count(*) from public.pay_period_for(pg_temp.id('org_a'), date '2026-11-10'))$$), 'ERR 42501 not allowed',
  'organization B''s admin cannot read organization A''s pay periods');
select is(pg_temp.v($$(select count(*) from public.pay_periods_near(pg_temp.id('org_a'), date '2026-11-10'))$$), 'ERR 42501 not allowed',
  'or the periods near a date');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select is(pg_temp.fill('time_clock_settings', 'u_orgadmin_a'), 30::bigint, 'time_clock_settings: 30 changes per 10 minutes');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.set_time_clock_settings(pg_temp.id('org_a'), 'biweekly', date '2026-01-04', 0, 2400)$$),
  'ERR PT429 slow down', 'the 31st settings change is refused (PT429)');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- time_clock_location_settings_get / set_time_clock_location_settings
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select row(geo_mode, radius_m, phone_clock_in, latitude, longitude)::text
                       from public.time_clock_location_settings_get(pg_temp.id('loc_a1')))$$),
  '(off,150,t,,)', 'no row: the location check is off, 150 m, phones may clock in');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'require', 40.7128, -74.006, 150, true)$$),
  'ERR 42501 not allowed', 'staff cannot change a location''s clock settings');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v($$(select count(*) from public.time_clock_location_settings_get(pg_temp.id('loc_a1')))$$), 'ERR 42501 not allowed',
  'staff A2 cannot read A1''s clock settings');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'off', null, null, 150, true)$$),
  'ERR 42501 not allowed', 'organization B''s admin cannot change A1');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'strict', 40.7128, -74.006, 150, true)$$),
  'ERR 22023 choose off, record or require', 'an unknown check mode is refused');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'require', null, null, 150, true)$$),
  'ERR 22023 set the location''s map point first', 'record or require needs the map point');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'require', 91, -74.006, 150, true)$$),
  'ERR 22023 invalid location', 'a latitude past 90 is refused');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'require', 40.7128, null, 150, true)$$),
  'ERR 22023 invalid location', 'a latitude without a longitude is refused');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'require', 'NaN'::float8, -74.006, 150, true)$$),
  'ERR 22023 invalid location', 'NaN is refused');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'require', 40.7128, -74.006, 24, true)$$),
  'ERR 22023 the circle is 25 to 5000 metres', 'a circle under 25 m is refused');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'require', 40.7128, -74.006, 5001, true)$$),
  'ERR 22023 the circle is 25 to 5000 metres', 'a circle over 5000 m is refused');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'require', 40.71280049, -74.006, 150, true)$$), '',
  'the manager (time_clock admin at A1) turns the check on: require');
select is(pg_temp.v($$(select row(geo_mode, radius_m, phone_clock_in, latitude, longitude)::text
                       from public.time_clock_location_settings_get(pg_temp.id('loc_a1')))$$),
  '(require,150,t,40.7128,-74.006)', 'the admin reads the map point back (rounded to 6 places)');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select row(geo_mode, radius_m, phone_clock_in, latitude, longitude)::text
                       from public.time_clock_location_settings_get(pg_temp.id('loc_a1')))$$),
  '(require,150,t,,)', 'staff read the mode and the circle, never the map point');

-- ===========================================================================
-- The location check at clock in (require)
-- ===========================================================================
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$),
  'ERR 22023 turn on location to clock in here', 'require: no position is refused');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid(), 40.7138, -74.006, 1500)$$),
  'ERR 22023 turn on location to clock in here', 'require: an accuracy worse than 1000 m counts as unavailable');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid(), 40.7138, -74.006, null)$$),
  'ERR 22023 turn on location to clock in here', 'require: no accuracy counts as unavailable');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid(), 'NaN'::float8, -74.006, 10)$$),
  'ERR 22023 turn on location to clock in here', 'require: NaN counts as unavailable');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid(), 40.7228, -74.006, 10)$$),
  'ERR 22023 you need to be at A1 Arena to clock in', 'require: about 1.1 km away is refused');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid(), 40.7155, -74.006, 500)$$),
  'ERR 22023 you need to be at A1 Arena to clock in', 'require: 300 m away is outside even with a poor accuracy (allowance at most 100 m)');
select is(pg_temp.ocnt('time_punches', format('person_id = %L', pg_temp.id('p_staff_a1'))), 0::bigint, 'the refusals wrote no punch');
select is(pg_temp.keep('g1', $$public.clock_in(pg_temp.id('loc_a1'), null, pg_temp.id('g1_csid'), 40.714633, -74.006, 80.4)$$) ~ '^[0-9a-f-]{36}$',
  true, 'require: 204 m away with 80 m accuracy is inside (150 + 80)');
select is(pg_temp.oval(format($$(select row(clock_in_geo, clock_in_distance_m, clock_in_accuracy_m, source, kiosk_id)::text
                                 from public.time_punches where id = %L)$$, pg_temp.gid('g1'))),
  '(inside,204,80,app,)', 'the punch keeps inside, 204 m and 80 m (whole metres), nothing else');
select pg_temp.act_as('postgres');
select pg_temp.back('p_staff_a1', interval '2 hours');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format($$public.clock_out(%L, 0, gen_random_uuid(), 40.7228, -74.006, 12)$$, pg_temp.gid('g1'))), pg_temp.gid('g1')::text,
  'clock out 1.1 km away is never refused');
select is(pg_temp.oval(format($$(select row(clock_out_geo, clock_out_distance_m, clock_out_accuracy_m, clock_out_kiosk_id)::text
                                 from public.time_punches where id = %L)$$, pg_temp.gid('g1'))),
  '(outside,1112,12,)', 'and is recorded: outside, 1112 m, 12 m');
select is(pg_temp.v($$(select row(clock_in_geo, clock_out_geo, off_site, kiosk_name)::text from public.my_punches(current_date - 1, current_date + 1)
                       where punch_id = pg_temp.gid('g1'))$$),
  '(inside,outside,t,)', 'my_punches shows the check and off_site (either end outside)');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select row(clock_in_geo, clock_out_geo, off_site, kiosk_name)::text
                       from public.time_clock_day(pg_temp.id('loc_a1'), ((now() - interval '2 hours') at time zone 'America/New_York')::date)
                       where punch_id = pg_temp.gid('g1'))$$),
  '(inside,outside,t,)', 'time_clock_day shows the same columns to the admin');

-- ===========================================================================
-- record and off
-- ===========================================================================
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'record', 40.7128, -74.006, 150, true)$$), '',
  'the manager switches A1 to record');
select pg_temp.act_as('postgres');
select pg_temp.shove('p_staff_a1', 2);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.keep('g2', $$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid(), 40.7228, -74.006, 12)$$) ~ '^[0-9a-f-]{36}$',
  true, 'record: 1.1 km away is allowed');
select is(pg_temp.oval(format($$(select row(clock_in_geo, clock_in_distance_m, clock_in_accuracy_m)::text from public.time_punches where id = %L)$$,
                              pg_temp.gid('g2'))),
  '(outside,1112,12)', 'record: and stored as outside, 1112 m');
select pg_temp.act_as('postgres');
select pg_temp.back('p_staff_a1', interval '1 hour');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format($$public.clock_out(%L, 0, gen_random_uuid())$$, pg_temp.gid('g2'))), pg_temp.gid('g2')::text,
  'record: clock out with no position');
select is(pg_temp.oval(format($$(select row(clock_out_geo, clock_out_distance_m, clock_out_accuracy_m)::text from public.time_punches where id = %L)$$,
                              pg_temp.gid('g2'))),
  '(unavailable,,)', 'record: no position is stored as unavailable');
select pg_temp.act_as('postgres');
select pg_temp.shove('p_staff_a1', 2);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.keep('g3', $$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid())$$) ~ '^[0-9a-f-]{36}$',
  true, 'record: no position is allowed too');
select is(pg_temp.oval(format($$(select row(clock_in_geo, clock_in_distance_m, clock_in_accuracy_m)::text from public.time_punches where id = %L)$$,
                              pg_temp.gid('g3'))),
  '(unavailable,,)', 'record: and stored as unavailable');
select pg_temp.act_as('postgres');
select pg_temp.back('p_staff_a1', interval '1 hour');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format($$public.clock_out(%L, 0, gen_random_uuid())$$, pg_temp.gid('g3'))), pg_temp.gid('g3')::text, 'and clocks out');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'off', 40.7128, -74.006, 150, false)$$), '',
  'the manager turns the check off and phones off (kiosk only)');
select pg_temp.act_as('postgres');
select pg_temp.shove('p_staff_a1', 2);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid(), 40.7128, -74.006, 5)$$),
  'ERR 22023 clock in at the kiosk here', 'phones off: a phone cannot clock in at A1');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'off', 40.7128, -74.006, 150, true)$$), '',
  'phones back on');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.keep('g4', $$public.clock_in(pg_temp.id('loc_a1'), null, gen_random_uuid(), 40.7228, -74.006, 5)$$) ~ '^[0-9a-f-]{36}$',
  true, 'off: a position far away does not matter');
select is(pg_temp.oval(format($$(select row(clock_in_geo, clock_in_distance_m, clock_in_accuracy_m)::text from public.time_punches where id = %L)$$,
                              pg_temp.gid('g4'))),
  '(not_checked,,)', 'off: not_checked, and nothing about the position is kept');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.set_time_clock_location_settings(pg_temp.id('loc_a1'), 'require', 40.7128, -74.006, 150, false)$$), '',
  'require and kiosk only while staff A1 is clocked in');
select pg_temp.act_as('postgres');
select pg_temp.back('p_staff_a1', interval '1 hour');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v(format($$public.clock_out(%L, 0, gen_random_uuid())$$, pg_temp.gid('g4'))), pg_temp.gid('g4')::text,
  'a phone can still clock out (kiosk only and require never trap anyone clocked in)');
select is(pg_temp.oval(format($$(select clock_out_geo from public.time_punches where id = %L)$$, pg_temp.gid('g4'))), 'unavailable',
  'and the missing position is recorded');

-- ===========================================================================
-- Never a coordinate; the tables
-- ===========================================================================
select is(pg_temp.oval($$(select count(*) from public.audit_log where (coalesce(new_row::text, '') || coalesce(old_row::text, '')) ~ '40\.7228|40\.714633')$$),
  '0', 'no reported position (40.7228, 40.714633) is in the audit log');
select is(pg_temp.oval($$(select count(*) from public.outbox_events where payload::text ~ '40\.7228|40\.714633')$$), '0',
  'or in the outbox');
select is(pg_temp.oval($$(select string_agg(c.table_name || '.' || c.column_name, ', ' order by c.table_name, c.column_name)
                          from information_schema.columns c
                          where c.table_schema = 'public' and c.column_name ~ '(latitude|longitude|coord|_geo$|^lat|^lng|^lon)')$$),
  'time_clock_location_settings.latitude, time_clock_location_settings.longitude, time_punches.clock_in_geo, time_punches.clock_out_geo',
  'the only coordinates in public are the location''s map point; punches keep the result only');
select is(pg_temp.oval($$(select count(*) from public.time_clock_location_settings where location_id = pg_temp.id('loc_a1'))$$), '1',
  'one settings row per location');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.cnt('time_clock_location_settings'), 1::bigint, 'the manager reads A1''s settings row');
select is(pg_temp.cnt('time_clock_settings'), 1::bigint, 'and organization A''s settings row (any time_clock viewer)');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('time_clock_location_settings'), 0::bigint, 'staff read no location settings row (admins only; staff use the RPC)');
select is(pg_temp.cnt('time_clock_settings'), 1::bigint, 'staff read their organization''s settings row');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('time_clock_location_settings'), 0::bigint, 'organization B''s admin reads no A row');
select is(pg_temp.cnt('time_clock_settings'), 0::bigint, 'organization B''s admin reads no A settings');
select is(pg_temp.try($$update public.time_clock_settings set week_starts_on = 3$$), '42501', 'no direct update of the settings');
select is(pg_temp.try($$delete from public.time_clock_location_settings$$), '42501', 'no direct delete of location settings');
select is(pg_temp.try($$insert into public.time_clock_settings (organization_id) values (pg_temp.id('org_b'))$$), '42501',
  'no direct insert of settings');
select pg_temp.act_as('postgres');
select isnt(pg_temp.try($$update public.time_clock_location_settings set organization_id = pg_temp.id('org_b')$$), 'ok',
  'the tenant columns cannot move (immutable, composite FK)');
select is(pg_temp.try($$update public.time_clock_location_settings set latitude = null, longitude = null$$), '23514',
  'the table itself refuses record or require without a map point');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
