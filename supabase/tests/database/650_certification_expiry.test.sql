-- Slice 7b (20261222000200_certification_expiry): the qualification reminder sweep (steps 30 / 7 / 1 / 0 in the
-- organization's time zone, once per person qualification, expiry date and step; a missed day sends the step due; a renewed
-- date starts fresh; the hourly cap per organization), its event payload, the worker reads (the place and the recipients
-- from the current state, the module switch), and the two reads (the admin "Expiring" list, the person's own).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(63);

-- Independent of supabase/seed.sql: clear the rows a seeded database may hold that this file counts.
set session_replication_role = replica;
delete from private.qualification_expiry_reminders;
delete from public.person_qualifications;
set session_replication_role = origin;
delete from private.rate_limit_counters;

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

-- Helpers (this file only).
-- f: the value of a scalar statement as text ('null' for NULL), or 'SQLSTATE message' when it fails.
create function pg_temp.f(p_sql text) returns text language plpgsql as $$
declare r text;
begin
  execute p_sql into r;
  return coalesce(r, 'null');
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.f(text) to public;
-- today: the organization's local date (owner's rights).
create function pg_temp.today(p_org text) returns date language sql stable security definer set search_path = '' as $$
  select private.organization_today(pg_temp.id(p_org)) $$;
grant execute on function pg_temp.today(text) to public;
-- evs: qualification.expiring events of a person qualification (owner's rights), optionally of one step.
create function pg_temp.evs(p_pq text, p_step int default null) returns bigint language sql stable security definer set search_path = '' as $$
  select count(*) from public.outbox_events e where e.type = 'qualification.expiring' and e.entity_id = pg_temp.id(p_pq)
    and (p_step is null or (e.payload ->> 'step')::int = p_step) $$;
grant execute on function pg_temp.evs(text, int) to public;
create function pg_temp.ev_id(p_pq text, p_step int) returns uuid language sql stable security definer set search_path = '' as $$
  select e.id from public.outbox_events e where e.type = 'qualification.expiring' and e.entity_id = pg_temp.id(p_pq)
    and (e.payload ->> 'step')::int = p_step order by e.created_at desc limit 1 $$;
grant execute on function pg_temp.ev_id(text, int) to public;
-- fixture_evs: every qualification.expiring event of the two fixture organizations.
create function pg_temp.fixture_evs() returns bigint language sql stable security definer set search_path = '' as $$
  select count(*) from public.outbox_events e where e.type = 'qualification.expiring'
    and e.organization_id in (pg_temp.id('org_a'), pg_temp.id('org_b')) $$;
grant execute on function pg_temp.fixture_evs() to public;
-- sweep: run the sweep as the server key; the number of events it emitted (or the error).
create function pg_temp.sweep() returns text language plpgsql as $$
declare r text;
begin
  perform pg_temp.act_as('service_role');
  r := pg_temp.f('select public.emit_qualification_expiry_reminders(500)');
  perform pg_temp.act_as('postgres');
  return r;
end $$;
-- key: the fixture name of a person or person qualification id (for readable lists).
create function pg_temp.key(p_id uuid) returns text language sql immutable as $$
  select coalesce((select v.k from unnest(array['p_orgadmin_a', 'p_locadmin_a1', 'p_manager_a1', 'p_staff_a1', 'p_staff_a2', 'p_disabled_a',
                                                'p_unassigned_a', 'p_orgadmin_b', 'p_staff_b1', 'pq_7', 'pq_29', 'pq_40', 'pq_today', 'pq_past',
                                                'pq_arch_q', 'pq_dis', 'pq_none', 'pq_b1', 'pq_open', 'pq_6', 'pq_cap']) v (k)
                   where pg_temp.id(v.k) = p_id), p_id::text) $$;
grant execute on function pg_temp.key(uuid) to public;
-- who: the recipients of an event, as 'reason:person' sorted (server key).
create function pg_temp.who(p_ev uuid) returns text language plpgsql as $$
declare r text;
begin
  perform pg_temp.act_as('service_role');
  select string_agg(x.t, ',' order by x.t collate "C") into r
  from (select w.reason || ':' || pg_temp.key(w.person_id) as t from public.worker_qualification_expiry_recipients(p_ev) w) x;
  perform pg_temp.act_as('postgres');
  return coalesce(r, '');
end $$;
-- expiring: the "Expiring" list as the current role, as person qualification names in the list's order.
create function pg_temp.expiring(p_org text, p_days int) returns text language plpgsql as $$
declare r text;
begin
  select string_agg(pg_temp.key(x.person_qualification_id), ',' order by x.expires_on, pg_temp.key(x.person_qualification_id)) into r
  from public.expiring_qualifications(pg_temp.id(p_org), p_days) x;
  return coalesce(r, '');
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.expiring(text, int) to public;
create function pg_temp.module(p_loc text, p_module text, p_on boolean) returns void language sql as $$
  insert into public.location_modules (organization_id, location_id, module_key, enabled)
  select l.organization_id, l.id, p_module, p_on from public.locations l where l.id = pg_temp.id(p_loc)
  on conflict (location_id, module_key) do update set enabled = excluded.enabled $$;

-- Qualifications and who holds them (owner's rights; the API roles write them only through the staffing RPCs).
insert into public.qualifications (id, organization_id, name) values
  (pg_temp.id('q_cpr'), pg_temp.id('org_a'), 'CPR'), (pg_temp.id('q_guard'), pg_temp.id('org_a'), 'Lifeguard'),
  (pg_temp.id('q_old'), pg_temp.id('org_a'), 'Old badge'), (pg_temp.id('q_cpr_b'), pg_temp.id('org_b'), 'CPR');
update public.qualifications set archived_at = now() where id = pg_temp.id('q_old');
insert into public.person_qualifications (id, organization_id, person_id, qualification_id, expires_on)
select pg_temp.id(v.k), pg_temp.id(v.org), pg_temp.id(v.person), pg_temp.id(v.q), pg_temp.today(v.org) + v.d
from (values ('pq_7',      'org_a', 'p_staff_a1',   'q_cpr',   7),    -- step 7
             ('pq_29',     'org_a', 'p_staff_a1',   'q_guard', 29),   -- step 30 (missed the day it had 30 left)
             ('pq_40',     'org_a', 'p_staff_a2',   'q_guard', 40),   -- too early
             ('pq_today',  'org_a', 'p_manager_a1', 'q_guard', 0),    -- step 0, its last valid day
             ('pq_past',   'org_a', 'p_manager_a1', 'q_cpr',   -3),   -- already expired: no reminder
             ('pq_arch_q', 'org_a', 'p_staff_a2',   'q_old',   7),    -- an archived qualification: no reminder
             ('pq_dis',    'org_a', 'p_disabled_a', 'q_cpr',   7),    -- a disabled account: no reminder
             ('pq_none',   'org_a', 'p_unassigned_a','q_cpr',  7),    -- a person with no assignment: no reminder
             ('pq_b1',     'org_b', 'p_staff_b1',   'q_cpr_b', 1))    -- step 1, in org B
     v (k, org, person, q, d);
insert into public.person_qualifications (id, organization_id, person_id, qualification_id, expires_on)
values (pg_temp.id('pq_open'), pg_temp.id('org_a'), pg_temp.id('p_locadmin_a1'), pg_temp.id('q_cpr'), null);  -- never expires

-- ===========================================================================
-- 1. The steps
-- ===========================================================================
select is(array(select private.expiry_step_for(d) from unnest(array[-1, 0, 1, 2, 7, 8, 30, 31, null]) d),
  array[null, 0, 1, 7, 7, 30, 30, null, null]::int[], 'the step due for -1, 0, 1, 2, 7, 8, 30, 31 and null days left');
select is(private.expiry_reminder_steps(), array[30, 7, 1, 0], 'the steps are 30, 7, 1 and 0 days');
select is(pg_temp.today('org_a'), (now() at time zone 'America/New_York')::date, 'today is the organization''s local date (its default time zone)');

-- ===========================================================================
-- 2. The sweep
-- ===========================================================================
select is(pg_temp.sweep(), '4', 'the first run emits four reminders (7, 30, 0 days in org A; 1 day in org B)');
select is(pg_temp.fixture_evs(), 4::bigint, 'four qualification.expiring events in the fixture organizations');
select is(pg_temp.evs('pq_7', 7), 1::bigint, 'one 7-day reminder for a qualification with 7 days left');
select is(pg_temp.evs('pq_29', 30), 1::bigint, 'a missed day still sends the step due (30 days, at 29 left)');
select is(pg_temp.evs('pq_today', 0), 1::bigint, 'one reminder on the last valid day (step 0)');
select is(pg_temp.evs('pq_b1', 1), 1::bigint, 'one 1-day reminder in org B');
select is(pg_temp.evs('pq_40') + pg_temp.evs('pq_past') + pg_temp.evs('pq_open'), 0::bigint, 'none too early, after expiry, or without an expiry');
select is(pg_temp.evs('pq_arch_q') + pg_temp.evs('pq_dis') + pg_temp.evs('pq_none'), 0::bigint,
  'none for an archived qualification, a disabled account or a person without an assignment');
select is(pg_temp.sweep(), '0', 'GATE: a second run emits nothing');
select is(pg_temp.evs('pq_7'), 1::bigint, 'GATE: still exactly one event for the qualification with 7 days left');
select is((select count(*) from private.qualification_expiry_reminders where person_qualification_id = pg_temp.id('pq_7')), 1::bigint,
  'one ledger row for it');
select is((select step || ' ' || expires_on || ' ' || (event_id = pg_temp.ev_id('pq_7', 7))::text from private.qualification_expiry_reminders
           where person_qualification_id = pg_temp.id('pq_7')), '7 ' || (pg_temp.today('org_a') + 7)::text || ' true',
  'the ledger row holds the step, the date and the event');

-- The event: ids, the date and the step only; organization-wide.
select is((select e.payload from public.outbox_events e where e.id = pg_temp.ev_id('pq_7', 7)),
  jsonb_build_object('person_qualification_id', pg_temp.id('pq_7'), 'person_id', pg_temp.id('p_staff_a1'), 'qualification_id', pg_temp.id('q_cpr'),
                     'expires_on', pg_temp.today('org_a') + 7, 'step', 7),
  'the payload is the person qualification, person, qualification, expiry date and step, nothing else');
select is((select e.location_id is null and e.organization_id = pg_temp.id('org_a') and e.entity_table = 'person_qualifications'
           from public.outbox_events e where e.id = pg_temp.ev_id('pq_7', 7)), true, 'the event is organization-wide, about the person qualification');

-- A step already sent is never sent again, the next one is (simulate the 30-day reminder sent earlier for a date 6 days away).
insert into public.person_qualifications (id, organization_id, person_id, qualification_id, expires_on)
values (pg_temp.id('pq_6'), pg_temp.id('org_a'), pg_temp.id('p_staff_a2'), pg_temp.id('q_cpr'), pg_temp.today('org_a') + 6);
select is(pg_temp.sweep(), '1', 'a qualification with 6 days left: one reminder');
select is(pg_temp.evs('pq_6', 7) || '/' || pg_temp.evs('pq_6', 30), '1/0', 'the 7-day step, not the 30-day step it skipped');
select is(pg_temp.sweep(), '0', 'and nothing on the next run');

-- A renewed date starts fresh: the same step for the new date is sent again; the old event tells nobody.
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select public.set_person_qualification(%L, %L, %L, null, %L)', pg_temp.id('org_a'), pg_temp.id('p_staff_a1'),
  pg_temp.id('q_cpr'), pg_temp.today('org_a') + 5)), pg_temp.id('pq_7')::text, '(setup) the org admin renews the CPR of staff A1 to a new date');
