-- Phase 4a (20261208000100): checklists. Assignments, the run generator and the missed sweep, submit_checklist_run
-- (scheduled and on the spot, idempotent retries, events), reads and refusals, immutability, audit redaction.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(134);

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

-- BEGIN P4A SETUP: byte-identical in every Phase 4a file (310-340). Helpers and owner-made forms.
-- f: the value of a scalar statement as text ('null' for NULL), or 'SQLSTATE message' when it fails.
create function pg_temp.f(p_sql text) returns text language plpgsql as $$
declare r text;
begin
  execute p_sql into r;
  return coalesce(r, 'null');
exception when others then return sqlstate || ' ' || sqlerrm;
end $$;
grant execute on function pg_temp.f(text) to public;
-- fd: 'ok', or the SQLSTATE, message and DETAIL of a failing statement
create function pg_temp.fd(p_sql text) returns text language plpgsql as $$
declare v_detail text;
begin
  execute p_sql;
  return 'ok';
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail;
  return sqlstate || ' ' || sqlerrm || coalesce(' [' || nullif(v_detail, '') || ']', '');
end $$;
grant execute on function pg_temp.fd(text) to public;
create temp table ids (k text primary key, v uuid);
grant all on ids to public;
create function pg_temp.gid(p_k text) returns uuid language sql stable as $$ select v from ids where k = p_k $$;
grant execute on function pg_temp.gid(text) to public;
-- Use up a person's write limit for an action in the current window (owner only; the next call is refused).
create function pg_temp.fill(p_action text, p_user text) returns bigint language sql as $$
  select count(public.consume_rate_limit('write.' || p_action, pg_temp.id(p_user)::text, w.max_hits, w.window_seconds))
  from private.write_limits() w cross join generate_series(1, w.max_hits) where w.action = p_action $$;
-- A published form made with the owner's rights: template id('ft_<key>'), version 1 id('fv_<key>').
create function pg_temp.mkform(p_key text, p_org text, p_loc text, p_kind text, p_fields jsonb) returns void language sql as $$
  insert into public.form_templates (id, organization_id, location_id, kind, name)
  values (pg_temp.id('ft_' || p_key), pg_temp.id(p_org), case when p_loc is not null then pg_temp.id(p_loc) end, p_kind, 'Form ' || p_key);
  insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at)
  values (pg_temp.id('fv_' || p_key), pg_temp.id(p_org), pg_temp.id('ft_' || p_key), 1, p_fields, 'published', now());
$$;
-- END P4A SETUP


-- Forms used below (owner-made, published version 1):
--   ck     checklist at A1: deck_clear (pass_fail, fail_creates_task, required), gate_locked (pass_fail), chlorine (number 0-10, required), notes
--   ckorg  org-wide checklist of org A;  inc: incident form at A1;  ckb: checklist of org B at B1
--   many   checklist at A1 with 25 pass_fail fields, all fail_creates_task
--   ckdraft checklist at A1 with only a draft
select pg_temp.mkform('ck', 'org_a', 'loc_a1', 'checklist', '[
  {"key":"deck_clear","label":"Deck clear","type":"pass_fail","fail_creates_task":true,"required":true},
  {"key":"gate_locked","label":"Gate locked","type":"pass_fail"},
  {"key":"chlorine","label":"Chlorine ppm","type":"number","min":0,"max":10,"required":true},
  {"key":"notes","label":"Notes","type":"long_text"}]');
select pg_temp.mkform('ckorg', 'org_a', null, 'checklist', '[{"key":"lights","label":"Lights off","type":"pass_fail","fail_creates_task":true}]');
select pg_temp.mkform('inc', 'org_a', 'loc_a1', 'incident', '[{"key":"what","label":"What","type":"text"}]');
select pg_temp.mkform('ckb', 'org_b', 'loc_b1', 'checklist', '[{"key":"x","label":"X","type":"pass_fail"}]');
select pg_temp.mkform('many', 'org_a', 'loc_a1', 'checklist',
  (select jsonb_agg(jsonb_build_object('key', 'item_' || i, 'label', 'Item ' || i, 'type', 'pass_fail', 'fail_creates_task', true) order by i) from generate_series(1, 25) i));
