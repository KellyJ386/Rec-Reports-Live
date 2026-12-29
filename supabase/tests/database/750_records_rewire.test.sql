-- Records lane rewire (20261224900100_records_rewire): the three shared functions restated as the union of every lane
-- (private.write_limits(), public.admin_attention(uuid), private.install_job_schedule()), and the retention purge next to
-- billing, schedule imports and timesheets (a booking with a billing row waits, an old imported booking is purged like a
-- native one, a punch inside an open or confirmed timesheet waits).
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(29);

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
create function pg_temp.f(p_sql text) returns text language plpgsql as $$
declare r text;
begin
  execute p_sql into r;
  return coalesce(r, 'null');
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.f(text) to public;
-- Owner's-rights counts of what the purge left (the API roles cannot read these).
create function pg_temp.n(p_sql text) returns bigint language plpgsql security definer set search_path = '' as $$
declare r bigint;
begin
  execute p_sql into r;
  return r;
end $$;
grant execute on function pg_temp.n(text) to public;

-- ===========================================================================
-- 1. Write limits: every lane's rows
-- ===========================================================================
select is((select count(*)::int from private.write_limits()), 76, 'write_limits has the 62 rows of every lane, the six of Phase 8 and 11, the six of Phase 15 (20261227000400) and the two of the RinkReports add-on (20261228000100)');
select is((select count(distinct action)::int from private.write_limits()), 76, 'no action is listed twice');
select is((select array_agg(action || ' ' || max_hits || '/' || window_seconds order by action collate "C") from private.write_limits()
           where action in ('time_clock_settings', 'timesheet_review', 'time_clock_pin', 'time_clock_kiosk_admin',
                            'document_edit', 'document_upload', 'billing_config', 'invoice_edit', 'invoice_issue',
                            'payment_record', 'schedule_import_admin')),
  array['billing_config 120/600', 'document_edit 60/600', 'document_upload 30/600', 'invoice_edit 300/600', 'invoice_issue 60/600',
        'payment_record 60/600', 'schedule_import_admin 120/600', 'time_clock_kiosk_admin 30/3600', 'time_clock_pin 10/3600',
        'time_clock_settings 30/600', 'timesheet_review 600/600'],
  'it keeps the slice 5e, slice 7c, billing and lane 10 rows together');
select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.f(format($q$select public.create_document(%L, %L, (select c.id from public.document_categories c where c.organization_id = %L and c.key = 'policy'), 'Rewire doc', null, 'everyone', null, gen_random_uuid())$q$,
                                pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('org_a'))),
               '^[0-9a-f-]{36}$', 'a records write works again (create_document uses document_edit)');
select matches(pg_temp.f(format($q$select public.save_customer(%L, 'Rewire customer')$q$, pg_temp.id('org_a'))),
               '^[0-9a-f-]{36}$', 'a billing write works again (save_customer uses billing_config)');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 2. Admin home: every lane's columns, in the order the lanes were added
-- ===========================================================================
select is((select array_agg(n order by o) from pg_proc p,
           unnest(p.proargnames, p.proargmodes::text[]) with ordinality as a (n, m, o)
           where p.oid = 'public.admin_attention(uuid)'::regprocedure and a.m = 't'),
  array['overdue_tasks', 'uncovered_shifts_48h', 'missed_checklists_today', 'open_checklists_now', 'incidents_waiting',
        'accidents_waiting', 'pending_time_off', 'pending_swaps_and_claims', 'handoffs_unread_by_me', 'over_capacity_today',
        'coverage_gaps_48h', 'open_urgent_requests', 'overdue_work_orders', 'no_shows_today', 'open_punches_over_16h',
        'audit_destruction_pending', 'qualifications_expiring_30d', 'documents_expiring_30d',
        'overdue_invoices', 'unpriced_bookings', 'import_sources_failing',
        'out_of_range_readings_today', 'missed_readings_today', 'lost_items_past_hold', 'checkouts_overdue']::text[],
  'admin_attention returns 23 counts: the 15 earlier ones, then records, billing and lane 10, then readings (20261225000300)');
select is((select prosecdef from pg_proc where oid = 'public.admin_attention(uuid)'::regprocedure), true,
  'admin_attention is still SECURITY DEFINER');