select pg_temp.act_as('postgres');
select is(pg_temp.who(pg_temp.ev_id('pq_7', 7)), '', 'the event for the old date tells nobody');
select is(pg_temp.sweep(), '1', 'the renewed date gets its own 7-day reminder');
select is(pg_temp.evs('pq_7', 7), 2::bigint, 'two 7-day events in all, one per date');
select is((select count(*) from private.qualification_expiry_reminders where person_qualification_id = pg_temp.id('pq_7')), 2::bigint,
  'two ledger rows, one per date');
select is(pg_temp.sweep(), '0', 'and nothing more');

-- The hourly cap per organization: a held-back reminder leaves no ledger row and is sent by a later run.
insert into public.person_qualifications (id, organization_id, person_id, qualification_id, expires_on)
values (pg_temp.id('pq_cap'), pg_temp.id('org_a'), pg_temp.id('p_locadmin_a1'), pg_temp.id('q_guard'), pg_temp.today('org_a') + 1);
select pg_temp.act_as('service_role');
select count(public.consume_rate_limit('qualification.expiring', pg_temp.id('org_a')::text, 200, 3600)) >= 0 as setup from generate_series(1, 200);
select is(public.consume_rate_limit('qualification.expiring', pg_temp.id('org_a')::text, 200, 3600), false,
  '(setup) the organization''s hourly cap of 200 is used up');
