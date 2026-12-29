-- Phase 15 (20261227000400): lost and found, and equipment checkout. Who may do what, what staff can read (never who collected an
-- item, never a borrower outside an open loan), the holding time, one open loan per piece of equipment, damaged and lost returns.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(89);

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

-- ---------------------------------------------------------------------------
-- Lost and found
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.keep('li', $$public.record_lost_item(pg_temp.id('loc_a1'), 'bag', '  Blue backpack ', pg_temp.id('s1'), pg_temp.id('space_a1'), 'By the deck', 'Front desk shelf')$$), 'id', 'staff log a found item');
select is(pg_temp.v($$public.record_lost_item(pg_temp.id('loc_a1'), 'bag', 'Blue backpack', pg_temp.id('s1')) = pg_temp.g('li')$$), 'true', 'a double press returns the first one');
select is((select description || '/' || status || '/' || kept_at from public.lost_items), 'Blue backpack/held/Front desk shelf', 'one row, trimmed, held');
select is(pg_temp.v($$public.record_lost_item(pg_temp.id('loc_a2'), 'bag', 'x', gen_random_uuid())$$), 'ERR 42501 not allowed', 'not at a location they do not work at');
select is(pg_temp.v($$public.record_lost_item(pg_temp.id('loc_b1'), 'bag', 'x', gen_random_uuid())$$), 'ERR 42501 not allowed', 'nor in another organization');
select is(pg_temp.v($$public.record_lost_item(pg_temp.id('loc_a1'), 'bag', 'x', gen_random_uuid(), pg_temp.id('space_a2'))$$), 'ERR 22023 unknown space at this location', 'a space of another location is refused');
select is(pg_temp.v($$public.record_lost_item(pg_temp.id('loc_a1'), 'cat', 'x', gen_random_uuid())$$), 'ERR 22023 choose what kind of item it is', 'an unknown kind is refused');
select is(pg_temp.v($$public.record_lost_item(pg_temp.id('loc_a1'), 'bag', '  ', gen_random_uuid())$$), 'ERR 22023 describe the item in 1 to 500 characters', 'an empty description is refused');
select is(pg_temp.v($$public.record_lost_item(pg_temp.id('loc_a1'), 'bag', 'x', gen_random_uuid(), null, null, null, now() + interval '1 hour')$$), 'ERR 22023 an item was found in the last 30 days', 'nothing is found in the future');
select is(pg_temp.v($$public.record_lost_item(pg_temp.id('loc_a1'), 'bag', 'x', gen_random_uuid(), null, null, null, 'infinity')$$), 'ERR 22023 an item was found in the last 30 days', 'nor at infinity');
select is(pg_temp.v($$public.update_lost_item(pg_temp.g('li'), 'bag', 'Blue backpack, red zip')$$), '', 'staff correct it');
select is(pg_temp.v($$public.dispose_lost_item(pg_temp.g('li'), 'donated')$$), 'ERR 42501 not allowed', 'staff cannot give it away');
select is(pg_temp.v($$public.set_lost_found_settings(pg_temp.id('loc_a1'), 5)$$), 'ERR 42501 not allowed', 'nor change the holding time');
select is(pg_temp.try('select returned_to from public.lost_items'), '42501', 'who collected an item is not readable from the table');
select is(pg_temp.v($$public.return_lost_item(pg_temp.g('li'), ' ')$$), 'ERR 22023 say who collected it in 1 to 200 characters', 'handing back needs a name');
select is(pg_temp.v($$public.return_lost_item(pg_temp.g('li'), 'Pat Guest', 'Showed photo')$$), '', 'staff hand it back');
select is(pg_temp.v($$public.return_lost_item(pg_temp.g('li'), 'Someone else')$$), 'ERR 22023 this item is no longer held', 'once');
select is(pg_temp.v($$public.update_lost_item(pg_temp.g('li'), 'bag', 'x')$$), 'ERR 22023 this item is no longer held', 'a closed item cannot be edited');
select is(pg_temp.v($$public.lost_item_details(pg_temp.g('li'))$$), 'ERR 42501 not allowed', 'staff cannot read who collected it');
select is(pg_temp.v($$public.reopen_lost_item(pg_temp.g('li'))$$), 'ERR 42501 not allowed', 'staff cannot reopen it');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select returned_to || '/' || closing_note || '/' || recorded_by_name || '/' || closed_by_name from public.lost_item_details(pg_temp.g('li')))$$),
  'Pat Guest/Showed photo/Sam StaffA1/Sam StaffA1', 'an admin of the module can');