select ok(has_function_privilege('authenticated', 'public.admin_attention(uuid)', 'execute')
          and not has_function_privilege('anon', 'public.admin_attention(uuid)', 'execute'),
  'same grants: authenticated may call it, anon may not');
create function pg_temp.lanes(p_loc text) returns text language plpgsql as $$
declare r text;
begin
  select row(a.audit_destruction_pending, a.qualifications_expiring_30d, a.documents_expiring_30d,
             a.overdue_invoices, a.unpriced_bookings, a.import_sources_failing)::text into r
  from public.admin_attention(pg_temp.id(p_loc)) a;
  return r;
exception when others then return 'ERR ' || sqlstate;
end $$;
grant execute on function pg_temp.lanes(text) to public;
-- At A1: one failing import source, and one confirmed booking with a charge and no price.
insert into public.schedule_import_sources (id, organization_id, location_id, name, provider, last_status, last_error, consecutive_failures)
values (pg_temp.id('rw_src_fail'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Rewire failing feed', 'file', 'failed', 'The file could not be read.', 1);
insert into public.customers (id, organization_id, name) values (pg_temp.id('rw_cust'), pg_temp.id('org_a'), 'Rewire club');
insert into public.bookings (id, organization_id, location_id, space_id, title, kind, start_at, end_at, created_by_person_id, client_submission_id)
values (pg_temp.id('rw_bk_unpriced'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), 'Rewire unpriced', 'rental',
        '2031-02-03 18:00+00', '2031-02-03 19:00+00', pg_temp.id('p_orgadmin_a'), gen_random_uuid());
insert into public.booking_charges (organization_id, location_id, booking_id, customer_id)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rw_bk_unpriced'), pg_temp.id('rw_cust'));
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.lanes('loc_a1'), '(0,0,0,0,1,1)',
  'org admin A at A1 sees every lane''s counts: records (0, 0, 0), billing (0 past due, 1 unpriced), imports (1 failing)');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.lanes('loc_a1'), '(,,,,,)', 'staff A1 sees none of them (null, not zero)');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.lanes('loc_b1'), '(0,0,0,0,0,0)', 'org admin B at B1: zero everywhere (nothing of org A)');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 3. Job schedule: every lane's jobs (stand-ins for pg_cron, pg_net and Vault, as in 300)
-- ===========================================================================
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
select matches(private.install_job_schedule(), '^scheduled 15 jobs: ', 'the installer schedules fifteen jobs (readings since 20261225000300, rink link since 20261228000100)');
select is((select array_agg(jobname || ' ' || schedule order by jobname collate "C") from cron.job),
  array['rec-reports-billing 10 7 * * *', 'rec-reports-checklists 4-59/15 * * * *', 'rec-reports-coverage 9-59/15 * * * *',
        'rec-reports-deliver-notifications 1-59/5 * * * *', 'rec-reports-drain-outbox */5 * * * *', 'rec-reports-maintenance 11 * * * *',
        'rec-reports-readings 3-59/15 * * * *', 'rec-reports-records 30 10 * * *', 'rec-reports-report-emails 5 11 * * *', 'rec-reports-retention 23 7 * * *',
        'rec-reports-rink-link 3-59/5 * * * *', 'rec-reports-schedule-imports 37 * * * *', 'rec-reports-task-overdue 2-59/15 * * * *', 'rec-reports-time-clock 13-59/15 * * * *',
        'rec-reports-uncovered-shifts 7-59/15 * * * *'],
  'every lane''s job, each on its own schedule (records, billing and imports included)');