select pg_temp.act_as('postgres');
select is(pg_temp.sweep(), '0', 'over the cap: nothing is sent');
select is((select count(*) from private.qualification_expiry_reminders where person_qualification_id = pg_temp.id('pq_cap')), 0::bigint,
  'and nothing is recorded');
delete from private.rate_limit_counters;
select is(pg_temp.sweep(), '1', 'the next run (a new hour) sends it');
select is(pg_temp.evs('pq_cap', 1), 1::bigint, 'the 1-day reminder');

select is(pg_temp.f('select public.emit_qualification_expiry_reminders(0)'), '22023 invalid limit', 'the limit is 1 to 5000');

-- ===========================================================================
-- 3. Worker reads
-- ===========================================================================
select pg_temp.act_as('service_role');
select is((select w.qualification_name || ' ' || w.days_left || ' ' || w.step || ' ' || w.timezone
           from public.worker_qualification_for_event(pg_temp.ev_id('pq_29', 30)) w), 'Lifeguard 29 30 America/New_York',
  'the place of an event: the qualification''s name, days left today, the step and the zone');
select is((select count(*) from public.worker_qualification_for_event(pg_temp.id('nope'))), 0::bigint, 'nothing for an unknown event');
select pg_temp.act_as('postgres');
select is(pg_temp.who(pg_temp.ev_id('pq_29', 30)),
  'certifications_admin:p_locadmin_a1,certifications_admin:p_manager_a1,certifications_admin:p_orgadmin_a,own:p_staff_a1',
  'recipients: the person, and the certifications admins over them (organization scope and at their location)');