insert into public.form_templates (id, organization_id, location_id, kind, name) values (pg_temp.id('ft_ckdraft'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Draft only');
insert into public.form_template_versions (organization_id, template_id, version) values (pg_temp.id('org_a'), pg_temp.id('ft_ckdraft'), 1);

-- ===========================================================================
-- 1. Tables: RLS on, reads only
-- ===========================================================================
create temp table ct (t text);
insert into ct values ('checklist_assignments'), ('checklist_runs');
grant all on ct to public;
select ok(c.relrowsecurity, ct.t || ': row level security is on') from ct join pg_class c on c.oid = ('public.' || ct.t)::regclass order by ct.t;
select is((select string_agg(r.rolname, ',' order by r.rolname) from pg_roles r where r.rolname in ('anon', 'authenticated', 'service_role')
            and has_table_privilege(r.rolname, 'public.' || ct.t, 'insert,update,delete,truncate,references,trigger')), null,
  ct.t || ': no API role has any write privilege') from ct order by ct.t;
select is((select string_agg(r.rolname, ',' order by r.rolname) from pg_roles r where r.rolname in ('anon', 'authenticated', 'service_role')
            and has_table_privilege(r.rolname, 'public.' || ct.t, 'select')), 'authenticated',
  ct.t || ': readable by authenticated (through RLS) only, never by anon or service_role (20261208000200 L5)') from ct order by ct.t;
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd($$update public.checklist_runs set status = 'completed'$$), '42501 permission denied for table checklist_runs', 'a manager cannot complete a run directly');
select pg_temp.act_as('service_role');
select is(pg_temp.fd($$delete from public.checklist_assignments$$), '42501 permission denied for table checklist_assignments', 'the server key cannot delete assignments');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 2. save_checklist_assignment / archive_checklist_assignment
-- ===========================================================================
create temp table sa (n int, who text, aal text, args text, expect text, note text);
grant all on sa to public;
insert into sa values
  (1,  'anon',         'aal2', 'org_a,loc_a1,ft_ck', '42501 permission denied for function save_checklist_assignment', 'anon'),
  (2,  'service_role', 'aal2', 'org_a,loc_a1,ft_ck', '42501 not signed in', 'the server key without a user'),
  (3,  'u_staff_a1',   'aal2', 'org_a,loc_a1,ft_ck', '42501 not allowed', 'staff (checklists edit)'),
  (4,  'u_manager_a1', 'aal2', 'org_a,loc_a2,ft_ckorg', '42501 not allowed', 'a manager at another location'),
  (5,  'u_orgadmin_b', 'aal2', 'org_a,loc_a1,ft_ck', '42501 not allowed', 'another organization''s admin'),
  (6,  'u_orgadmin_a', 'aal1', 'org_a,loc_a1,ft_ck', '42501 not allowed', 'an org admin at aal1'),
  (7,  'u_manager_a1', 'aal2', 'org_a,loc_a1,ft_ckb', '22023 unknown checklist at this location', 'a form of another organization'),
  (8,  'u_manager_a1', 'aal2', 'org_a,loc_a1,ft_inc', '22023 unknown checklist at this location', 'an incident form'),
  (9,  'u_manager_a1', 'aal2', 'org_a,loc_a1,ft_ckdraft', '22023 publish the checklist first', 'a checklist with only a draft'),
  (10, 'u_orgadmin_a', 'aal2', 'org_a,loc_a2,ft_ck', '22023 unknown checklist at this location', 'an A1 form at A2');
create temp table sa_got (n int, got text);
grant all on sa_got to public;
do $$
declare r record; a text[];
begin
  for r in select * from sa order by n loop
    a := string_to_array(r.args, ',');
    perform pg_temp.act_as(r.who, r.aal);
    insert into sa_got values (r.n, pg_temp.fd(format('select public.save_checklist_assignment(%L, %L, %L, ''{1,2,3,4,5,6,7}'', ''09:00'', 60)',
                                                       pg_temp.id(a[1]), pg_temp.id(a[2]), pg_temp.id(a[3]))));
  end loop;
  perform pg_temp.act_as('postgres');
end $$;
select is((select got from sa_got g where g.n = sa.n), sa.expect, 'save_checklist_assignment refused: ' || sa.note) from sa order by n;

select pg_temp.act_as('u_manager_a1');
create function pg_temp.save_a(p_days text, p_time text, p_window int, p_space text default null, p_title text default null, p_id uuid default null) returns text language sql as $$
  select pg_temp.fd(format('select public.save_checklist_assignment(%L, %L, %L, %L, %L, %s, %L, %L, %L)', pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck'),
    p_days, p_time, p_window, case when p_space is not null then pg_temp.id(p_space) end, case when p_title is not null then pg_temp.id(p_title) end, p_id)) $$;
grant execute on function pg_temp.save_a(text, text, int, text, text, uuid) to public;
select is(pg_temp.save_a('{0,1}', '09:00', 60), '22023 invalid days', 'day 0 is refused (ISO 1-7)');
select is(pg_temp.save_a('{}', '09:00', 60), '22023 invalid days', 'no day is refused');
select is(pg_temp.save_a('{1}', '09:00', 10), '22023 the window is 15 minutes to 24 hours', 'a window under 15 minutes is refused');
select is(pg_temp.save_a('{1}', '09:00', 1441), '22023 the window is 15 minutes to 24 hours', 'a window over a day is refused');
select is(pg_temp.save_a('{1}', null, 60), '22023 a checklist needs a due time', 'a due time is required');
select is(pg_temp.save_a('{1}', '09:00', 60, 'space_a2'), '22023 unknown space at this location', 'a space of another location is refused');
select is(pg_temp.save_a('{1}', '09:00', 60, null, 'jt_b'), '22023 unknown job title', 'a job title of another organization is refused');
insert into ids values ('ca', pg_temp.f(format('select public.save_checklist_assignment(%L, %L, %L, ''{7,1,2,3,4,5,6,1}'', ''09:00'', 60, %L, %L)',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck'), pg_temp.id('space_a1'), pg_temp.id('jt_a')))::uuid);
select isnt(pg_temp.gid('ca'), null, 'twin: the manager of A1 makes a daily 09:00 assignment at A1 (with a space and a job title)');
insert into ids values ('ca_org', pg_temp.f(format('select public.save_checklist_assignment(%L, %L, %L, ''{1,2,3,4,5,6,7}'', ''21:00'', 30)',
  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ckorg')))::uuid);
select isnt(pg_temp.gid('ca_org'), null, 'an organization-wide checklist can be assigned at A1');
select is(pg_temp.fd(format('select public.save_checklist_assignment(%L, %L, %L, ''{1}'', ''09:00'', 60, null, null, %L)', pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('ft_ckorg'), pg_temp.gid('ca'))),
  '22023 the location of an assignment cannot change', 'the manager of A1 cannot move an A1 assignment to A2');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select public.save_checklist_assignment(%L, %L, %L, ''{1}'', ''09:00'', 60, null, null, %L)', pg_temp.id('org_b'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck'), pg_temp.gid('ca'))),
  '42501 not allowed', 'an assignment id with another organization id is refused');
select pg_temp.act_as('postgres');
select results_eq(format('select days_of_week, due_time, window_minutes, space_id, job_title_id, created_by_person_id from public.checklist_assignments where id = %L', pg_temp.gid('ca')),
  $$values ('{1,2,3,4,5,6,7}'::smallint[], time '09:00', 60, pg_temp.id('space_a1'), pg_temp.id('jt_a'), pg_temp.id('p_manager_a1'))$$, 'the assignment row: days sorted and distinct, time, window, space, title, creator');
select is(pg_temp.f(format('update public.checklist_assignments set location_id = %L where id = %L', pg_temp.id('loc_a2'), pg_temp.gid('ca'))),
  '23514 checklist_assignments.location_id cannot be changed', 'the location is immutable for the owner too');
select is(pg_temp.f(format('update public.checklist_assignments set days_of_week = ''{1,1}'' where id = %L', pg_temp.gid('ca'))),
  '23514 new row for relation "checklist_assignments" violates check constraint "checklist_assignments_days_of_week_check"', 'repeated days are refused by a CHECK');

-- ===========================================================================
-- 3. The generator and the missed sweep (service_role)
-- ===========================================================================
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd('select public.generate_checklist_runs(24)'), '42501 permission denied for function generate_checklist_runs', 'a signed-in user cannot run the generator');
select is(pg_temp.fd('select public.mark_missed_checklist_runs()'), '42501 permission denied for function mark_missed_checklist_runs', 'nor the missed sweep');
select pg_temp.act_as_service('u_orgadmin_a');
select is(pg_temp.fd('select public.generate_checklist_runs(24)'), '42501 not allowed', 'service_role carrying a user JWT is refused by the generator');
select is(pg_temp.fd('select public.mark_missed_checklist_runs()'), '42501 not allowed', 'and by the sweep');
select pg_temp.act_as('service_role');
select is(pg_temp.fd('select public.generate_checklist_runs(0)'), '22023 invalid horizon', 'a horizon under 1 hour is refused');
select is(pg_temp.fd('select public.generate_checklist_runs(169)'), '22023 invalid horizon', 'a horizon over a week is refused');
-- expected: for each assignment, local dates whose local due time falls in (now, now + 48h] (read as the owner: service_role has no table reads)
select pg_temp.act_as('postgres');
create temp table expect_runs as
select a.id as assignment_id, count(*) as n
from public.checklist_assignments a
cross join generate_series(current_date - 2, current_date + 4, interval '1 day') d
where a.archived_at is null and ((d::date + a.due_time) at time zone 'America/New_York') > now()
  and ((d::date + a.due_time) at time zone 'America/New_York') <= now() + interval '48 hours'
group by a.id;
grant all on expect_runs to public;
select pg_temp.act_as('service_role');
select is(public.generate_checklist_runs(48), (select sum(n)::int from expect_runs), 'the generator makes one run per assignment per local due time in the next 48 hours');
select is(public.generate_checklist_runs(48), 0, 'run again: nothing new (idempotent)');
select pg_temp.act_as('postgres');
select is((select count(*) from public.checklist_runs where assignment_id = pg_temp.gid('ca')), (select n from expect_runs where assignment_id = pg_temp.gid('ca')),
  'the daily assignment has exactly its runs');
select is((select bool_and((due_at at time zone 'America/New_York')::time = '09:00' and opens_at = due_at - interval '60 minutes' and status = 'open'
                           and template_version_id = pg_temp.id('fv_ck') and space_id = pg_temp.id('space_a1') and location_id = pg_temp.id('loc_a1'))
           from public.checklist_runs where assignment_id = pg_temp.gid('ca')), true,
  'each run: due at 09:00 local (A1 time zone), opens 60 minutes before, open, on the published version, with the space');
-- nothing for an archived assignment, an archived form, or a location where checklists is off
insert into public.checklist_assignments (id, organization_id, location_id, template_id, days_of_week, due_time, window_minutes, archived_at)
values (pg_temp.id('ca_arch'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_ck'), '{1,2,3,4,5,6,7}', '10:00', 60, now());
insert into public.form_templates (id, organization_id, location_id, kind, name, archived_at) values (pg_temp.id('ft_old'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Old', now());
insert into public.form_template_versions (organization_id, template_id, version, fields, status, published_at)
values (pg_temp.id('org_a'), pg_temp.id('ft_old'), 1, '[{"key":"a","label":"A","type":"text"}]', 'published', now());
insert into public.checklist_assignments (id, organization_id, location_id, template_id, days_of_week, due_time, window_minutes)
values (pg_temp.id('ca_old'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.id('ft_old'), '{1,2,3,4,5,6,7}', '11:00', 60),
       (pg_temp.id('ca_a2'), pg_temp.id('org_a'), pg_temp.id('loc_a2'), pg_temp.id('ft_ckorg'), '{1,2,3,4,5,6,7}', '12:00', 60);
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'checklists', false);
select pg_temp.act_as('service_role');
select is(public.generate_checklist_runs(48), 0, 'no runs for an archived assignment, an archived form, or a location with checklists off');
select pg_temp.act_as('postgres');
delete from public.location_modules;
select pg_temp.act_as('service_role');
select cmp_ok(public.generate_checklist_runs(48), '>', 0, 'twin: with checklists back on at A2, its assignment gets runs');
select pg_temp.act_as('postgres');

-- runs at fixed times relative to now (owner-made): cur = open now, fut = opens later, late = due 61 minutes ago (past the 60-minute late window)
insert into public.checklist_runs (id, organization_id, location_id, assignment_id, template_version_id, space_id, due_at, opens_at) values
  (pg_temp.id('cur'),  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('ca'), pg_temp.id('fv_ck'), pg_temp.id('space_a1'), now() + interval '30 minutes', now() - interval '30 minutes'),
  (pg_temp.id('cur2'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('ca'), pg_temp.id('fv_ck'), null, now() + interval '31 minutes', now() - interval '29 minutes'),
  (pg_temp.id('fut'),  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('ca'), pg_temp.id('fv_ck'), null, now() + interval '5 hours 1 minute', now() + interval '4 hours 1 minute'),
  (pg_temp.id('late'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('ca'), pg_temp.id('fv_ck'), null, now() - interval '61 minutes', now() - interval '121 minutes'),
  (pg_temp.id('old'),  pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('ca'), pg_temp.id('fv_ck'), null, now() - interval '1 day', now() - interval '25 hours');
select is(pg_temp.f($$insert into public.checklist_runs (organization_id, location_id, template_version_id) values (pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('fv_ckb'))$$) like '23514%', true,
  'an ad hoc run must be completed when it is written (CHECK)');
insert into public.checklist_runs (id, organization_id, location_id, template_version_id, status, answers, completed_by_person_id, completed_at) values
  (pg_temp.id('crb'), pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('fv_ckb'), 'completed', '{"x":"pass"}', pg_temp.id('p_staff_b1'), now());
-- the sweep: late and old become missed, nothing else
select pg_temp.act_as('service_role');
select is(public.mark_missed_checklist_runs(), 2, 'the sweep marks the two runs whose due time plus 60 minutes has passed as missed');
select is(public.mark_missed_checklist_runs(), 0, 'run again: nothing (idempotent)');
select pg_temp.act_as('postgres');
select is((select string_agg(status || ':' || (missed_at is not null), ',' order by due_at) from public.checklist_runs where id in (pg_temp.id('old'), pg_temp.id('late'), pg_temp.id('cur'), pg_temp.id('fut'))),
  'missed:true,missed:true,open:false,open:false', 'old and late are missed (with a time); cur and fut stay open');
select is((select count(*) from public.outbox_events where type like 'checklist.%'), 0::bigint, 'the generator and the sweep emit no event');

-- ===========================================================================
-- 4. submit_checklist_run: a scheduled run
-- ===========================================================================
create temp table sr (n int, who text, aal text, expect text, note text);
grant all on sr to public;
insert into sr values
  (1,  'anon',         'aal2', '42501 permission denied for function submit_checklist_run', 'anon'),
  (2,  'service_role', 'aal2', '42501 not signed in', 'the server key without a user'),
  (3,  'u_staff_a2',   'aal2', '42501 not allowed', 'staff at another location'),
  (4,  'u_orgadmin_b', 'aal2', '42501 not allowed', 'another organization''s admin'),
  (5,  'u_orgadmin_a', 'aal1', '42501 not allowed', 'an org admin at aal1'),
  (6,  'u_noaccount',  'aal2', '42501 not allowed', 'a user with no account'),
  (7,  'u_disabled_a', 'aal2', '42501 not allowed', 'a disabled account'),
  (8,  'u_platform',   'aal2', '42501 not allowed', 'a platform admin (no person in the organization to sign it)');
create temp table sr_got (n int, got text);
grant all on sr_got to public;
do $$
declare r record;
begin
  for r in select * from sr order by n loop
    perform pg_temp.act_as(r.who, r.aal);
    insert into sr_got values (r.n, pg_temp.fd(format('select public.submit_checklist_run(%L, %L)', '{"deck_clear":"pass","chlorine":2}', pg_temp.id('cur'))));
  end loop;
  perform pg_temp.act_as('postgres');
end $$;
select is((select got from sr_got g where g.n = sr.n), sr.expect, 'submit_checklist_run refused: ' || sr.note) from sr order by n;
select is((select status from public.checklist_runs where id = pg_temp.id('cur')), 'open', 'the run is still open after the refusals');

select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L)', '{}')), '22023 choose a scheduled checklist or a checklist form', 'neither a run nor a form');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, %L, %L, %L)', '{}', pg_temp.id('cur'), pg_temp.id('ft_ck'), pg_temp.id('loc_a1'))),
  '22023 choose a scheduled checklist or a checklist form', 'both a run and a form');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, %L)', '{"deck_clear":"pass"}', pg_temp.id('cur'))),
  '22023 some answers are not valid [chlorine: an answer is required]', 'a required answer is missing');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, %L)', '{"deck_clear":"pass","chlorine":11}', pg_temp.id('cur'))),
  '22023 some answers are not valid [chlorine: out of range]', 'a number out of range');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, %L)', '{"deck_clear":"pass","chlorine":2,"secret":"x"}', pg_temp.id('cur'))),
  '22023 some answers are not valid [unknown field]', 'an unknown field');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, %L)', '{"deck_clear":"pass","chlorine":2}', pg_temp.id('fut'))),
  '22023 this checklist is not open yet', 'before its window opens');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, %L)', '{"deck_clear":"pass","chlorine":2}', pg_temp.id('late'))),
  '22023 this checklist was missed', 'a missed run');
