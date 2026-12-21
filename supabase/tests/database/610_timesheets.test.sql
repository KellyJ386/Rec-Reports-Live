-- Slice 5e (20261221000300_timesheets_and_kiosk): timesheets. timesheet_summary, timesheet_status, timesheet_detail,
-- my_timesheets, confirm_timesheet, approve_timesheet(s), reopen_timesheet; the gate (an approved timesheet refuses a fix and
-- an added punch until it is reopened with a reason), the 'unconfirmed' history row, the outbox events (ids only), RLS on
-- timesheets and timesheet_events, the append-only history, the audit redaction, and the timesheet_review write limit.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(95);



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

-- Pay periods: the defaults (biweekly from 2026-01-04). P = 2026-11-08 to 2026-11-21, long ended. A1 is in New York.
select pg_temp.lpunch('t1', 'p_staff_a1', 'loc_a1', date '2026-11-09', time '09:00', time '17:00', 30);
select pg_temp.lpunch('t2', 'p_staff_a1', 'loc_a1', date '2026-11-10', time '09:00', time '17:00', 0);
select pg_temp.lpunch('t_late', 'p_staff_a1', 'loc_a1', date '2026-11-22', time '09:00', time '10:00', 0);
select pg_temp.lpunch('m1', 'p_manager_a1', 'loc_a1', date '2026-11-09', time '08:00', time '12:00', 0);
insert into public.time_punches (id, organization_id, location_id, person_id, clock_in_at, source, client_submission_id)
values (pg_temp.id('b_open'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('p_staff_b1'),
        timestamptz '2026-11-10 09:00-07', 'app', gen_random_uuid());
create function pg_temp.cur() returns date language sql stable security definer set search_path = '' as $f$
  select starts_on from private.time_clock_period(pg_temp.id('org_a'), (now() at time zone 'America/New_York')::date) $f$;
grant execute on function pg_temp.cur() to public;

-- ===========================================================================
-- Reads before anything is confirmed
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select string_agg(row(first_name, punch_count, open_punches, worked_minutes, break_minutes, regular_minutes,
                                             overtime_minutes, status, changed_since_approval)::text, ';' order by last_name)
                       from public.timesheet_summary(pg_temp.id('loc_a1'), date '2026-11-08'))$$),
  '(Mia,1,0,240,0,240,0,open,f);(Sam,2,0,930,30,930,0,open,f)',
  'timesheet_summary: one row per person with a punch in the period at A1 (the 2026-11-22 punch is in the next period)');
select is(pg_temp.v($$(select count(*) from public.timesheet_summary(pg_temp.id('loc_a1'), date '2026-11-09'))$$),
  'ERR 22023 that is not the start of a pay period', 'a date that does not start a pay period is refused');
select is(pg_temp.v($$(select count(*) from public.timesheet_summary(pg_temp.id('loc_a1'), null))$$),
  'ERR 22023 that is not the start of a pay period', 'a null period is refused');
