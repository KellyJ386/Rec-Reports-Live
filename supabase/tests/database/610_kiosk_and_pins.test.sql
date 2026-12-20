-- Slice 5e (20261220000100_timesheets_and_kiosk): kiosk PINs (set, status, clear, the PIN rules, never readable), kiosks
-- (create with a one-time token, list, revoke, unlock), the four kiosk functions (anon only, the token first, no signed-in
-- caller), one tap one punch (a replayed submission id), the lockouts (5 wrong in a row lock the person for 15 minutes, 10 in
-- a day turn the PIN off, 20 on a kiosk in an hour lock the kiosk) whose counts survive because a wrong PIN is a returned
-- result and never a raise, the dummy hash for unknown people, the write limits, and no table privilege for service_role.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(125);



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

-- Staff A1 also works at A2 here (so they are on both kiosks' rosters). Staff A2 has a PIN set by the owner.
insert into public.role_assignments (id, organization_id, person_id, role_id, location_id)
values (pg_temp.id('ra_staff_a1_a2'), pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.sys_role('staff'), pg_temp.id('loc_a2'));
select pg_temp.pin('p_staff_a2', '2580');
select pg_temp.pin('p_locadmin_a1', '8642');
select pg_temp.kiosk('ka2', 'loc_a2', 'p_orgadmin_a');
create temp table toks (k text primary key, kiosk_id uuid, token text);
grant all on toks to public;
create function pg_temp.tk(p_k text) returns text language sql stable as $f$ select token from toks where k = p_k $f$;
grant execute on function pg_temp.tk(text) to public;
-- kres: the result of one kiosk_check (run as anon).
create function pg_temp.kres(p_token text, p_person uuid, p_pin text) returns text language sql volatile as $f$
  select result from public.kiosk_check(p_token, p_person, p_pin) $f$;
grant execute on function pg_temp.kres(text, uuid, text) to public;
-- pinrow / krow: a PIN's counters, a kiosk's counters (owner).
create function pg_temp.pinrow(p_person text) returns text language sql stable security definer set search_path = '' as $f$
  select row(x.failed_count, x.day_failed_count, x.locked_until is not null)::text from public.time_clock_pins x
  where x.person_id = pg_temp.id(p_person) $f$;
grant execute on function pg_temp.pinrow(text) to public;
create function pg_temp.krow(p_kiosk uuid) returns text language sql stable security definer set search_path = '' as $f$
  select row(k.failed_pins_count, k.locked_until is not null)::text from public.time_clock_kiosks k where k.id = p_kiosk $f$;
grant execute on function pg_temp.krow(uuid) to public;

-- ===========================================================================
-- set_my_time_clock_pin / my_time_clock_pin
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '482')$$), 'ERR 22023 a PIN is 4 to 8 digits', 'a PIN has at least 4 digits');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '123456780')$$), 'ERR 22023 a PIN is 4 to 8 digits', 'and at most 8');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '48a1')$$), 'ERR 22023 a PIN is 4 to 8 digits', 'digits only');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), null)$$), 'ERR 22023 a PIN is 4 to 8 digits', 'not null');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '1234')$$), 'ERR 22023 choose a harder PIN', 'not a run up');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '98765')$$), 'ERR 22023 choose a harder PIN', 'not a run down');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '777777')$$), 'ERR 22023 choose a harder PIN', 'not one digit repeated');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '4821')$$), '', 'staff A1 sets a PIN');
select is(pg_temp.oval($$(select pin_hash like '$2a$08$%' and pin_hash !~ '4821' and length(pin_hash) = 60
                          from public.time_clock_pins where person_id = pg_temp.id('p_staff_a1'))$$), 'true',
  'only a bcrypt hash (cost 8) is kept');
select is(pg_temp.v($$(select row(has_pin, locked_until, set_at is not null)::text from public.my_time_clock_pin(pg_temp.id('org_a')))$$),
  '(t,,t)', 'my_time_clock_pin: has a PIN, not locked');
select is(pg_temp.v($$(select count(*) from public.my_time_clock_pin(pg_temp.id('org_b')))$$), 'ERR 42501 not allowed',
  'no PIN status in another organization');