select is((select count(*)::int from cron.job
           where strpos(command, '/api/cron/' || substr(jobname, length('rec-reports-') + 1) || '''') > 0), 15,
  'each job calls the /api/cron route of its own name');
select ok(not has_function_privilege('service_role', 'private.install_job_schedule()', 'execute')
          and not has_function_privilege('authenticated', 'private.install_job_schedule()', 'execute'),
  'no API role can run the installer');

-- ===========================================================================
-- 4. Retention next to billing, imports and timesheets
-- ===========================================================================
select is((select array_agg(record_type order by record_type collate "C") from private.retention_registry
           where record_type in ('bookings', 'time_punches') and blocked_sql <> 'false'),
  array['bookings', 'time_punches'], 'bookings and time punches now wait for what points to them');

-- Old rows (March 2020 at A1), written with triggers off so their times stick.
set session_replication_role = replica;
insert into public.schedule_import_sources (id, organization_id, location_id, name, provider)
values (pg_temp.id('rw_src'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Rewire league feed', 'file');
insert into public.bookings (id, organization_id, location_id, space_id, title, kind, start_at, end_at, status,
                             created_by_person_id, client_submission_id, created_at, updated_at)
select pg_temp.id('rw_bk_' || v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Old ' || v.k, 'rental',
       timestamptz '2020-03-02 14:00+00' + v.d * interval '1 day', timestamptz '2020-03-02 15:00+00' + v.d * interval '1 day', 'confirmed',
       pg_temp.id('p_staff_a1'), gen_random_uuid(), '2020-03-01 12:00+00', '2020-03-01 12:00+00'
from (values ('plain', 1), ('charge', 2), ('line', 3), ('void_line', 4)) v (k, d);
insert into public.bookings (id, organization_id, location_id, space_id, title, kind, start_at, end_at, status, source,
                             import_source_id, import_uid, import_occurrence_start, created_at, updated_at)
select pg_temp.id('rw_bk_' || v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('space_a1'), 'Old ' || v.k, 'game',
       timestamptz '2020-03-02 14:00+00' + v.d * interval '1 day', timestamptz '2020-03-02 15:00+00' + v.d * interval '1 day', 'confirmed',
       'imported', pg_temp.id('rw_src'), 'uid-' || v.k, timestamptz '2020-03-02 14:00+00' + v.d * interval '1 day',
       '2020-03-01 12:00+00', '2020-03-01 12:00+00'
from (values ('imported', 5), ('imported_charge', 6)) v (k, d);
insert into public.booking_charges (organization_id, location_id, booking_id, customer_id)
select pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id(k), pg_temp.id('rw_cust')
from unnest(array['rw_bk_charge', 'rw_bk_imported_charge']) k;
insert into public.invoices (id, organization_id, location_id, customer_id, created_at, updated_at)
values (pg_temp.id('rw_inv'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rw_cust'), '2020-03-10 12:00+00', '2020-03-10 12:00+00');
insert into public.invoice_lines (organization_id, location_id, invoice_id, line_type, booking_id, description, quantity_milli,
                                  unit_cents, amount_cents, live)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rw_inv'), 'booking', pg_temp.id('rw_bk_line'), 'Old line', 1000, 0,
        private.line_amount_cents(1000, 0), true),
       (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('rw_inv'), 'booking', pg_temp.id('rw_bk_void_line'), 'Old void line', 1000, 0,
        private.line_amount_cents(1000, 0), false);
-- Staff A1's punches: one inside an open timesheet, one inside a confirmed one, one inside an approved one, one with none.
insert into public.time_punches (id, organization_id, location_id, person_id, clock_in_at, clock_out_at, break_minutes, source,
                                 client_submission_id, created_at, updated_at)
select pg_temp.id('rw_tp_' || v.k), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), v.t, v.t + interval '4 hours', 0, 'app',
       gen_random_uuid(), v.t, v.t
from (values ('open', timestamptz '2020-03-04 14:00+00'), ('confirmed', timestamptz '2020-03-11 14:00+00'),
             ('approved', timestamptz '2020-03-18 14:00+00'), ('none', timestamptz '2020-03-25 14:00+00')) v (k, t);
insert into public.timesheets (organization_id, location_id, person_id, period_start, period_end, status, confirmed_at)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), '2020-03-01', '2020-03-07', 'open', null),
       (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), '2020-03-08', '2020-03-14', 'confirmed', '2020-03-15 12:00+00');
insert into public.timesheets (organization_id, location_id, person_id, period_start, period_end, status, confirmed_at, approved_at,
                               approved_by_person_id, worked_minutes, break_minutes, regular_minutes, overtime_minutes, punch_count)
values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('p_staff_a1'), '2020-03-15', '2020-03-21', 'approved', '2020-03-22 12:00+00',
        '2020-03-23 12:00+00', pg_temp.id('p_orgadmin_a'), 240, 0, 240, 0, 1);
set session_replication_role = origin;

select pg_temp.act_as('u_orgadmin_a');
select matches(pg_temp.f(format('select public.set_retention_setting(%L, null, %L, %s, true)', pg_temp.id('org_a'), v.t, v.d)),
               '^[0-9a-f-]{36}$', 'org admin A sets ' || v.t || ' to ' || v.d || ' days with auto purge')
from (values ('bookings', 365), ('time_punches', 1095)) v (t, d);
select pg_temp.act_as('service_role');
create temp table rw_runs (k text primary key, failed integer);
grant all on rw_runs to public;
insert into rw_runs select 'first', r.failed from public.worker_run_retention(100000, 50) r;
select pg_temp.act_as('postgres');
select is((select failed from rw_runs where k = 'first'), 0, 'the nightly run fails no batch');

select is((select array_agg(substr(b.title, 5) order by b.title collate "C") from public.bookings b
           where b.id in (select pg_temp.id('rw_bk_' || k) from unnest(array['plain', 'charge', 'line', 'void_line', 'imported', 'imported_charge']) k)),
  array['charge', 'imported_charge', 'line', 'void_line'],
  'bookings: the plain one and the old imported one are purged; every booking with a charge or an invoice line (live or void) waits');
select is(pg_temp.n(format($q$select count(*) from public.booking_charges where booking_id in (%L, %L)$q$,
                           pg_temp.id('rw_bk_charge'), pg_temp.id('rw_bk_imported_charge'))), 2::bigint,
  'no charge was deleted with a booking');
select is(pg_temp.n(format($q$select count(*) from public.invoice_lines where invoice_id = %L$q$, pg_temp.id('rw_inv'))), 2::bigint,
  'no invoice line was touched');
select is(pg_temp.n(format($q$select count(*) from private.retention_archives where organization_id = %L and record_type = 'bookings'$q$,
                           pg_temp.id('org_a'))), 1::bigint,
  'the purged bookings were archived first (one archive for the month)');
select is((select array_agg(k order by k collate "C") from unnest(array['open', 'confirmed', 'approved', 'none']) k
           join public.time_punches p on p.id = pg_temp.id('rw_tp_' || k)),
  array['confirmed', 'open'],
  'time punches: those inside an open or confirmed timesheet wait; inside an approved one or none at all, they are purged');
select is(pg_temp.n(format($q$select count(*) from public.timesheets where organization_id = %L and period_start between '2020-03-01' and '2020-03-31'$q$,
                           pg_temp.id('org_a'))), 3::bigint,
  'the timesheets themselves are untouched');
select is(pg_temp.n(format($q$select count(*) from private.retention_archive_state where organization_id = %L
                            and record_type in ('bookings', 'time_punches') and last_error_code is not null$q$, pg_temp.id('org_a'))), 0::bigint,
  'no failure is recorded for bookings or time punches');

-- Once the confirmed timesheet is approved, its punch goes on the next run; the billed bookings still wait.
set session_replication_role = replica;
update public.timesheets set status = 'approved', approved_at = '2020-03-16 12:00+00', approved_by_person_id = pg_temp.id('p_orgadmin_a'),
       worked_minutes = 240, break_minutes = 0, regular_minutes = 240, overtime_minutes = 0, punch_count = 1
where organization_id = pg_temp.id('org_a') and period_start = '2020-03-08';
set session_replication_role = origin;
select pg_temp.act_as('service_role');
insert into rw_runs select 'second', r.failed from public.worker_run_retention(100000, 50) r;
select pg_temp.act_as('postgres');
select is((select failed from rw_runs where k = 'second'), 0, 'the second run fails no batch either');
select is((select array_agg(k order by k collate "C") from unnest(array['open', 'confirmed', 'approved', 'none']) k
           join public.time_punches p on p.id = pg_temp.id('rw_tp_' || k)),
  array['open'], 'after approval the confirmed timesheet''s punch is purged; the open one still waits');
select is((select count(*)::int from public.bookings b
           where b.id in (select pg_temp.id('rw_bk_' || k) from unnest(array['charge', 'line', 'void_line', 'imported_charge']) k)), 4,
  'the billed bookings still wait');

select * from finish();
rollback;