select is(pg_temp.v($$public.reopen_lost_item(pg_temp.g('li'))$$), '', 'and reopens it');
select is(pg_temp.val($$(select status || coalesce(returned_to, '-') || coalesce(closing_note, '-') || coalesce(closed_at::text, '-') from public.lost_items)$$), 'held---', 'the closing is cleared');
select is(pg_temp.v($$(select returned_to is null and jsonb_array_length(earlier_closings) = 1 and earlier_closings #>> '{0,returned_to}' = 'Pat Guest'
    and earlier_closings #>> '{0,note}' = 'Showed photo' and earlier_closings #>> '{0,closed_by_name}' = 'Sam StaffA1' from public.lost_item_details(pg_temp.g('li')))$$), 'true', 'but who had collected it is kept for the module''s admins');
select is(pg_temp.try('select earlier_closings from public.lost_items'), '42501', 'and is not readable from the table');
select is(pg_temp.v($$public.dispose_lost_item(pg_temp.g('li'), 'donated')$$), 'ERR 22023 this item is still inside its holding time', 'inside the holding time it is not given away');
select is(pg_temp.v($$(select lost_items_past_hold from public.admin_attention(pg_temp.id('loc_a1')))$$), '0', 'nothing is past its holding time');
select is(pg_temp.keep('old', $$public.record_lost_item(pg_temp.id('loc_a1'), 'keys', 'Old keys', gen_random_uuid(), null, null, null, now() - interval '3 days')$$), 'id', 'an item found three days ago');
select is(pg_temp.v($$public.set_lost_found_settings(pg_temp.id('loc_a1'), 0)$$), 'ERR 22023 keep found items for 1 to 365 days', 'at least one day');
select is(pg_temp.v($$public.set_lost_found_settings(pg_temp.id('loc_a1'), 2)$$), '', 'a two day holding time');
select is(pg_temp.v($$(select lost_items_past_hold from public.admin_attention(pg_temp.id('loc_a1')))$$), '1', 'the old one is on the admin home');
select is(pg_temp.v($$public.dispose_lost_item(pg_temp.g('old'), 'sold')$$), 'ERR 22023 choose donated, thrown out or handed to the police', 'only the three ways');
select is(pg_temp.v($$public.dispose_lost_item(pg_temp.g('old'), 'donated', 'Charity box')$$), '', 'it is given away');
select is(pg_temp.v($$public.dispose_lost_item(pg_temp.g('li'), 'police')$$), '', 'the police may have an item at once');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.cnt('lost_items'), 0::bigint, 'staff at A2 see nothing of A1');
select is(pg_temp.v($$public.return_lost_item(pg_temp.g('li'), 'x')$$), 'ERR 42501 not allowed', 'nor act on it');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('lost_items'), 0::bigint, 'another organization sees nothing');
select is(pg_temp.v($$public.lost_item_details(pg_temp.g('li'))$$), 'ERR 42501 not allowed', 'and reads no details');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.v($$public.reopen_lost_item(pg_temp.g('li'))$$), 'ERR 42501 not allowed', 'an admin without the second step cannot reopen');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log l where l.table_name = 'lost_items' and (l.new_row::text ~ 'Pat Guest|backpack' or l.old_row::text ~ 'Pat Guest|backpack')), 0::bigint,
  'neither what was found nor who collected it is in the audit log');

-- Keeping and purging: at least 30 days after it was closed, and never under a legal hold.
create function pg_temp.due_for_purge(p_type text) returns text language plpgsql as $$
declare v_t text; v_f text; v_n bigint; begin
  select r.root_table, r.filter_sql into v_t, v_f from private.retention_registry r where r.record_type = p_type;
  execute format('select count(*) from public.%I x where %s', v_t, v_f) into v_n; return v_n::text; end $$;
select is(pg_temp.due_for_purge('lost_items'), '0', 'an item closed today is not purged, however long ago it was found');
update public.lost_items set closed_at = now() - interval '31 days' where id = pg_temp.g('old');
select is(pg_temp.due_for_purge('lost_items'), '1', 'a month after it was closed it may be');
insert into public.legal_holds (organization_id, location_id, scope, record_type, record_id, reason, placed_by_person_id)
select i.organization_id, i.location_id, 'record', 'lost_items', i.id::text, 'claim', pg_temp.id('p_orgadmin_a') from public.lost_items i where i.id = pg_temp.g('old');
select is(pg_temp.try(format('delete from public.lost_items where id = %L', pg_temp.g('old'))), '55006', 'an item under a legal hold cannot be deleted');