select is(pg_temp.cnt('time_clock_pins'), -1::bigint, 'nobody signed in can read the PIN table');
select is(pg_temp.try($$update public.time_clock_pins set failed_count = 0$$), '42501', 'or write it');
select is(pg_temp.oval($$(select count(*) from public.audit_log where table_name = 'time_clock_pins' and new_row->>'event' = 'pin_set'
                          and row_id = pg_temp.id('p_staff_a1')::text)$$), '1', 'a pin_set audit row is written by hand');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '4821')$$), 'ERR 42501 not allowed',
  'organization B''s admin cannot set a PIN in organization A');
select pg_temp.act_as('anon');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '4821')$$),
  'ERR 42501 permission denied for function set_my_time_clock_pin', 'anon cannot set a PIN');

-- ===========================================================================
-- clear_time_clock_pin / time_clock_pin_people
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.clear_time_clock_pin(pg_temp.id('p_staff_a2'))$$), 'ERR 42501 not allowed', 'staff cannot clear a PIN');
select is(pg_temp.v($$(select count(*) from public.time_clock_pin_people(pg_temp.id('loc_a1')))$$), 'ERR 42501 not allowed',
  'or list who has one');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '1357')$$), '', 'the manager sets a PIN');
select is(pg_temp.v($$public.clear_time_clock_pin(pg_temp.id('p_manager_a1'))$$), 'ERR 42501 you cannot clear your own PIN',
  'never your own');
select is(pg_temp.v($$public.clear_time_clock_pin(pg_temp.id('p_locadmin_a1'))$$),
  'ERR 42501 you can only clear the PINs of people below you', 'the tier rule');
select is(pg_temp.v($$public.clear_time_clock_pin(pg_temp.id('p_staff_b1'))$$), 'ERR 42501 not allowed', 'nobody of another organization');
select is(pg_temp.v($$(select string_agg(first_name || ':' || has_pin, ',' order by first_name) from public.time_clock_pin_people(pg_temp.id('loc_a1'))
                       where first_name in ('Sam', 'Mia', 'Lou', 'Sue'))$$),
  'Lou:true,Mia:true,Sam:true', 'time_clock_pin_people: the people of A1 and whether they have a PIN (not A2''s Sue)');
select is(pg_temp.v($$public.clear_time_clock_pin(pg_temp.id('p_staff_a1'))$$), '', 'the manager clears staff A1''s PIN');
select is(pg_temp.ocnt('time_clock_pins', format('person_id = %L', pg_temp.id('p_staff_a1'))), 0::bigint, 'it is gone');
select is(pg_temp.oval($$(select count(*) from public.audit_log where table_name = 'time_clock_pins' and old_row->>'event' = 'pin_cleared'
                          and row_id = pg_temp.id('p_staff_a1')::text)$$), '1', 'with a pin_cleared audit row');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select has_pin::text from public.my_time_clock_pin(pg_temp.id('org_a')))$$), 'false', 'staff A1 sees no PIN');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '4821')$$), '', 'and sets a new one');

-- ===========================================================================
-- create_time_clock_kiosk / time_clock_kiosks_list
-- ===========================================================================
select is(pg_temp.v($$(select count(*) from public.create_time_clock_kiosk(pg_temp.id('loc_a1'), 'Mine'))$$), 'ERR 42501 not allowed',
  'staff cannot make a kiosk');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select count(*) from public.create_time_clock_kiosk(pg_temp.id('loc_a1'), '   '))$$),
  'ERR 22023 name the kiosk (1 to 100 characters)', 'a kiosk needs a name');
select is(pg_temp.v($$(select count(*) from public.create_time_clock_kiosk(pg_temp.id('loc_a1'), repeat('k', 101)))$$),
  'ERR 22023 name the kiosk (1 to 100 characters)', 'at most 100 characters');
insert into toks select 'k1', kiosk_id, token from public.create_time_clock_kiosk(pg_temp.id('loc_a1'), ' Front desk ');
select is((select token ~ '^[0-9a-f]{64}$' from toks where k = 'k1'), true, 'the manager makes a kiosk: a 64-character token, returned once');
select pg_temp.act_as('postgres');
select is((select k.token_hash = sha256(convert_to(t.token, 'UTF8')) and k.name = 'Front desk'
           from public.time_clock_kiosks k join toks t on t.kiosk_id = k.id), true, 'only the sha256 of the token is kept (and the trimmed name)');