select is(pg_temp.who(pg_temp.ev_id('pq_today', 0)),
  'certifications_admin:p_locadmin_a1,certifications_admin:p_orgadmin_a,own:p_manager_a1',
  'the person is never told as their own admin');
select is(pg_temp.who(pg_temp.ev_id('pq_b1', 1)), 'certifications_admin:p_orgadmin_b,own:p_staff_b1', 'org B: org B people only');
select is(pg_temp.who(pg_temp.ev_id('pq_6', 7)), 'certifications_admin:p_orgadmin_a,own:p_staff_a2',
  'staff at A2: the A1 admins are not over them');
-- The module switch: certifications off at A1 leaves the organization-scope admin only.
select pg_temp.module('loc_a1', 'certifications', false);
select is(pg_temp.who(pg_temp.ev_id('pq_29', 30)), 'certifications_admin:p_orgadmin_a',
  'certifications off at A1: neither the person (staff at A1 only) nor the A1 admins are told');
select pg_temp.module('loc_a1', 'certifications', true);
-- An archived qualification, an archived person: nobody.
update public.qualifications set archived_at = now() where id = pg_temp.id('q_guard');
select is(pg_temp.who(pg_temp.ev_id('pq_29', 30)), '', 'an archived qualification: nobody');
update public.qualifications set archived_at = null where id = pg_temp.id('q_guard');
update public.people set archived_at = now() where id = pg_temp.id('p_staff_b1');
select is(pg_temp.who(pg_temp.ev_id('pq_b1', 1)), '', 'an archived person: nobody');
update public.people set archived_at = null where id = pg_temp.id('p_staff_b1');
select is(pg_temp.who(pg_temp.id('nope')), '', 'an unknown event: nobody');

-- ===========================================================================
-- 4. The admin "Expiring" list
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.expiring('org_a', 60), 'pq_past,pq_today,pq_cap,pq_7,pq_6,pq_dis,pq_none,pq_29,pq_40',
  'the org admin: every expired one and every one in the next 60 days, soonest first (archived qualifications left out)');