select is(pg_temp.v($$(select count(*) from public.timesheet_detail(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08'))$$), '2',
  'the manager reads staff A1''s punches in the period');
select is(pg_temp.v($$(select string_agg(row(local_date, worked_minutes, overtime_minutes, source, edited, clock_in_geo, off_site, unscheduled)::text, ';' order by clock_in_at)
                       from public.timesheet_detail(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08'))$$),
  '(2026-11-09,450,0,app,f,not_checked,f,t);(2026-11-10,480,0,app,f,not_checked,f,t)', 'timesheet_detail: local date, minutes, source and flags');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select count(*) from public.timesheet_summary(pg_temp.id('loc_a1'), date '2026-11-08'))$$), 'ERR 42501 not allowed',
  'staff cannot read the summary');
select is(pg_temp.v($$(select row(status, punch_count, worked_minutes, period_end, period_ended, can_confirm)::text
                       from public.timesheet_status(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08'))$$),
  '(open,2,930,2026-11-21,t,t)', 'staff A1 reads their own header: open, ended, can confirm');
select is(pg_temp.v($$(select count(*) from public.timesheet_detail(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08'))$$), '2',
  'and their own punches');
select is(pg_temp.v($$(select count(*) from public.timesheet_status(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), date '2026-11-08'))$$),
  'ERR 42501 not allowed', 'staff cannot read someone else''s timesheet');
select is(pg_temp.v($$(select count(*) from public.timesheet_detail(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), date '2026-11-08'))$$),
  'ERR 42501 not allowed', 'or their punches');
select is(pg_temp.v($$(select string_agg(row(location_name, period_end, punch_count, worked_minutes, status, can_confirm)::text, ';')
                       from public.my_timesheets(date '2026-11-08'))$$),
  '("A1 Arena",2026-11-21,2,930,open,t)', 'my_timesheets: one row per location with hours');
select is(pg_temp.v($$(select count(*) from public.my_timesheets(date '2026-11-09'))$$),
  'ERR 22023 that is not the start of a pay period', 'my_timesheets refuses a date that starts no period');
select is(pg_temp.v($$(select can_confirm::text from public.timesheet_status(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), pg_temp.cur()))$$),
  'false', 'the current period cannot be confirmed yet');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.v($$(select count(*) from public.timesheet_status(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a2'), date '2026-11-08'))$$),
  'ERR 42501 not allowed', 'staff A2 cannot read a timesheet at A1, even their own');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$(select count(*) from public.timesheet_summary(pg_temp.id('loc_a1'), date '2026-11-08'))$$), 'ERR 42501 not allowed',
  'organization B''s admin cannot read A1''s summary');
select pg_temp.act_as('anon');
select is(pg_temp.v($$(select count(*) from public.my_timesheets(date '2026-11-08'))$$),
  'ERR 42501 permission denied for function my_timesheets', 'anon cannot call my_timesheets');

-- ===========================================================================
-- confirm_timesheet
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.confirm_timesheet(pg_temp.id('loc_a1'), pg_temp.cur())$$), 'ERR 22023 this pay period has not ended',
  'the current period cannot be confirmed');
select is(pg_temp.v($$public.confirm_timesheet(pg_temp.id('loc_a1'), date '2026-11-09')$$),
  'ERR 22023 that is not the start of a pay period', 'confirm needs the start of a period');
select is(pg_temp.v($$public.confirm_timesheet(pg_temp.id('loc_a1'), date '2026-10-25')$$),
  'ERR 22023 there are no hours in this pay period', 'a period without hours cannot be confirmed');
select is(pg_temp.keep('ts_a', $$public.confirm_timesheet(pg_temp.id('loc_a1'), date '2026-11-08')$$) ~ '^[0-9a-f-]{36}$', true,
  'staff A1 confirms their hours for the period');
select is(pg_temp.v($$public.confirm_timesheet(pg_temp.id('loc_a1'), date '2026-11-08')$$), pg_temp.gid('ts_a')::text,
  'confirming again is a no-op that returns the same timesheet');
select is(pg_temp.oval(format($$(select row(status, period_start, period_end, confirmed_at is not null, approved_at, worked_minutes)::text
                                 from public.timesheets where id = %L)$$, pg_temp.gid('ts_a'))),
  '(confirmed,2026-11-08,2026-11-21,t,,)', 'the row: confirmed, the period, no snapshot');
select is(pg_temp.ocnt('timesheet_events', format('timesheet_id = %L and kind = %L', pg_temp.gid('ts_a'), 'confirmed')), 1::bigint,
  'one confirmed event (the replay wrote none)');
select is(pg_temp.v($$(select row(status, can_confirm)::text from public.timesheet_status(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08'))$$),
  '(confirmed,f)', 'the header shows confirmed');
select pg_temp.act_as('u_staff_b1');
select is(pg_temp.v($$public.confirm_timesheet(pg_temp.id('loc_b1'), date '2026-11-08')$$), 'ERR 22023 clock out the open punch first',
  'a period with an open punch cannot be confirmed');
select is(pg_temp.v($$public.confirm_timesheet(pg_temp.id('loc_a1'), date '2026-11-08')$$), 'ERR 42501 not allowed',
  'staff B1 cannot confirm at A1');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.cnt('timesheets'), 1::bigint, 'staff A1 reads their own timesheet row');
select is(pg_temp.cnt('timesheet_events'), 1::bigint, 'and its history');
select is(pg_temp.try($$update public.timesheets set status = 'approved'$$), '42501', 'staff cannot approve by writing the table');
select is(pg_temp.try($$insert into public.timesheet_events (organization_id, location_id, timesheet_id, kind, actor_person_id)
                        values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('ts_a'), 'approved', pg_temp.id('p_staff_a1'))$$),
  '42501', 'or by writing a history row');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('timesheets'), 0::bigint, 'staff A2 reads no one else''s timesheet');
select is(pg_temp.cnt('timesheet_events'), 0::bigint, 'or history');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('timesheets'), 0::bigint, 'organization B''s admin reads no A timesheet');

-- ===========================================================================
-- approve_timesheet
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.approve_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), date '2026-11-08')$$), 'ERR 42501 not allowed',
  'staff cannot approve');