select is((select count(*) from public.audit_log a join toks t on a.row_id = t.kiosk_id::text
           where a.table_name = 'time_clock_kiosks' and (coalesce(a.new_row::text, '') like '%' || t.token || '%'
                                                         or a.new_row->>'token_hash' is distinct from '[redacted]')), 0::bigint,
  'the audit log has neither the token nor its hash');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select row(name, created_by_name, locked_until, revoked_at)::text from public.time_clock_kiosks_list(pg_temp.id('loc_a1')))$$),
  '("Front desk","Mia ManagerA1",,)', 'the list: name, who made it, not locked, not revoked');
select is(pg_temp.cnt('time_clock_kiosks'), 1::bigint, 'the manager reads A1''s kiosk rows');
select is(pg_temp.try($$select token_hash from public.time_clock_kiosks$$), '42501', 'but never the token hash');
select is(pg_temp.try($$select * from public.time_clock_kiosks$$), '42501', 'so select * is refused too');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('time_clock_kiosks'), 0::bigint, 'staff read no kiosk');
select is(pg_temp.v($$(select count(*) from public.time_clock_kiosks_list(pg_temp.id('loc_a1')))$$), 'ERR 42501 not allowed',
  'or the list');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$(select count(*) from public.time_clock_kiosks_list(pg_temp.id('loc_a1')))$$), 'ERR 42501 not allowed',
  'organization B''s admin cannot list A1''s kiosks');

-- ===========================================================================
-- Who may call the kiosk functions
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select count(*) from public.kiosk_roster(pg_temp.tk('k1')))$$),
  'ERR 42501 permission denied for function kiosk_roster', 'a signed-in user cannot call the kiosk functions');
select pg_temp.act_as('service_role');
select is(pg_temp.v($$(select count(*) from public.kiosk_check(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821'))$$),
  'ERR 42501 permission denied for function kiosk_check', 'neither can the server key');
select pg_temp.anon_sub('u_staff_a1');
select is(pg_temp.v($$(select count(*) from public.kiosk_roster(pg_temp.tk('k1')))$$), 'ERR 42501 not allowed',
  'anon with a JWT that carries a sub is refused, even with the right token');
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select count(*) from public.kiosk_roster(pg_temp.tok('unknown')))$$), 'ERR 42501 this kiosk is not set up',
  'an unknown token');
select is(pg_temp.v($$(select count(*) from public.kiosk_roster(null))$$), 'ERR 42501 this kiosk is not set up', 'no token');
select is(pg_temp.v($$(select count(*) from public.kiosk_check('not hex', pg_temp.id('p_staff_a1'), '4821'))$$),
  'ERR 42501 this kiosk is not set up', 'a malformed token');
select is(pg_temp.v($$(select string_agg(display_name, ',' order by display_name) from public.kiosk_roster(pg_temp.tk('k1'))
                       where display_name in ('Sam S.', 'Mia M.', 'Lou L.', 'Sue S.'))$$),
  'Lou L.,Mia M.,Sam S.', 'kiosk_roster: the people of A1 with a PIN, as first name and last initial');
select is(pg_temp.v($$(select distinct row(kiosk_name, location_name, location_timezone, locked_until)::text from public.kiosk_roster(pg_temp.tk('k1')))$$),
  '("Front desk","A1 Arena",America/New_York,)', 'the kiosk columns repeat on every row');
select is(pg_temp.oval($$(select last_used_at is not null from public.time_clock_kiosks where id = (select kiosk_id from toks where k = 'k1'))$$),
  'true', 'the roster notes last_used_at');

-- ===========================================================================
-- kiosk_check: a wrong PIN is a result, and its counts survive
-- ===========================================================================
select is(pg_temp.v($$(select row(result, locked_until, display_name, open_punch_id)::text from public.kiosk_check(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '0000'))$$),
  '(wrong_pin,,,)', 'a wrong PIN returns wrong_pin (no raise)');
