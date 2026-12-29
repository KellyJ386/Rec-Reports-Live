-- Records lane wiring (20261222000600_records_wiring): the three admin home counts that admin_attention gains at the end
-- (audit_destruction_pending, qualifications_expiring_30d, documents_expiring_30d), who sees each (allowed and denied,
-- every deny with an allowed twin), what each counts, and the jobs of private.install_job_schedule() (fourteen with billing, schedule imports and readings).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(25);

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

-- ---------------------------------------------------------------------------
-- Rows (as the owner). T = the organization's today, D1 / D2 / DB = the location's today (A1, A2, B1).
-- ---------------------------------------------------------------------------
-- audit log deletions: one pending and one cancelled in org A, one pending in org B
insert into public.audit_destructions (organization_id, covers_from, covers_until, row_count, archive_ids) values
  (pg_temp.id('org_a'), timestamptz '2001-01-01 00:00+00', timestamptz '2001-01-31 00:00+00', 1, '{}'::uuid[]),
  (pg_temp.id('org_b'), timestamptz '2001-01-01 00:00+00', timestamptz '2001-01-31 00:00+00', 1, '{}'::uuid[]);
insert into public.audit_destructions (organization_id, status, covers_from, covers_until, row_count, archive_ids,
                                       cancelled_by_person_id, cancelled_at)
values (pg_temp.id('org_a'), 'cancelled', timestamptz '2000-01-01 00:00+00', timestamptz '2000-01-31 00:00+00', 1, '{}'::uuid[],
        pg_temp.id('p_orgadmin_a'), now());

-- qualifications
insert into public.qualifications (id, organization_id, name, archived_at) values
  (pg_temp.id('wq_cpr'),   pg_temp.id('org_a'), 'Wiring CPR', null),
  (pg_temp.id('wq_aid'),   pg_temp.id('org_a'), 'Wiring first aid', null),
  (pg_temp.id('wq_guard'), pg_temp.id('org_a'), 'Wiring lifeguard', null),
  (pg_temp.id('wq_old'),   pg_temp.id('org_a'), 'Wiring old', now()),
  (pg_temp.id('wq_b'),     pg_temp.id('org_b'), 'Wiring CPR', null);
insert into public.person_qualifications (organization_id, person_id, qualification_id, expires_on)
select pg_temp.id(v.org), pg_temp.id(v.p), pg_temp.id(v.q), private.organization_today(pg_temp.id(v.org)) + v.d
from (values
  ('org_a', 'p_staff_a1',     'wq_cpr',   10),   -- A1: counted
  ('org_a', 'p_staff_a1',     'wq_aid',   40),   -- too far ahead
  ('org_a', 'p_staff_a1',     'wq_guard', -1),   -- already expired
  ('org_a', 'p_staff_a1',     'wq_old',    5),   -- archived qualification
  ('org_a', 'p_manager_a1',   'wq_cpr',    0),   -- A1: counted (the last valid day is today)
  ('org_a', 'p_disabled_a',   'wq_cpr',    5),   -- disabled account: not an active member
  ('org_a', 'p_unassigned_a', 'wq_cpr',    5),   -- no assignment anywhere
  ('org_a', 'p_staff_a2',     'wq_cpr',   30),   -- A2 only: counted there (30 days is the edge)
  ('org_b', 'p_staff_b1',     'wq_b',      3)    -- B1: counted
) v (org, p, q, d);

-- documents
insert into public.documents (organization_id, location_id, category_id, title, expires_on, created_by_person_id,
                              client_submission_id, archived_at, archived_by_person_id)
select pg_temp.id(v.org), case when v.loc is null then null else pg_temp.id(v.loc) end, c.id, 'Wiring doc ' || v.k,
       case when v.d is null then null
            else private.document_today(pg_temp.id(v.org), case when v.loc is null then null else pg_temp.id(v.loc) end) + v.d end,
       pg_temp.id(v.admin), pg_temp.id('wdoc_csid_' || v.k),
       case when v.archived then now() end, case when v.archived then pg_temp.id(v.admin) end
from (values
  ('a1_soon',    'org_a', 'loc_a1', 5,    false, 'p_orgadmin_a'),   -- A1: counted
  ('a1_expired', 'org_a', 'loc_a1', -3,   false, 'p_orgadmin_a'),   -- A1: counted (expired, still in use)
  ('a1_far',     'org_a', 'loc_a1', 40,   false, 'p_orgadmin_a'),   -- too far ahead
  ('a1_archived','org_a', 'loc_a1', 5,    true,  'p_orgadmin_a'),   -- archived
  ('a1_never',   'org_a', 'loc_a1', null, false, 'p_orgadmin_a'),   -- does not expire
  ('org_wide',   'org_a', null,     5,    false, 'p_orgadmin_a'),   -- the whole organization: no location's count
  ('a2_soon',    'org_a', 'loc_a2', 30,   false, 'p_orgadmin_a'),   -- A2: counted (30 days is the edge)
  ('b1_soon',    'org_b', 'loc_b1', 1,    false, 'p_orgadmin_b')    -- B1: counted
) v (k, org, loc, d, archived, admin)
join public.document_categories c on c.organization_id = pg_temp.id(v.org) and c.key = 'safety';