select pg_temp.act_as('u_locadmin_a1', 'aal1');
select is(pg_temp.v($$public.approve_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08')$$), 'ERR 42501 not allowed',
  'the location admin at aal1 (admin tier, no second factor) cannot approve');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.approve_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), date '2026-11-08')$$),
  'ERR 42501 you cannot approve your own hours', 'never your own hours');
select is(pg_temp.v($$public.approve_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_locadmin_a1'), date '2026-11-08')$$),
  'ERR 42501 you can only approve the hours of people below you', 'the tier rule: not the hours of someone above you');
select is(pg_temp.v($$public.approve_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), pg_temp.cur())$$),
  'ERR 22023 this pay period has not ended', 'the current period cannot be approved');
select is(pg_temp.v($$public.approve_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a2'), date '2026-11-08')$$),
  'ERR 22023 there are no hours in this pay period', 'no hours, nothing to approve');
select is(pg_temp.v($$public.approve_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08')$$), pg_temp.gid('ts_a')::text,
  'the manager approves staff A1''s confirmed timesheet');
select is(pg_temp.oval(format($$(select row(status, approved_by_person_id = pg_temp.id('p_manager_a1'), worked_minutes, break_minutes,
                                             regular_minutes, overtime_minutes, punch_count, confirmed_at is not null)::text
                                 from public.timesheets where id = %L)$$, pg_temp.gid('ts_a'))),
  '(approved,t,930,30,930,0,2,t)', 'approved: the totals are frozen, who approved is kept');
select is(pg_temp.ocnt('timesheet_events', format('timesheet_id = %L and kind = %L and actor_person_id = %L', pg_temp.gid('ts_a'), 'approved',
                                                  pg_temp.id('p_manager_a1'))), 1::bigint, 'one approved event by the manager');
select is(pg_temp.evs('timesheet.approved', pg_temp.gid('ts_a')), 1::bigint, 'one timesheet.approved outbox event');
select is(pg_temp.oval(format($$(select string_agg(k, ',' order by k) from public.outbox_events e, jsonb_object_keys(e.payload) k
                                 where e.id = %L)$$, pg_temp.ev('timesheet.approved', pg_temp.gid('ts_a')))),
  'location_id,period_end,period_start,person_id,timesheet_id', 'its payload: ids and dates only');
select is(pg_temp.v($$public.approve_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08')$$), pg_temp.gid('ts_a')::text,
  'approving again is a no-op');
select is(pg_temp.evs('timesheet.approved', pg_temp.gid('ts_a')), 1::bigint, 'still one event');
select is(pg_temp.v($$(select row(status, worked_minutes, approved_by_name, changed_since_approval)::text
                       from public.timesheet_summary(pg_temp.id('loc_a1'), date '2026-11-08') where person_id = pg_temp.id('p_staff_a1'))$$),
  '(approved,930,"Mia ManagerA1",f)', 'the summary shows approved, the snapshot and who approved');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.confirm_timesheet(pg_temp.id('loc_a1'), date '2026-11-08')$$), 'ERR 22023 this timesheet is already approved',
  'an approved timesheet cannot be confirmed again');

-- ===========================================================================
-- The gate: an approved timesheet refuses a fix and an added punch
-- ===========================================================================
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.admin_fix_punch(pg_temp.id('t1'), timestamptz '2026-11-09 09:00-05', timestamptz '2026-11-09 18:00-05', 30, 'Stayed late')$$),
  'ERR 22023 this timesheet is approved; reopen it first', 'a fix of a punch in the approved timesheet is refused');