select pg_temp.act_as('postgres');
insert into public.checklist_runs (id, organization_id, location_id, assignment_id, template_version_id, due_at, opens_at)
values (pg_temp.id('cur3'), pg_temp.id('org_a'), pg_temp.id('loc_a1'), pg_temp.gid('ca'), pg_temp.id('fv_ck'), now() - interval '60 minutes 1 second', now() - interval '2 hours');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, %L)', '{"deck_clear":"pass","chlorine":2}', pg_temp.id('cur3'))),
  '22023 this checklist is closed', 'past its due time plus the 60-minute late window (not yet swept)');
-- the real submission
insert into ids values ('cs1', gen_random_uuid());
select is(pg_temp.f(format('select public.submit_checklist_run(%L, %L, null, null, null, %L)',
  '{"deck_clear":"fail","gate_locked":"fail","chlorine":3,"notes":"SLIPPERY-SECRET"}', pg_temp.id('cur'), pg_temp.gid('cs1')))::uuid, pg_temp.id('cur'),
  'twin: staff A1 fills in the open run (returns its id)');
select pg_temp.act_as('postgres');
select results_eq($$select status, completed_by_person_id, completed_at = now(), failed_keys, answers ->> 'notes' from public.checklist_runs where id = pg_temp.id('cur')$$,
  $$values ('completed'::text, pg_temp.id('p_staff_a1'), true, '{deck_clear,gate_locked}'::text[], 'SLIPPERY-SECRET'::text)$$,
  'the run: completed by staff A1 now, both failed pass_fail keys recorded in form order, answers kept');