-- ---------------------------------------------------------------------------
-- Equipment checkout
-- ---------------------------------------------------------------------------
insert into public.assets (id, organization_id, location_id, category_id, name)
select pg_temp.id(v.k), pg_temp.id(v.org), pg_temp.id(v.loc), (select c.id from public.asset_categories c where c.organization_id = pg_temp.id(v.org) order by c.id limit 1), v.nm
from (values ('ball', 'org_a', 'loc_a1', 'Basketball 1'), ('net', 'org_a', 'loc_a1', 'Badminton net'), ('b_ball', 'org_b', 'loc_b1', 'Ball B')) v (k, org, loc, nm);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.set_asset_lending(pg_temp.id('ball'), true)$$), 'ERR 42501 not allowed', 'staff do not choose what is lent');
select is(pg_temp.v($$public.lending_list(pg_temp.id('loc_a1'))$$), 'ERR 42501 not allowed', 'nor see the list to choose from');
select is(pg_temp.v($$public.check_out_asset(pg_temp.id('ball'), 'guest', 'Pat', gen_random_uuid())$$), 'ERR 22023 this is not on the lending list', 'only equipment on the list is lent');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select string_agg(asset_name || ':' || lendable || ':' || active, ' ' order by asset_name) from public.lending_list(pg_temp.id('loc_a1')))$$),
  'Badminton net:false:true Basketball 1:false:true', 'a manager sees what could be lent');
select is(pg_temp.v($$public.lending_list(pg_temp.id('loc_a2'))$$), 'ERR 42501 not allowed', 'not at another location');
select is(pg_temp.v($$public.set_asset_lending(pg_temp.id('ball'), true, 60)$$), '', 'a manager puts the ball on the list, for an hour');
select is(pg_temp.v($$public.set_asset_lending(pg_temp.id('net'), true)$$), '', 'and the net');
select is(pg_temp.v($$public.set_asset_lending(pg_temp.id('b_ball'), true)$$), 'ERR 42501 not allowed', 'not another organization''s');
select is(pg_temp.v($$public.set_asset_lending(pg_temp.id('ball'), true, 5)$$), 'ERR 22023 a loan is 15 minutes to 30 days', 'a loan is at least 15 minutes');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.keep('co', $$public.check_out_asset(pg_temp.id('ball'), 'guest', ' Pat Guest ', pg_temp.id('c1'), '555-0100')$$), 'id', 'staff lend the ball');
select is(pg_temp.v($$public.check_out_asset(pg_temp.id('ball'), 'guest', 'Pat Guest', pg_temp.id('c1')) = pg_temp.g('co')$$), 'true', 'a double press lends it once');
select is(pg_temp.v($$public.check_out_asset(pg_temp.id('ball'), 'guest', 'Other', gen_random_uuid())$$), 'ERR 22023 this is already out on loan', 'one open loan at a time');
select is(pg_temp.v($$public.check_out_asset(pg_temp.id('net'), 'guest', 'Other', pg_temp.id('c1'))$$), 'ERR 22023 that submission id was already used', 'a submission id is for one piece of equipment');
select is(pg_temp.v($$public.check_out_asset(pg_temp.id('net'), 'guest', '', gen_random_uuid())$$), 'ERR 22023 the borrower''s name needs 1 to 200 characters', 'a loan needs a name');
select is(pg_temp.v($$public.check_out_asset(pg_temp.id('net'), 'staff', 'x', gen_random_uuid(), null, now() - interval '1 hour')$$), 'ERR 22023 a loan ends within 30 days, in the future', 'due in the future');
select is(pg_temp.v($$(select string_agg(asset_name || ':' || coalesce(borrower_name, '-') || ':' || lendable || ':' || overdue, ' ' order by asset_name) from public.checkout_desk(pg_temp.id('loc_a1')))$$),
  'Badminton net:-:true:false Basketball 1:Pat Guest:true:false', 'the desk shows both, and who has the ball');