select is(pg_temp.v($$public.admin_fix_punch(pg_temp.id('t_late'), timestamptz '2026-11-21 09:00-05', timestamptz '2026-11-21 10:00-05', 0, 'Wrong day')$$),
  'ERR 22023 this timesheet is approved; reopen it first', 'moving a punch into the approved period is refused');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), timestamptz '2026-11-12 09:00-05',
                                             timestamptz '2026-11-12 12:00-05', 0, 'Forgot to clock in')$$),
  'ERR 22023 this timesheet is approved; reopen it first', 'adding a punch in the approved period is refused');
select is(pg_temp.ocnt('time_punches', format('person_id = %L', pg_temp.id('p_staff_a1'))), 3::bigint, 'nothing was added');
select is(pg_temp.ocnt('time_punch_edits', format('punch_id = %L', pg_temp.id('t1'))), 0::bigint, 'nothing was fixed');
select pg_temp.act_as('postgres');
update public.time_punches set break_minutes = 45 where id = pg_temp.id('t1');  -- the owner, past every rule
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select row(worked_minutes, changed_since_approval)::text
                       from public.timesheet_summary(pg_temp.id('loc_a1'), date '2026-11-08') where person_id = pg_temp.id('p_staff_a1'))$$),
  '(930,t)', 'a change behind the rules shows as changed_since_approval (the snapshot stays)');
select pg_temp.act_as('postgres');
update public.time_punches set break_minutes = 30 where id = pg_temp.id('t1');

-- ===========================================================================
-- reopen_timesheet, then the fix works
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.reopen_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08', 'Mine')$$),
  'ERR 42501 not allowed', 'staff cannot reopen');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.reopen_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08', '   ')$$),
  'ERR 22023 say why (1 to 500 characters)', 'a reopen needs a reason');
select is(pg_temp.v($$public.reopen_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08', repeat('x', 501))$$),
  'ERR 22023 say why (1 to 500 characters)', 'at most 500 characters');
select is(pg_temp.v($$public.reopen_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_manager_a1'), date '2026-11-08', 'Mine')$$),
  'ERR 42501 you cannot approve your own hours', 'never your own');
select is(pg_temp.v($$public.reopen_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08', 'Payroll reopen note 5e')$$),
  pg_temp.gid('ts_a')::text, 'the manager reopens it with a reason');
select is(pg_temp.oval(format($$(select row(status, confirmed_at, approved_at, approved_by_person_id, worked_minutes, punch_count)::text
                                 from public.timesheets where id = %L)$$, pg_temp.gid('ts_a'))),
  '(open,,,,,)', 'reopened: open, the confirmation, approval and snapshot cleared (the row stays)');
select is(pg_temp.ocnt('timesheet_events', format('timesheet_id = %L and kind = %L and reason = %L', pg_temp.gid('ts_a'), 'reopened',
                                                  'Payroll reopen note 5e')), 1::bigint, 'a reopened event with the reason');
select is(pg_temp.evs('timesheet.reopened', pg_temp.gid('ts_a')), 1::bigint, 'one timesheet.reopened outbox event');
select is(pg_temp.oval($$(select count(*) from public.outbox_events where payload::text like '%Payroll reopen note%')$$), '0',
  'the reason is not in any event');
select is(pg_temp.oval($$(select count(*) from public.audit_log where table_name = 'timesheet_events'
                          and coalesce(new_row::text, '') like '%Payroll reopen note%')$$), '0', 'or in the audit log (redacted)');
select is(pg_temp.oval($$(select count(*) from public.audit_log where table_name = 'timesheet_events' and new_row ? 'reason')$$) <> '0', true,
  'the audit log still has the history rows');
select is(pg_temp.v($$public.reopen_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08', 'Again')$$),
  'ERR 22023 this timesheet is not approved', 'an open timesheet cannot be reopened');
select is(pg_temp.v($$public.admin_fix_punch(pg_temp.id('t1'), timestamptz '2026-11-09 09:00-05', timestamptz '2026-11-09 18:00-05', 30, 'Stayed late')$$) ~ '^[0-9a-f-]{36}$',
  true, 'after the reopen the fix works');
select is(pg_temp.v($$(select row(status, worked_minutes, edited_count)::text
                       from public.timesheet_summary(pg_temp.id('loc_a1'), date '2026-11-08') where person_id = pg_temp.id('p_staff_a1'))$$),
  '(open,990,1)', 'the live totals show the fix');

-- ===========================================================================
-- A fix in a confirmed timesheet sets it back to open ('unconfirmed')
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.confirm_timesheet(pg_temp.id('loc_a1'), date '2026-11-08')$$), pg_temp.gid('ts_a')::text,
  'staff A1 confirms the fixed hours (same row)');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.admin_add_punch(pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), timestamptz '2026-11-12 09:00-05',
                                             timestamptz '2026-11-12 12:00-05', 0, 'Forgot to clock in')$$) ~ '^[0-9a-f-]{36}$',
  true, 'an added punch in the confirmed period is allowed');