select is((select count(*) from public.outbox_events where type = 'checklist.completed' and entity_id = pg_temp.id('cur')), 1::bigint, 'exactly one checklist.completed');
select is((select count(*) from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.id('cur')), 1::bigint,
  'exactly one checklist.item_failed: deck_clear (gate_locked failed too but is not marked fail_creates_task)');
select is((select payload from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.id('cur')),
  jsonb_build_object('run_id', pg_temp.id('cur'), 'template_id', pg_temp.id('ft_ck'), 'location_id', pg_temp.id('loc_a1'), 'space_id', pg_temp.id('space_a1'),
                     'item_key', 'deck_clear', 'anchor_at', now()),
  'item_failed payload: run_id, template_id, location_id, space_id, item_key, anchor_at (= completed time); nothing else');
select is((select payload from public.outbox_events where type = 'checklist.completed' and entity_id = pg_temp.id('cur')),
  jsonb_build_object('run_id', pg_temp.id('cur'), 'template_id', pg_temp.id('ft_ck'), 'template_version_id', pg_temp.id('fv_ck'), 'assignment_id', pg_temp.gid('ca'),
                     'location_id', pg_temp.id('loc_a1'), 'space_id', pg_temp.id('space_a1'), 'due_at', now() + interval '30 minutes', 'anchor_at', now(),
                     'failed_count', 2, 'completed_by_person_id', pg_temp.id('p_staff_a1')),
  'completed payload: ids, times and the failed count only');