select is(pg_temp.pinrow('p_staff_a1'), '(1,1,f)', 'the person''s counts went up and stayed (a raise would have rolled them back)');
select is(pg_temp.krow((select kiosk_id from toks where k = 'k1')), '(1,f)', 'and so did the kiosk''s');
select is(pg_temp.v($$(select row(result, display_name, open_punch_id, open_here)::text from public.kiosk_check(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821'))$$),
  '(ok,"Sam S.",,)', 'the right PIN: ok, the name, no open punch');
select is(pg_temp.pinrow('p_staff_a1'), '(0,1,f)', 'a right PIN starts the in-a-row count again (the day count stays)');
select is(pg_temp.kres(pg_temp.tk('k1'), gen_random_uuid(), '4821'), 'wrong_pin', 'an unknown person gets the same answer');
select is(pg_temp.kres(pg_temp.tk('k1'), pg_temp.id('p_staff_b1'), '4821'), 'wrong_pin', 'so does someone of another organization');
select is(pg_temp.kres(pg_temp.tk('k1'), pg_temp.id('p_staff_a2'), '2580'), 'wrong_pin',
  'and someone with a PIN who is not on this kiosk''s roster (staff A2, at A2 only)');
select is(pg_temp.pinrow('p_staff_a2'), '(0,0,f)', 'their own counts are untouched (counted against the kiosk only)');
select is(pg_temp.krow((select kiosk_id from toks where k = 'k1')), '(4,f)', 'the kiosk counted all three');
select is(pg_temp.kres(pg_temp.tk('k1'), pg_temp.id('p_manager_a1'), null), 'wrong_pin', 'no PIN is a wrong PIN');
select pg_temp.act_as('postgres');
select is((select private.time_clock_dummy_pin_hash() like '$2a$08$%' and length(private.time_clock_dummy_pin_hash()) = 60), true,
  'the dummy hash is a real bcrypt hash of the same cost (the same work for unknown people)');

-- ===========================================================================
-- kiosk_clock_in / kiosk_clock_out: one tap, one punch
-- ===========================================================================
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select row(result, punch_id)::text from public.kiosk_clock_in(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '1111', pg_temp.id('kc1')))$$),
  '(wrong_pin,)', 'clock in with a wrong PIN: wrong_pin');