select is(pg_temp.oval(format($$(select row(status, confirmed_at)::text from public.timesheets where id = %L)$$, pg_temp.gid('ts_a'))),
  '(open,)', 'and sets the timesheet back to open');
select is(pg_temp.ocnt('timesheet_events', format('timesheet_id = %L and kind = %L and actor_person_id = %L', pg_temp.gid('ts_a'), 'unconfirmed',
                                                  pg_temp.id('p_manager_a1'))), 1::bigint, 'with an unconfirmed event by the manager');
select is(pg_temp.oval(format($$(select string_agg(kind || ':' || n, ',' order by kind) from (select kind, count(*) n from public.timesheet_events
                                 where timesheet_id = %L group by kind) x)$$, pg_temp.gid('ts_a'))),
  'approved:1,confirmed:2,reopened:1,unconfirmed:1', 'the history keeps every step');

-- ===========================================================================
-- approve_timesheets (bulk)
-- ===========================================================================
select is(pg_temp.v($$(select count(*) from public.approve_timesheets(pg_temp.id('loc_a1'), date '2026-11-08', array[]::uuid[]))$$),
  'ERR 22023 choose 1 to 500 people', 'bulk approve needs at least one person');
select is(pg_temp.v($$(select count(*) from public.approve_timesheets(pg_temp.id('loc_a1'), date '2026-11-08',
                                                                      array(select gen_random_uuid() from generate_series(1, 501))))$$),
  'ERR 22023 choose 1 to 500 people', 'and at most 500');
select is(pg_temp.v($$(select count(*) from public.approve_timesheets(pg_temp.id('loc_a1'), date '2026-11-08', array[null::uuid]))$$),
  'ERR 22023 choose 1 to 500 people', 'and no null');
select is(pg_temp.v($$(select count(*) from public.approve_timesheets(pg_temp.id('loc_a1'), pg_temp.cur(), array[pg_temp.id('p_staff_a1')]))$$),
  'ERR 22023 this pay period has not ended', 'bulk approve of the current period is refused');
select is(pg_temp.v($$(select string_agg(result, ' | ' order by result) from public.approve_timesheets(pg_temp.id('loc_a1'), date '2026-11-08',
                         array[pg_temp.id('p_staff_a1'), pg_temp.id('p_manager_a1'), pg_temp.id('p_locadmin_a1'), pg_temp.id('p_staff_a2'),
                               pg_temp.id('p_staff_b1'), pg_temp.id('p_staff_a1')]))$$),
  'approved | not allowed | there are no hours in this pay period | you can only approve the hours of people below you | you cannot approve your own hours',
  'bulk approve: one result per distinct person (approved, own, above, no hours, another organization)');