select is((select count(*) from public.outbox_events where type like 'checklist.%' and (payload::text like '%SLIPPERY%' or payload::text like '%Deck clear%')), 0::bigint,
  'no answer or label in any checklist event');
select is((select string_agg(distinct organization_id::text || '/' || location_id::text, ',') from public.outbox_events where type like 'checklist.%'),
  pg_temp.id('org_a')::text || '/' || pg_temp.id('loc_a1')::text, 'the events are in the run''s organization and location');
-- retries
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.f(format('select public.submit_checklist_run(%L, %L, null, null, null, %L)', '{"deck_clear":"pass","chlorine":1}', pg_temp.id('cur'), pg_temp.gid('cs1')))::uuid,
  pg_temp.id('cur'), 'an offline retry with the same submission id returns the same run (even with other answers)');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, %L, null, null, null, %L)', '{"deck_clear":"pass","chlorine":1}', pg_temp.id('cur2'), pg_temp.gid('cs1'))),
  '22023 that submission id was already used', 'the same submission id for another run is refused');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, %L)', '{"deck_clear":"pass","chlorine":1}', pg_temp.id('cur'))),
  '22023 this checklist is already done', 'submitting a done run again (no submission id) is refused');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, %L, null, null, null, %L)', '{"deck_clear":"pass","chlorine":1}', pg_temp.id('cur'), pg_temp.gid('cs1'))),
  '22023 this checklist is already done', 'another person''s submission id is not theirs to replay');
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events where type like 'checklist.%' and entity_id = pg_temp.id('cur')), 2::bigint, 'still exactly two events for the run after the retries');
select is((select answers ->> 'chlorine' from public.checklist_runs where id = pg_temp.id('cur')), '3', 'and the first answers are kept');
select is(pg_temp.f($$update public.checklist_runs set answers = '{}' where id = pg_temp.id('cur')$$), '23514 a submitted or missed checklist cannot be changed', 'a done run is frozen, owner included');
select is(pg_temp.f($$update public.checklist_runs set status = 'open', missed_at = null where id = pg_temp.id('late')$$), '23514 a submitted or missed checklist cannot be changed', 'and so is a missed run');
select is(pg_temp.f($$update public.checklist_runs set due_at = now() where id = pg_temp.id('cur2')$$), '23514 checklist_runs.due_at cannot be changed', 'the due time of a run never changes');
-- a manager (checklists admin) can fill one in too
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.f(format('select public.submit_checklist_run(%L, %L)', '{"deck_clear":"pass","chlorine":0}', pg_temp.id('cur2')))::uuid, pg_temp.id('cur2'),
  'a manager fills in another open run; all pass');