select is(pg_temp.ocnt('time_punches', format('person_id = %L', pg_temp.id('p_staff_a1'))), 0::bigint, 'and no punch');
select is(pg_temp.keep('kp1', $$(select punch_id from public.kiosk_clock_in(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', pg_temp.id('kc1')))$$) ~ '^[0-9a-f-]{36}$',
  true, 'clock in at the kiosk with the right PIN');
select is(pg_temp.v($$(select row(result, punch_id)::text from public.kiosk_clock_in(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', pg_temp.id('kc1')))$$),
  format('(ok,%s)', pg_temp.gid('kp1')), 'the same tap again (a replayed submission id) gives the same punch back');
select is(pg_temp.ocnt('time_punches', format('person_id = %L', pg_temp.id('p_staff_a1'))), 1::bigint, 'one tap, one punch');
select is(pg_temp.oval(format($$(select row(source, kiosk_id = (select kiosk_id from toks where k = 'k1'), clock_in_geo, client_submission_id = pg_temp.id('kc1'),
                                             clock_in_distance_m)::text from public.time_punches where id = %L)$$, pg_temp.gid('kp1'))),
  '(kiosk,t,kiosk,t,)', 'a kiosk punch: source kiosk, the kiosk, clock_in_geo kiosk');
select is(pg_temp.v($$(select row(result, open_punch_id = pg_temp.gid('kp1'), open_location_name, open_here)::text
                       from public.kiosk_check(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821'))$$),
  '(ok,t,"A1 Arena",t)', 'kiosk_check now shows the open punch, here');
select is(pg_temp.v($$(select count(*) from public.kiosk_clock_in(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', gen_random_uuid()))$$),
  'ERR 22023 you are already clocked in at A1 Arena', 'a second clock in raises as clock_in does');
select is(pg_temp.v($$(select count(*) from public.kiosk_clock_in(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', null))$$),
  'ERR 22023 a punch needs a submission id', 'a kiosk punch needs a submission id');
select is(pg_temp.v($$(select row(result, open_here)::text from public.kiosk_check(pg_temp.tok('ka2'), pg_temp.id('p_staff_a1'), '4821'))$$),
  '(ok,f)', 'at the A2 kiosk the open punch is not here');
select is(pg_temp.v($$(select count(*) from public.kiosk_clock_out(pg_temp.tok('ka2'), pg_temp.id('p_staff_a1'), '4821', pg_temp.gid('kp1'), 0, gen_random_uuid()))$$),
  'ERR 22023 you are clocked in at A1 Arena; clock out there', 'and cannot clock out there');
select is(pg_temp.v($$(select count(*) from public.kiosk_clock_out(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', pg_temp.gid('kp1'), 481, gen_random_uuid()))$$),
  'ERR 22023 a break is 0 to 480 minutes', 'the break rule of clock_out');
select pg_temp.act_as('postgres');
select pg_temp.back('p_staff_a1', interval '3 hours');
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select row(result, worked_minutes)::text from public.kiosk_clock_out(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', pg_temp.gid('kp1'), 15, pg_temp.id('kco1')))$$),
  '(ok,165)', 'clock out at the kiosk: ok and the worked minutes');
select is(pg_temp.oval(format($$(select row(clock_out_kiosk_id = (select kiosk_id from toks where k = 'k1'), clock_out_geo, break_minutes, clock_out_submission_id = pg_temp.id('kco1'))::text
                                 from public.time_punches where id = %L)$$, pg_temp.gid('kp1'))),
  '(t,kiosk,15,t)', 'the clock-out kiosk, clock_out_geo kiosk, the break');
select is(pg_temp.v($$(select row(result, worked_minutes)::text from public.kiosk_clock_out(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', pg_temp.gid('kp1'), 15, pg_temp.id('kco1')))$$),
  '(ok,165)', 'the same clock-out tap again gives the same answer');
select is(pg_temp.v($$(select count(*) from public.kiosk_clock_out(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', gen_random_uuid(), 0, pg_temp.id('kco1')))$$),
  'ERR 22023 that submission id was already used', 'the id for another punch is refused');
select is(pg_temp.v($$(select count(*) from public.kiosk_clock_out(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', pg_temp.gid('kp1'), 0, gen_random_uuid()))$$),
  'ERR 22023 you are not clocked in', 'a closed punch cannot be closed again');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select row(kiosk_name, clock_in_geo, clock_out_geo, off_site)::text
                       from public.time_clock_day(pg_temp.id('loc_a1'), ((now() - interval '3 hours') at time zone 'America/New_York')::date) where punch_id = pg_temp.gid('kp1'))$$),
  '("Front desk",kiosk,kiosk,f)', 'time_clock_day names the kiosk');

-- Phones off and require at A1: the kiosk still works (it is the on-site control).
select pg_temp.act_as('postgres');
select pg_temp.locset('loc_a1', 'require', 40.7128, -74.006, 150, false);
select pg_temp.shove('p_staff_a1', 2);
select pg_temp.act_as('anon');
select is(pg_temp.keep('kp2', $$(select punch_id from public.kiosk_clock_in(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', gen_random_uuid()))$$) ~ '^[0-9a-f-]{36}$',
  true, 'with phones off and the location check on require, the kiosk clocks in');
select is(pg_temp.oval(format($$(select clock_in_geo from public.time_punches where id = %L)$$, pg_temp.gid('kp2'))), 'kiosk', 'as a kiosk punch');
select pg_temp.act_as('postgres');
select pg_temp.back('p_staff_a1', interval '1 hour');
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select result from public.kiosk_clock_out(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', pg_temp.gid('kp2'), 0, gen_random_uuid()))$$),
  'ok', 'and out');
-- The kiosk's per-person punch limit (time_clock_punch, kept per person because the kiosk has no user).
select pg_temp.act_as('postgres');
select count(public.consume_rate_limit('write.time_clock_punch', 'kiosk-person:' || pg_temp.id('p_staff_a2')::text, 20, 3600))
from generate_series(1, 20);
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select count(*) from public.kiosk_clock_in(pg_temp.tok('ka2'), pg_temp.id('p_staff_a2'), '2580', gen_random_uuid()))$$),
  'ERR PT429 slow down', 'the 21st kiosk punch of a person in an hour is refused (PT429)');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select pg_temp.module('loc_a1', 'time_clock', false);
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select count(*) from public.kiosk_roster(pg_temp.tk('k1')))$$), 'ERR 42501 not allowed',
  'with the time clock switched off at A1, its kiosk is refused');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'time_clock', true);

-- ===========================================================================
-- Lockouts: 5 in a row lock the person, 10 in a day turn the PIN off, 20 on a kiosk lock it
-- ===========================================================================
select pg_temp.act_as('anon');
select is((select string_agg(pg_temp.kres(pg_temp.tok('ka2'), pg_temp.id('p_staff_a2'), '0000'), ',') from generate_series(1, 4)),
  'wrong_pin,wrong_pin,wrong_pin,wrong_pin', 'four wrong PINs in a row: wrong_pin');
select is(pg_temp.v($$(select row(result, locked_until between now() + interval '14 minutes' and now() + interval '15 minutes')::text
                       from public.kiosk_check(pg_temp.tok('ka2'), pg_temp.id('p_staff_a2'), '0000'))$$),
  '(person_locked,t)', 'the fifth locks the person for 15 minutes');
select is(pg_temp.pinrow('p_staff_a2'), '(0,5,t)', 'the lock and the day count are kept');
select is(pg_temp.kres(pg_temp.tok('ka2'), pg_temp.id('p_staff_a2'), '2580'), 'person_locked', 'even the right PIN is refused while locked');
select is(pg_temp.v($$(select row(result, punch_id)::text from public.kiosk_clock_in(pg_temp.tok('ka2'), pg_temp.id('p_staff_a2'), '2580', gen_random_uuid()))$$),
  '(person_locked,)', 'and no punch');
select pg_temp.act_as('postgres');
update public.time_clock_pins set locked_until = now() - interval '1 second' where person_id = pg_temp.id('p_staff_a2');  -- the 15 minutes pass
select pg_temp.act_as('anon');
select is((select string_agg(pg_temp.kres(pg_temp.tok('ka2'), pg_temp.id('p_staff_a2'), '0000'), ',') from generate_series(1, 4)),
  'wrong_pin,wrong_pin,wrong_pin,wrong_pin', 'after the lock, four more wrong PINs (nine in the day)');
select is(pg_temp.kres(pg_temp.tok('ka2'), pg_temp.id('p_staff_a2'), '0000'), 'pin_turned_off', 'the tenth in a day turns the PIN off');
select is(pg_temp.ocnt('time_clock_pins', format('person_id = %L', pg_temp.id('p_staff_a2'))), 0::bigint, 'the PIN is deleted');
select is(pg_temp.oval($$(select count(*) from public.audit_log where table_name = 'time_clock_pins' and old_row->>'event' = 'pin_turned_off'
                          and row_id = pg_temp.id('p_staff_a2')::text)$$), '1', 'with a pin_turned_off audit row');
select is(pg_temp.kres(pg_temp.tok('ka2'), pg_temp.id('p_staff_a2'), '2580'), 'wrong_pin', 'the old PIN no longer works');
select is(pg_temp.krow(pg_temp.id('ka2')), '(11,f)', 'the A2 kiosk counted the eleven wrong PINs');
select is((select string_agg(pg_temp.kres(pg_temp.tok('ka2'), gen_random_uuid(), '0000'), ',') from generate_series(1, 8)),
  'wrong_pin,wrong_pin,wrong_pin,wrong_pin,wrong_pin,wrong_pin,wrong_pin,wrong_pin', 'eight more (nineteen in the hour)');
select is(pg_temp.v($$(select row(result, locked_until between now() + interval '59 minutes' and now() + interval '60 minutes')::text
                       from public.kiosk_check(pg_temp.tok('ka2'), gen_random_uuid(), '0000'))$$),
  '(kiosk_locked,t)', 'the twentieth locks the kiosk for an hour');
select is(pg_temp.krow(pg_temp.id('ka2')), '(0,t)', 'the kiosk is locked (its count starts again)');
select is(pg_temp.kres(pg_temp.tok('ka2'), pg_temp.id('p_staff_a1'), '4821'), 'kiosk_locked', 'nobody can use a locked kiosk, even with the right PIN');
select is(pg_temp.pinrow('p_staff_a1'), '(0,2,f)', 'and that try did not count against the person (two wrong PINs earlier today)');
select is(pg_temp.v($$(select distinct (locked_until is not null)::text from public.kiosk_roster(pg_temp.tok('ka2')))$$), 'true',
  'the roster shows the kiosk is locked');
select is(pg_temp.kres(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821'), 'ok', 'another kiosk is not affected');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v($$public.unlock_time_clock_kiosk(pg_temp.id('ka2'))$$), 'ERR 42501 not allowed', 'staff cannot unlock a kiosk');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.unlock_time_clock_kiosk(pg_temp.id('ka2'))$$), 'ERR 42501 not allowed', 'an A1 admin cannot unlock an A2 kiosk');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.unlock_time_clock_kiosk(pg_temp.id('ka2'))$$), '', 'the organization admin unlocks it');
select pg_temp.act_as('anon');
select is(pg_temp.kres(pg_temp.tok('ka2'), pg_temp.id('p_staff_a1'), '4821'), 'ok', 'the kiosk works again');

-- ===========================================================================
-- revoke_time_clock_kiosk
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.revoke_time_clock_kiosk((select kiosk_id from toks where k = 'k1'))$$), 'ERR 42501 not allowed', 'staff cannot revoke');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$public.revoke_time_clock_kiosk((select kiosk_id from toks where k = 'k1'))$$), 'ERR 42501 not allowed',
  'organization B''s admin cannot revoke an A kiosk');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.revoke_time_clock_kiosk((select kiosk_id from toks where k = 'k1'))$$), '', 'the manager revokes the A1 kiosk');
select is(pg_temp.v($$public.revoke_time_clock_kiosk((select kiosk_id from toks where k = 'k1'))$$), '', 'revoking again changes nothing');
select is(pg_temp.v($$public.unlock_time_clock_kiosk((select kiosk_id from toks where k = 'k1'))$$), 'ERR 22023 this kiosk is revoked',
  'a revoked kiosk cannot be unlocked (revoke is final)');
select is(pg_temp.v($$(select (revoked_at is not null)::text from public.time_clock_kiosks_list(pg_temp.id('loc_a1')))$$), 'true',
  'the list shows it revoked');
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select count(*) from public.kiosk_roster(pg_temp.tk('k1')))$$), 'ERR 42501 this kiosk is not set up',
  'its token no longer works');
select is(pg_temp.v($$(select count(*) from public.kiosk_clock_in(pg_temp.tk('k1'), pg_temp.id('p_staff_a1'), '4821', gen_random_uuid()))$$),
  'ERR 42501 this kiosk is not set up', 'for anything');

-- ===========================================================================
-- Write limits
-- ===========================================================================
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select is(pg_temp.fill('time_clock_pin', 'u_staff_a1'), 10::bigint, 'time_clock_pin: 10 per hour');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.set_my_time_clock_pin(pg_temp.id('org_a'), '5937')$$), 'ERR PT429 slow down', 'the 11th PIN change is refused');
select pg_temp.act_as('postgres');
select is(pg_temp.fill('time_clock_kiosk_admin', 'u_manager_a1'), 30::bigint, 'time_clock_kiosk_admin: 30 per hour');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select count(*) from public.create_time_clock_kiosk(pg_temp.id('loc_a1'), 'Another'))$$), 'ERR PT429 slow down',
  'the 31st kiosk change is refused');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();

-- ===========================================================================
-- Privileges on the new tables
-- ===========================================================================
create temp view t5e as
  select t from unnest(array['time_clock_settings', 'time_clock_location_settings', 'time_clock_kiosks', 'timesheets', 'timesheet_events',
                             'time_clock_pins']) t;
select is((select coalesce(string_agg(t || ':' || p, ', '), '') from t5e, unnest(array['select', 'insert', 'update', 'delete', 'truncate',
                                                                                     'references', 'trigger']) p
           where has_table_privilege('service_role', 'public.' || t, p) or has_any_column_privilege('service_role', 'public.' || t, 'select')),
  '', 'service_role holds no privilege on any slice 5e table (the worker reads through functions)');
select is((select coalesce(string_agg(t || ':' || p, ', '), '') from t5e, unnest(array['select', 'insert', 'update', 'delete', 'truncate',
                                                                                     'references', 'trigger']) p
           where has_table_privilege('anon', 'public.' || t, p) or has_any_column_privilege('anon', 'public.' || t, 'select')),
  '', 'anon holds none either (the kiosk reads through its functions)');
select is((select coalesce(string_agg(t || ':' || p, ', '), '') from t5e, unnest(array['insert', 'update', 'delete', 'truncate', 'references', 'trigger']) p
           where has_table_privilege('authenticated', 'public.' || t, p)
              or has_any_column_privilege('authenticated', 'public.' || t, 'insert')
              or has_any_column_privilege('authenticated', 'public.' || t, 'update')),
  '', 'authenticated can write none of them (every write is an RPC)');
select is((select string_agg(t, ', ' order by t) from t5e where has_any_column_privilege('authenticated', 'public.' || t, 'select')),
  'time_clock_kiosks, time_clock_location_settings, time_clock_settings, timesheet_events, timesheets',
  'authenticated reads every table but the PIN table');
select is(has_column_privilege('authenticated', 'public.time_clock_kiosks', 'token_hash', 'select'), false,
  'and never a kiosk''s token hash');
select is((select string_agg(t, ', ' order by t) from t5e where not (select relrowsecurity from pg_class where oid = ('public.' || t)::regclass)),
  null, 'RLS is on for all six');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