-- the three new counts, as the current role (or the refusal's SQLSTATE)
create function pg_temp.rec(p_loc text) returns text language plpgsql as $$
declare r text;
begin
  select row(a.audit_destruction_pending, a.qualifications_expiring_30d, a.documents_expiring_30d)::text into r
  from public.admin_attention(pg_temp.id(p_loc)) a;
  return r;
exception when others then return 'ERR ' || sqlstate;
end $$;
grant execute on function pg_temp.rec(text) to public;

-- ---------------------------------------------------------------------------
-- The columns: every earlier one in its place, the three new ones at the end
-- ---------------------------------------------------------------------------
select is((select array_agg(n order by o) from pg_proc p,
           unnest(p.proargnames, p.proargmodes::text[]) with ordinality as a (n, m, o)
           where p.oid = 'public.admin_attention(uuid)'::regprocedure and a.m = 't'),
  array['overdue_tasks', 'uncovered_shifts_48h', 'missed_checklists_today', 'open_checklists_now', 'incidents_waiting',
        'accidents_waiting', 'pending_time_off', 'pending_swaps_and_claims', 'handoffs_unread_by_me', 'over_capacity_today',
        'coverage_gaps_48h', 'open_urgent_requests', 'overdue_work_orders', 'no_shows_today', 'open_punches_over_16h',
        'audit_destruction_pending', 'qualifications_expiring_30d', 'documents_expiring_30d', 'overdue_invoices',
        'unpriced_bookings', 'import_sources_failing', 'out_of_range_readings_today', 'missed_readings_today', 'lost_items_past_hold', 'checkouts_overdue']::text[],
  'admin_attention returns the fifteen earlier counts in order, then the three records counts, the two billing counts, the schedule imports count and the two readings counts (20261225000300)');
select is((select prosecdef from pg_proc where oid = 'public.admin_attention(uuid)'::regprocedure), true,
  'admin_attention is still SECURITY DEFINER');
select ok(has_function_privilege('authenticated', 'public.admin_attention(uuid)', 'execute')
          and not has_function_privilege('anon', 'public.admin_attention(uuid)', 'execute'),
  'signed-in users can call it; anon cannot');

-- ---------------------------------------------------------------------------
-- Allowed
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.rec('loc_a1'), '(1,2,2)',
  'org admin A at A1: 1 pending audit log deletion (the cancelled one is not counted), 2 qualifications and 2 documents');
select is(pg_temp.rec('loc_a2'), '(1,1,1)',
  'org admin A at A2: the same organization-wide deletion count; only A2''s qualification and document');
select is((select a.no_shows_today is not null and a.overdue_tasks is not null from public.admin_attention(pg_temp.id('loc_a1')) a), true,
  'the earlier counts still come back for org admin A');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.rec('loc_b1'), '(1,1,1)', 'org admin B at B1: only org B''s rows');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.rec('loc_a1'), '(,2,2)',
  'location admin at A1: qualifications and documents (certifications and documents admin there), no audit log deletions');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.rec('loc_a1'), '(,2,)',
  'manager at A1: qualifications (certifications admin); documents is edit only, so null');

-- ---------------------------------------------------------------------------
-- Denied (null, never zero), each with the allowed twin above
-- ---------------------------------------------------------------------------
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.rec('loc_a1'), '(,,)', 'staff at A1: all three null (twin: the org admin sees them)');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.rec('loc_a1'), 'ERR 42501', 'org admin A without two-step sign-in: refused, as before (twin: the same person at aal2)');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.rec('loc_a2'), 'ERR 42501', 'location admin of A1 asking about A2: refused (twin: A1 above)');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.rec('loc_a1'), 'ERR 42501', 'org admin B asking about A1: refused (twin: B1 above)');
select pg_temp.act_as('anon');
select is(pg_temp.rec('loc_a1'), 'ERR 42501', 'anon: refused');

-- the switches of the count's own module, through a per-person override (twin: the manager above)
select pg_temp.act_as('postgres');
insert into public.user_permissions (organization_id, person_id, location_id, module_key, level) values
  (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), 'certifications', 'view'),
  (pg_temp.id('org_a'), pg_temp.id('p_manager_a1'), pg_temp.id('loc_a1'), 'documents', 'admin');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.rec('loc_a1'), '(,,2)',
  'manager at A1 with certifications lowered to view and documents raised to admin: the qualifications count goes, the documents count comes');