select pg_temp.act_as('postgres');
select is((select count(*) from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.id('cur2')), 0::bigint, 'all pass: no item_failed event');
select is((select count(*) from public.outbox_events where type = 'checklist.completed' and entity_id = pg_temp.id('cur2')), 1::bigint, 'but one checklist.completed');

-- ===========================================================================
-- 5. submit_checklist_run: on the spot (ad hoc)
-- ===========================================================================
select pg_temp.act_as('u_staff_a1');
insert into ids values ('cs2', gen_random_uuid());
insert into ids values ('adhoc', pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, %L, %L)', '{"deck_clear":"fail","chlorine":4}',
  pg_temp.id('ft_ck'), pg_temp.id('loc_a1'), pg_temp.id('space_a1_lane'), pg_temp.gid('cs2')))::uuid);
select isnt(pg_temp.gid('adhoc'), null, 'staff A1 fills in the A1 checklist on the spot, for a space');
select is(pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, %L)', '{"deck_clear":"pass","chlorine":4}',
  pg_temp.id('ft_ck'), pg_temp.id('loc_a1'), pg_temp.gid('cs2')))::uuid, pg_temp.gid('adhoc'), 'retrying with the same submission id returns the same run');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L, null, %L)', '{"lights":"pass"}',
  pg_temp.id('ft_ckorg'), pg_temp.id('loc_a1'), pg_temp.gid('cs2'))), '22023 that submission id was already used', 'the same id for another form is refused');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L, %L, gen_random_uuid())', '{"deck_clear":"pass","chlorine":4}', pg_temp.id('ft_ck'), pg_temp.id('loc_a1'), pg_temp.id('space_a2'))),
  '22023 unknown space at this location', 'a space of another location is refused');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())', '{"what":"x"}', pg_temp.id('ft_inc'), pg_temp.id('loc_a1'))),
  '42501 not allowed', 'staff (forms none) cannot use an incident form as a checklist; the refusal does not say it exists');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())', '{"x":"pass"}', pg_temp.id('ft_ckb'), pg_temp.id('loc_a1'))),
  '42501 not allowed', 'a form of another organization');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())', '{}', pg_temp.id('ft_ckdraft'), pg_temp.id('loc_a1'))),
  '22023 this checklist is not published yet', 'a checklist with only a draft');
select pg_temp.act_as('u_staff_a2');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())', '{"deck_clear":"pass","chlorine":4}', pg_temp.id('ft_ck'), pg_temp.id('loc_a2'))),
  '42501 not allowed', 'an A1 form cannot be filled in at A2');
select isnt(pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())', '{"lights":"fail"}', pg_temp.id('ft_ckorg'), pg_temp.id('loc_a2'))), null,
  'twin: the org-wide checklist can be filled in at A2 by staff A2');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())', '{"what":"x"}', pg_temp.id('ft_inc'), pg_temp.id('loc_a1'))),
  '22023 that form is not a checklist', 'a manager (forms view) is told it is not a checklist');
select pg_temp.act_as('postgres');
select results_eq(format('select assignment_id, due_at, opens_at, status, template_version_id, space_id, failed_keys from public.checklist_runs where id = %L', pg_temp.gid('adhoc')),
  $$values (null::uuid, null::timestamptz, null::timestamptz, 'completed'::text, pg_temp.id('fv_ck'), pg_temp.id('space_a1_lane'), '{deck_clear}'::text[])$$,
  'the ad hoc run: no assignment or due time, completed on the published version, with its space and failed key');
select is((select count(*) from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.gid('adhoc')), 1::bigint, 'one item_failed for the ad hoc run (not repeated by the retry)');
select is((select payload ->> 'due_at' from public.outbox_events where type = 'checklist.completed' and entity_id = pg_temp.gid('adhoc')), null, 'its completed event has no due time');
-- the newest published version is used
update public.form_templates set archived_at = null where id = pg_temp.id('ft_ckorg');
insert into public.form_template_versions (id, organization_id, template_id, version, fields, status, published_at)
values (pg_temp.id('fv_ckorg2'), pg_temp.id('org_a'), pg_temp.id('ft_ckorg'), 2, '[{"key":"doors","label":"Doors","type":"yes_no","required":true}]', 'published', now());
select pg_temp.act_as('u_staff_a1');
insert into ids values ('adhoc2', pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())', '{"doors":true}', pg_temp.id('ft_ckorg'), pg_temp.id('loc_a1')))::uuid);
select pg_temp.act_as('postgres');
select is((select template_version_id from public.checklist_runs where id = pg_temp.gid('adhoc2')), pg_temp.id('fv_ckorg2'), 'on the spot uses the newest published version');
update public.form_templates set archived_at = now() where id = pg_temp.id('ft_ckorg');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())', '{"doors":true}', pg_temp.id('ft_ckorg'), pg_temp.id('loc_a1'))),
  '22023 this form is archived', 'an archived checklist cannot be filled in on the spot');