select is(pg_temp.v($$(select string_agg(result, ',') from public.approve_timesheets(pg_temp.id('loc_a1'), date '2026-11-08', array[pg_temp.id('p_staff_a1')]))$$),
  'already_approved', 'again: already_approved');
select is(pg_temp.evs('timesheet.approved', pg_temp.gid('ts_a')), 2::bigint, 'one more event for the second approval (two in all)');
select is(pg_temp.oval(format($$(select row(status, worked_minutes, punch_count)::text from public.timesheets where id = %L)$$, pg_temp.gid('ts_a'))),
  '(approved,1170,3)', 'the second snapshot has the fix and the added punch');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$(select count(*) from public.approve_timesheets(pg_temp.id('loc_a1'), date '2026-11-08', array[pg_temp.id('p_staff_a1')]))$$),
  'ERR 42501 not allowed', 'organization B''s admin cannot bulk approve at A1');

-- ===========================================================================
-- The open punch rule, the overlap rule, append-only history, write limit
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.v($$public.approve_timesheet(pg_temp.id('loc_b1'), pg_temp.id('p_staff_b1'), date '2026-11-08')$$),
  'ERR 22023 clock out the open punch first', 'a period with an open punch cannot be approved');
select pg_temp.act_as('postgres');
select is(pg_temp.try($$insert into public.timesheets (organization_id, location_id, person_id, period_start, period_end)
                        values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-15', date '2026-11-28')$$),
  '23P01', 'one person''s timesheets at a location never overlap (exclusion)');
select is(pg_temp.try($$insert into public.timesheets (organization_id, location_id, person_id, period_start, period_end)
                        values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a2'), date '2026-11-08', date '2026-12-20')$$),
  '23514', 'a timesheet is at most 31 days');
select is(pg_temp.try($$insert into public.timesheets (organization_id, location_id, person_id, period_start, period_end, status)
                        values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a2'), date '2026-11-08', date '2026-11-21', 'approved')$$),
  '23514', 'an approved row needs its snapshot');
select is(pg_temp.try(format($$update public.timesheet_events set reason = 'changed' where timesheet_id = %L$$, pg_temp.gid('ts_a'))), '42501',
  'the history is append-only (no update, even by the owner)');
select is(pg_temp.try(format($$delete from public.timesheet_events where timesheet_id = %L$$, pg_temp.gid('ts_a'))), '42501',
  'or delete');
select is(pg_temp.try($$update public.timesheets set person_id = pg_temp.id('p_staff_a2') where id = pg_temp.gid('ts_a')$$) <> 'ok', true,
  'a timesheet cannot move to another person');
select pg_temp.reset_limits();
select is(pg_temp.fill('timesheet_review', 'u_manager_a1'), 600::bigint, 'timesheet_review: 600 per 10 minutes');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.reopen_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08', 'Again')$$),
  'ERR PT429 slow down', 'the next review is refused (PT429)');
select pg_temp.act_as('postgres');
select pg_temp.reset_limits();
select is(pg_temp.oval(format($$(select status from public.timesheets where id = %L)$$, pg_temp.gid('ts_a'))), 'approved',
  'and changed nothing');

-- Review fix: after a pay period change, a kept approved timesheet still names its own period
-- (it can be read and reopened); a date that starts no period and no kept timesheet is refused.
insert into public.time_clock_settings (organization_id, pay_period_kind, pay_period_anchor, week_starts_on, weekly_overtime_minutes)
values (pg_temp.id('org_a'), 'weekly', date '2026-11-10', 0, 2400)
on conflict (organization_id) do update set pay_period_kind = excluded.pay_period_kind, pay_period_anchor = excluded.pay_period_anchor;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select period_end::text from public.timesheet_status(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08'))$$),
  '2026-11-21', 'an approved timesheet from earlier settings still reads with its own period');
select is(pg_temp.v($$public.reopen_timesheet(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-08', 'Settings changed')$$),
  pg_temp.gid('ts_a')::text, 'and can be reopened after the settings change');
select is(pg_temp.v($$(select period_end::text from public.timesheet_status(pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), date '2026-11-09'))$$),
  'ERR 22023 that is not the start of a pay period', 'a date that starts no period and no kept timesheet is still refused');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