select is((select x.days_left || ' ' || x.qualification_name from public.expiring_qualifications(pg_temp.id('org_a'), 60) x
           where x.person_qualification_id = pg_temp.id('pq_past')), '-3 CPR', 'an expired one has negative days left');
select is(pg_temp.expiring('org_a', 6), 'pq_past,pq_today,pq_cap,pq_7,pq_6', 'a shorter window');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.expiring('org_a', 60), 'pq_past,pq_today,pq_cap,pq_7,pq_dis,pq_29',
  'a certifications admin at A1: only the people assigned at A1');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select count(*) from public.expiring_qualifications(%L, 60)', pg_temp.id('org_a'))), '42501 not allowed',
  'staff (certifications view): refused');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.f(format('select count(*) from public.expiring_qualifications(%L, 60)', pg_temp.id('org_a'))), '42501 not allowed',
  'another organization: refused');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.f(format('select count(*) from public.expiring_qualifications(%L, 60)', pg_temp.id('org_a'))), '42501 not allowed',
  'the org admin without the second sign-in step: refused');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.f(format('select count(*) from public.expiring_qualifications(%L, 400)', pg_temp.id('org_a'))), '22023 invalid days',
  'at most 366 days ahead');
select pg_temp.act_as('anon');
select is(pg_temp.f(format('select count(*) from public.expiring_qualifications(%L, 60)', pg_temp.id('org_a'))),
  '42501 permission denied for function expiring_qualifications', 'anon cannot call it');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'certifications', false);
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f(format('select count(*) from public.expiring_qualifications(%L, 60)', pg_temp.id('org_a'))), '42501 not allowed',
  'certifications off at A1: the A1 manager is refused');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'certifications', true);

-- ===========================================================================
-- 5. The person's own
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
select is(array(select x.qualification_name || ' ' || x.days_left from public.my_expiring_qualifications(pg_temp.id('org_a')) x),
  array['CPR 5', 'Lifeguard 29'], 'staff A1 sees their own two, soonest first');
select is((select count(*) from public.my_expiring_qualifications(pg_temp.id('org_b'))), 0::bigint, 'nothing in another organization');
select pg_temp.act_as('u_staff_a2');
select is(array(select x.qualification_name || ' ' || x.days_left from public.my_expiring_qualifications(pg_temp.id('org_a')) x),
  array['CPR 6', 'Lifeguard 40'], 'staff A2 sees their own (an archived qualification left out)');
select pg_temp.act_as('u_manager_a1');
select is(array(select x.qualification_name || ' ' || x.days_left from public.my_expiring_qualifications(pg_temp.id('org_a')) x),
  array['CPR -3', 'Lifeguard 0'], 'expired in the last 30 days, and today');
select pg_temp.act_as('u_noaccount');
select is((select count(*) from public.my_expiring_qualifications(pg_temp.id('org_a'))), 0::bigint, 'no account: nothing');
select pg_temp.act_as('u_disabled_a');
select is((select count(*) from public.my_expiring_qualifications(pg_temp.id('org_a'))), 0::bigint, 'a disabled account: nothing');
select pg_temp.act_as('anon');
select is(pg_temp.f(format('select count(*) from public.my_expiring_qualifications(%L)', pg_temp.id('org_a'))),
  '42501 permission denied for function my_expiring_qualifications', 'anon cannot call it');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'certifications', false);
select pg_temp.act_as('u_staff_a1');
select is((select count(*) from public.my_expiring_qualifications(pg_temp.id('org_a'))), 0::bigint, 'certifications off where staff A1 works: nothing');
select pg_temp.act_as('postgres');
select pg_temp.module('loc_a1', 'certifications', true);

-- ===========================================================================
-- 6. The ledger is private
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(left(pg_temp.f('select count(*) from private.qualification_expiry_reminders'), 5), '42501',
  'no signed-in user reads the ledger');
select pg_temp.act_as('service_role');
select is(left(pg_temp.f('select count(*) from private.qualification_expiry_reminders'), 5), '42501',
  'nor the server key');
select pg_temp.act_as('postgres');
select is((select count(*) from pg_class c where c.oid = 'private.qualification_expiry_reminders'::regclass and c.relrowsecurity), 1::bigint,
  'RLS is on for the ledger');

select * from finish();
rollback;