-- at most 20 item_failed events per run
insert into ids values ('many', pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())',
  (select jsonb_object_agg('item_' || i, 'fail') from generate_series(1, 25) i)::text, pg_temp.id('ft_many'), pg_temp.id('loc_a1')))::uuid);
select pg_temp.act_as('postgres');
select is((select cardinality(failed_keys) from public.checklist_runs where id = pg_temp.gid('many')), 25, '25 failed items are all recorded on the run');
select is((select count(*) from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.gid('many')), 20::bigint, 'but at most 20 item_failed events go out');
select is((select array_agg(payload ->> 'item_key' order by payload ->> 'item_key') from public.outbox_events where type = 'checklist.item_failed' and entity_id = pg_temp.gid('many')),
  (select array_agg('item_' || i order by 'item_' || i) from generate_series(1, 20) i), 'the first 20 in form order');

-- ===========================================================================
-- 6. Reads, module switch, assignment changes
-- ===========================================================================
create temp table rc (who text, aal text, expect text, note text);
insert into rc values
  ('u_staff_a1',    'aal2', 'y/y/0/0', 'staff A1: A1 assignments and runs'),
  ('u_staff_a2',    'aal2', 'y/y/0/0', 'staff A2: A2 rows only'),
  ('u_orgadmin_b',  'aal2', '0/0/1/1', 'org admin B: only B'),
  ('u_orgadmin_a',  'aal1', '0/0/0/0', 'org admin A at aal1: nothing'),
  ('u_noaccount',   'aal2', '0/0/0/0', 'no account: nothing'),
  ('anon',          'aal2', '-1/-1/-1/-1', 'anon: no privilege');
grant all on rc to public;
create temp table rc_got (who text, aal text, got text);
grant all on rc_got to public;
insert into public.checklist_assignments (organization_id, location_id, template_id, days_of_week, due_time, window_minutes)
values (pg_temp.id('org_b'), pg_temp.id('loc_b1'), pg_temp.id('ft_ckb'), '{1}', '09:00', 60);
create function pg_temp.rc_now(p_loc text) returns text language sql as $$
  select case when p_loc is null then '' else '' end ||
         case when pg_temp.cnt('checklist_assignments', format('organization_id = %L', pg_temp.id('org_a'))) < 0 then '-1'
              when pg_temp.cnt('checklist_assignments', format('organization_id = %L', pg_temp.id('org_a'))) = 0 then '0'
              when pg_temp.cnt('checklist_assignments', format('organization_id = %L and location_id <> %L', pg_temp.id('org_a'), pg_temp.id(p_loc))) = 0 then 'y' else 'n' end || '/' ||
         case when pg_temp.cnt('checklist_runs', format('organization_id = %L', pg_temp.id('org_a'))) < 0 then '-1'
              when pg_temp.cnt('checklist_runs', format('organization_id = %L', pg_temp.id('org_a'))) = 0 then '0'
              when pg_temp.cnt('checklist_runs', format('organization_id = %L and location_id <> %L', pg_temp.id('org_a'), pg_temp.id(p_loc))) = 0 then 'y' else 'n' end || '/' ||
         pg_temp.cnt('checklist_assignments', format('organization_id = %L', pg_temp.id('org_b'))) || '/' ||
         pg_temp.cnt('checklist_runs', format('organization_id = %L', pg_temp.id('org_b'))) $$;
grant execute on function pg_temp.rc_now(text) to public;
do $$
declare r record;
begin
  for r in select * from rc loop
    perform pg_temp.act_as(r.who, r.aal);
    insert into rc_got values (r.who, r.aal, pg_temp.rc_now(case r.who when 'u_staff_a2' then 'loc_a2' else 'loc_a1' end));
  end loop;
  perform pg_temp.act_as('postgres');
end $$;
select is((select g.got from rc_got g where g.who = r.who and g.aal = r.aal), r.expect, 'checklist reads (y = only rows of their location): ' || r.note) from rc r;
create temp table nrun as select count(*) as n from public.checklist_runs;
grant all on nrun to public;
select pg_temp.act_as('u_platform');
select is((select count(*) from public.checklist_runs), (select n from nrun), 'the platform admin reads every run of both organizations');
select pg_temp.act_as('u_orgadmin_a');
select is((select count(*) from public.checklist_runs), (select n from nrun) - 1, 'org admin A reads every run of A (all but the one of B)');
select pg_temp.act_as('postgres');
-- checklists off at A1: staff A1 sees no run and cannot submit; turning it on restores
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklists', false);
select pg_temp.act_as('u_staff_a1');
select is((select count(*) from public.checklist_runs), 0::bigint, 'checklists off at A1: staff A1 sees no run');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())', '{"deck_clear":"pass","chlorine":1}', pg_temp.id('ft_ck'), pg_temp.id('loc_a1'))),
  '42501 not allowed', 'and cannot fill one in');