select pg_temp.act_as('postgres');
delete from public.user_permissions where person_id = pg_temp.id('p_manager_a1') and module_key in ('certifications', 'documents');

-- the counts follow the rows
update public.audit_destructions set status = 'cancelled', cancelled_by_person_id = pg_temp.id('p_orgadmin_a'), cancelled_at = now()
where organization_id = pg_temp.id('org_a') and status = 'pending';
update public.documents set archived_at = now(), archived_by_person_id = pg_temp.id('p_orgadmin_a')
where title = 'Wiring doc a1_soon';
update public.person_qualifications set expires_on = expires_on + 60
where person_id = pg_temp.id('p_manager_a1') and qualification_id = pg_temp.id('wq_cpr');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.rec('loc_a1'), '(0,1,1)',
  'after cancelling the deletion, archiving a document and renewing a qualification: 0, 1 and 1 (zero, not null)');

-- ---------------------------------------------------------------------------
-- The fourteen jobs (stand-ins for pg_cron, pg_net and Vault, as in 300)
-- ---------------------------------------------------------------------------
select pg_temp.act_as('postgres');
create schema cron;
create table cron.job (jobid bigserial primary key, jobname text unique, schedule text, command text);
create function cron.schedule(job_name text, schedule text, command text) returns bigint language sql
  as $f$ insert into cron.job (jobname, schedule, command) values (job_name, schedule, command) returning jobid $f$;
create function cron.unschedule(job_id bigint) returns boolean language sql
  as $f$ delete from cron.job where jobid = job_id returning true $f$;
create schema net;
create function net.http_get(url text, params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds integer default 5000)
  returns bigint language sql as $f$ select 1::bigint $f$;
do $d$ begin
  if to_regclass('vault.decrypted_secrets') is null then
    create schema if not exists vault;
    create table vault.decrypted_secrets (name text, decrypted_secret text);
  end if;
end $d$;
create function pg_temp.set_secret(p_name text, p_value text) returns void language plpgsql as $f$
begin
  if to_regprocedure('vault.create_secret(text,text,text,uuid)') is not null then
    execute 'delete from vault.secrets where name = $1' using p_name;
    if p_value is not null then execute 'select vault.create_secret($1, $2)' using p_value, p_name; end if;
  else
    execute 'delete from vault.decrypted_secrets where name = $1' using p_name;
    if p_value is not null then
      execute 'insert into vault.decrypted_secrets (name, decrypted_secret) values ($1, $2)' using p_name, p_value;
    end if;
  end if;
end $f$;
select pg_temp.set_secret('rec_reports_app_url', 'https://rec.example.com');
select pg_temp.set_secret('rec_reports_cron_secret', repeat('s', 40));

select matches(private.install_job_schedule(), '^scheduled 15 jobs: ', 'the installer schedules fifteen jobs (with billing, schedule imports, readings and the rink link)');
select is((select count(*)::int from cron.job), 15, 'and leaves exactly fifteen');
select is((select schedule from cron.job where jobname = 'rec-reports-retention'), '23 7 * * *',
  'rec-reports-retention runs nightly at 07:23 UTC');
select is((select schedule from cron.job where jobname = 'rec-reports-records'), '30 10 * * *',
  'rec-reports-records runs daily at 10:30 UTC');
select is((select schedule from cron.job where jobname = 'rec-reports-report-emails'), '5 11 * * *',
  'rec-reports-report-emails runs daily at 11:05 UTC');
select is((select array_agg(jobname order by jobname) from cron.job
           where (jobname = 'rec-reports-retention' and command like '%/api/cron/retention%')
              or (jobname = 'rec-reports-records' and command like '%/api/cron/records%')
              or (jobname = 'rec-reports-report-emails' and command like '%/api/cron/report-emails%')),
  array['rec-reports-records', 'rec-reports-report-emails', 'rec-reports-retention']::text[],
  'each new job calls its own /api/cron route');
select ok((select bool_and(command like '%vault.decrypted_secrets%' and command not like '%' || repeat('s', 40) || '%') from cron.job),
  'every job reads the secret from Vault at run time; none holds it');
select is((select count(*)::int from cron.job
           where jobname in ('rec-reports-drain-outbox', 'rec-reports-deliver-notifications', 'rec-reports-task-overdue',
                             'rec-reports-uncovered-shifts', 'rec-reports-checklists', 'rec-reports-coverage',
                             'rec-reports-maintenance', 'rec-reports-time-clock')), 8,
  'the eight earlier jobs are all still there');
select ok(not has_function_privilege('service_role', 'private.install_job_schedule()', 'execute')
          and not has_function_privilege('authenticated', 'private.install_job_schedule()', 'execute'),
  'no API role can run the installer');

select * from finish();
rollback;