select is(pg_temp.v($$(select due_at = now() + interval '60 minutes' from public.checkout_desk(pg_temp.id('loc_a1')) where checkout_id is not null)$$), 'true', 'due after the usual hour');
select is(pg_temp.cnt('asset_checkouts'), 0::bigint, 'staff do not read the table of loans');
select is(pg_temp.v($$public.checkout_desk(pg_temp.id('loc_a2'))$$), 'ERR 42501 not allowed', 'nor another location''s desk');
select is(pg_temp.v($$public.extend_checkout(pg_temp.g('co'), now() + interval '31 days')$$), 'ERR 22023 a loan ends within 30 days, in the future', 'not past 30 days');
select is(pg_temp.v($$public.extend_checkout(pg_temp.g('co'), now() + interval '3 hours')$$), '', 'more time');
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values (pg_temp.id('org_a'), pg_temp.id('p_staff_a1'), pg_temp.id('loc_a1'), 'checkout', 'view');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$(select borrower_name is null and borrower_contact is null and checkout_id is not null from public.checkout_desk(pg_temp.id('loc_a1')) where asset_name = 'Basketball 1')$$), 'true', 'someone who may only look sees that it is out, not who has it');
select is(pg_temp.v($$public.return_asset(pg_temp.g('co'))$$), 'ERR 42501 not allowed', 'and cannot take it back');
select pg_temp.act_as('postgres');
delete from public.user_permissions where module_key = 'checkout';
update public.asset_checkouts set due_at = checked_out_at + interval '1 microsecond' where id = pg_temp.g('co');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select checkouts_overdue from public.admin_attention(pg_temp.id('loc_a1')))$$), '0', 'due this instant is not overdue yet');
select pg_temp.act_as('postgres');
set session_replication_role = replica;
update public.asset_checkouts set checked_out_at = now() - interval '2 hours', due_at = now() - interval '1 hour' where id = pg_temp.g('co');
set session_replication_role = origin;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select checkouts_overdue from public.admin_attention(pg_temp.id('loc_a1')))$$), '1', 'a late one is on the admin home');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.v($$public.return_asset(pg_temp.g('co'), 'broken')$$), 'ERR 22023 choose fine, damaged or lost', 'fine, damaged or lost');
select is(pg_temp.v($$public.return_asset(pg_temp.g('co'), 'damaged', 'Pat said it burst')$$), '', 'it comes back damaged');
select is(pg_temp.v($$public.return_asset(pg_temp.g('co'), 'ok')$$), '', 'a second press changes nothing');
select is(pg_temp.val($$(select o.return_condition || '/' || a.status || '/' || a.out_of_service_reason from public.asset_checkouts o join public.assets a on a.id = o.asset_id)$$),
  'damaged/out_of_service/Came back damaged from a loan', 'the ball is out of service, with no name in the reason');
select is(pg_temp.val($$(select count(*) from public.outbox_events e where e.type = 'asset.out_of_service' and e.entity_id = pg_temp.id('ball'))$$), '1', 'one asset.out_of_service event');
select is(pg_temp.v($$public.check_out_asset(pg_temp.id('ball'), 'guest', 'Next', gen_random_uuid())$$), 'ERR 22023 this is out of service', 'and is not lent again');
select is(pg_temp.keep('co2', $$public.check_out_asset(pg_temp.id('net'), 'staff', 'Sue', gen_random_uuid())$$), 'id', 'the net goes out');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$public.set_asset_lending(pg_temp.id('net'), false)$$), '', 'it is taken off the list while out');
select is(pg_temp.v($$(select checkout_id is not null and not lendable from public.checkout_desk(pg_temp.id('loc_a1')) where asset_name = 'Badminton net')$$), 'true', 'the desk still shows it until it is back');
select is(pg_temp.v($$public.return_asset(pg_temp.g('co2'))$$), '', 'it is taken back');
select is(pg_temp.cnt('asset_checkouts'), 2::bigint, 'an admin of the module reads the history');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.cnt('asset_checkouts'), 0::bigint, 'another organization reads none');
select is(pg_temp.v($$public.return_asset(pg_temp.g('co2'))$$), 'ERR 42501 not allowed', 'nor touches a loan');
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log l where l.table_name = 'asset_checkouts' and (l.new_row::text ~ 'Pat|555|burst' or l.old_row::text ~ 'Pat|555|burst')), 0::bigint,
  'no borrower, contact or note is in the audit log');
select is(pg_temp.due_for_purge('asset_checkouts'), '0', 'a loan that came back today is not purged');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'equipment', false);
update public.assets set status = 'in_service', out_of_service_reason = null where id = pg_temp.id('ball');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.v($$(select count(*) from public.lending_list(pg_temp.id('loc_a1')))$$), '2', 'with equipment switched off, the manager still sees and can change the lending list');
select pg_temp.act_as('postgres');
update public.locations set archived_at = now() where id = pg_temp.id('loc_a1');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.check_out_asset(pg_temp.id('ball'), 'guest', 'Next', gen_random_uuid())$$), 'ERR 22023 this location is archived', 'nothing is lent at an archived location');
select is(pg_temp.v($$public.set_asset_lending(pg_temp.id('ball'), true)$$), 'ERR 22023 this location is archived', 'nor put on its list');
select pg_temp.act_as('postgres');
update public.locations set archived_at = null where id = pg_temp.id('loc_a1');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values
  (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checkout', false), (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'lost_found', false);
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.v($$public.checkout_desk(pg_temp.id('loc_a1'))$$), 'ERR 42501 not allowed', 'switched off at a location, the desk is closed');
select is(pg_temp.v($$public.record_lost_item(pg_temp.id('loc_a1'), 'bag', 'x', gen_random_uuid())$$), 'ERR 42501 not allowed', 'and so is lost and found');
select is(pg_temp.v($$(select coalesce(lost_items_past_hold::text, 'null') || coalesce(checkouts_overdue::text, 'null') from public.admin_attention(pg_temp.id('loc_a1')))$$), 'nullnull', 'with no counts');

select pg_temp.act_as('postgres');
select * from finish();
rollback;