select pg_temp.act_as('postgres');
delete from public.location_modules;
select pg_temp.act_as('u_staff_a1');
select cmp_ok((select count(*) from public.checklist_runs), '>', 0::bigint, 'twin: back on, the runs are visible again (nothing was deleted)');
-- changing the schedule removes runs that have not opened yet; open ones stay
select pg_temp.act_as('postgres');
create temp table before_change as
  select count(*) filter (where status = 'open' and opens_at > now()) as future_open, count(*) filter (where opens_at <= now() or status <> 'open') as kept
  from public.checklist_runs where assignment_id = pg_temp.gid('ca');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.save_a('{1,2,3,4,5,6,7}', '09:00', 60, 'space_a1', 'jt_a', pg_temp.gid('ca')), 'ok', 'saving the same assignment unchanged is fine');
select pg_temp.act_as('postgres');
select is((select count(*) from public.checklist_runs where assignment_id = pg_temp.gid('ca') and status = 'open' and opens_at > now()), (select future_open from before_change),
  'an unchanged save keeps every future run');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.save_a('{1,2,3,4,5,6,7}', '07:30', 60, 'space_a1', 'jt_a', pg_temp.gid('ca')), 'ok', 'the manager moves the due time to 07:30');
select pg_temp.act_as('postgres');
select is((select count(*) from public.checklist_runs where assignment_id = pg_temp.gid('ca') and status = 'open' and opens_at > now()), 0::bigint,
  'the runs that had not opened are removed');
select is((select count(*) from public.checklist_runs where assignment_id = pg_temp.gid('ca')), (select kept from before_change), 'runs already open, done or missed stay');
select pg_temp.act_as('service_role');
select cmp_ok(public.generate_checklist_runs(48), '>', 0, 'the generator makes the new runs');
select pg_temp.act_as('postgres');
select is((select bool_and((due_at at time zone 'America/New_York')::time = '07:30') from public.checklist_runs where assignment_id = pg_temp.gid('ca') and opens_at > now()),
  true, 'at the new local time');
-- What archiving must keep, counted just before it: the regenerated 07:30 runs include one that has
-- already opened when the suite runs between about 11:30 and 12:30 UTC, so the earlier snapshot
-- (before_change) is not the right baseline here.
create temp table before_archive as
  select count(*) filter (where opens_at <= now() or status <> 'open') as kept
  from public.checklist_runs where assignment_id = pg_temp.gid('ca');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(format('select public.archive_checklist_assignment(%L)', pg_temp.gid('ca'))), '42501 not allowed', 'staff cannot archive an assignment');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd(format('select public.archive_checklist_assignment(%L)', pg_temp.gid('ca'))), 'ok', 'the manager archives it');
select is(pg_temp.save_a('{1}', '07:30', 60, null, null, pg_temp.gid('ca')), '22023 this assignment is archived', 'an archived assignment cannot be changed');
select pg_temp.act_as('postgres');
select is((select count(*) from public.checklist_runs where assignment_id = pg_temp.gid('ca') and status = 'open' and opens_at > now()), 0::bigint,
  'archiving removed the runs that had not opened');
select is((select count(*) from public.checklist_runs where assignment_id = pg_temp.gid('ca')), (select kept from before_archive), 'and kept the rest');
select pg_temp.act_as('service_role');
select public.generate_checklist_runs(48);
select pg_temp.act_as('postgres');
select is((select count(*) from public.checklist_runs r where r.assignment_id = pg_temp.gid('ca') and r.opens_at > now()), 0::bigint,
  'the generator makes none for an archived assignment');

-- ===========================================================================
-- 7. Audit redaction, write limits
-- ===========================================================================
select pg_temp.act_as('postgres');
select is((select count(*) from public.audit_log where table_name = 'checklist_runs' and ((new_row ->> 'answers') <> '[redacted]' or (old_row ->> 'answers') <> '[redacted]')), 0::bigint,
  'audit rows of checklist_runs never carry the answers');
select is((select count(*) from public.audit_log where table_name = 'checklist_runs' and row_id = pg_temp.id('cur')::text and action = 'update'
           and new_row ->> 'answers' = '[redacted]' and actor_person_id = pg_temp.id('p_staff_a1')), 1::bigint, 'twin: the submission is audited, with the actor, answers redacted');
select is((select count(*) from public.audit_log where table_name = 'checklist_runs' and (new_row::text like '%SLIPPERY%' or old_row::text like '%SLIPPERY%')), 0::bigint,
  'no answer text anywhere in the audit log');
select pg_temp.fill('checklist_submit', 'u_staff_a1');
select pg_temp.fill('checklist_config', 'u_manager_a1');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd(format('select public.submit_checklist_run(%L, null, %L, %L, null, gen_random_uuid())', '{"deck_clear":"pass","chlorine":1}', pg_temp.id('ft_ck'), pg_temp.id('loc_a1'))),
  'PT429 slow down', 'past the checklist_submit limit: PT429');
select is(pg_temp.f(format('select public.submit_checklist_run(%L, null, %L, %L, null, %L)', '{"deck_clear":"pass","chlorine":4}',
  pg_temp.id('ft_ck'), pg_temp.id('loc_a1'), pg_temp.gid('cs2')))::uuid, pg_temp.gid('adhoc'), 'a retry of an earlier submission still answers (it writes nothing, so it is not limited)');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd(format('select public.archive_checklist_assignment(%L, false)', pg_temp.gid('ca'))), 'PT429 slow down', 'past the checklist_config limit: PT429');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
