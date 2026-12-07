-- Phase 4a (20261208000100): forms. form_templates and form_template_versions: reads by level and location, the form RPCs,
-- field and answer validation, one draft per form, published versions immutable, audit redaction, new module defaults.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(104);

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


-- ===========================================================================
-- 1. Tables: RLS on, reads only, module defaults
-- ===========================================================================
create temp table ft (t text);
insert into ft values ('form_templates'), ('form_template_versions');
grant all on ft to public;
select ok(c.relrowsecurity, ft.t || ': row level security is on') from ft join pg_class c on c.oid = ('public.' || ft.t)::regclass order by ft.t;
select is((select string_agg(r.rolname, ',' order by r.rolname) from pg_roles r where r.rolname in ('anon', 'authenticated', 'service_role')
            and has_table_privilege(r.rolname, 'public.' || ft.t, 'insert,update,delete,truncate,references,trigger')), null,
  ft.t || ': no API role has any write privilege') from ft order by ft.t;
select is((select string_agg(r.rolname, ',' order by r.rolname) from pg_roles r where r.rolname in ('anon', 'authenticated', 'service_role')
            and has_table_privilege(r.rolname, 'public.' || ft.t, 'select')), 'authenticated',
  ft.t || ': readable by authenticated (through RLS) only, never by anon or service_role (20261208000200 L5)') from ft order by ft.t;
select is((select string_agg(r.key || '=' || d.level, ',' order by r.key) from public.role_default_permissions d join public.roles r on r.id = d.role_id
           where r.organization_id is null and r.key in ('staff', 'manager', 'admin') and d.module_key = 'forms'),
  'admin=admin,manager=view,staff=none', 'forms defaults: staff none, manager view, admin admin (the plan)');
select is((select string_agg(r.key || '=' || d.level, ',' order by r.key) from public.role_default_permissions d join public.roles r on r.id = d.role_id
           where r.organization_id is null and r.key in ('staff', 'manager', 'admin') and d.module_key = 'checklists'),
  'admin=admin,manager=admin,staff=edit', 'checklists defaults: staff edit, manager admin, admin admin (the plan)');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd($$insert into public.form_templates (organization_id, kind, name) values (pg_temp.id('org_a'), 'checklist', 'x')$$),
  '42501 permission denied for table form_templates', 'an org admin cannot insert a form directly');
select is(pg_temp.fd($$update public.form_template_versions set status = 'published'$$),
  '42501 permission denied for table form_template_versions', 'nor publish a version directly');
select pg_temp.act_as('service_role');
select is(pg_temp.fd($$delete from public.form_templates$$), '42501 permission denied for table form_templates', 'nor can the server key delete forms');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 2. save_form_template: who, where, input
-- ===========================================================================
select pg_temp.act_as('anon');
select is(pg_temp.fd($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Pool open')$$),
  '42501 permission denied for function save_form_template', 'anon cannot call save_form_template');
select pg_temp.act_as('service_role');
select is(pg_temp.fd($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Pool open')$$),
  '42501 not signed in', 'the server key without a user is refused');
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.fd($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Pool open')$$),
  '42501 not allowed', 'staff (forms none) cannot create a form');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Pool open')$$),
  '42501 not allowed', 'a manager (forms view) cannot create a form');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd($$select public.save_form_template(pg_temp.id('org_a'), null, 'checklist', 'Pool open')$$),
  '42501 not allowed', 'a location admin cannot create an organization-wide form');
select is(pg_temp.fd($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'checklist', 'Pool open')$$),
  '42501 not allowed', 'nor a form at another location');
select pg_temp.act_as('u_orgadmin_b');
select is(pg_temp.fd($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Pool open')$$),
  '42501 not allowed', 'another organization''s admin cannot');
select pg_temp.act_as('u_orgadmin_a', 'aal1');
select is(pg_temp.fd($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'Pool open')$$),
  '42501 not allowed', 'an org admin at aal1 cannot');
select pg_temp.act_as('u_locadmin_a1');
insert into ids values ('f1', pg_temp.f($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', ' Pool open ')$$)::uuid);
select isnt(pg_temp.gid('f1'), null, 'twin: the location admin of A1 creates a checklist form at A1');
select pg_temp.act_as('u_orgadmin_a');
insert into ids values ('forg', pg_temp.f($$select public.save_form_template(pg_temp.id('org_a'), null, 'checklist', 'Building close')$$)::uuid);
insert into ids values ('finc', pg_temp.f($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incident', 'Pool open')$$)::uuid);
select ok(pg_temp.gid('forg') is not null and pg_temp.gid('finc') is not null, 'twin: the org admin creates an org-wide form, and an incident form with the same name (other kind)');
select is(pg_temp.fd($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', 'POOL OPEN')$$),
  '22023 a form with that name already exists', 'one active name per scope and kind (case-insensitive)');
select is(pg_temp.fd($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklist', '  ')$$),
  '22023 a name needs 1 to 100 characters', 'a blank name is refused');
select is(pg_temp.fd($$select public.save_form_template(pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'survey', 'Survey')$$),
  '22023 invalid kind', 'an unknown kind is refused');
select is(pg_temp.fd(format('select public.save_form_template(%L, %L, null, %L, %L)', pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'Pool opening', pg_temp.gid('f1'))), 'ok',
  'rename (kind null = keep)');
select is(pg_temp.fd(format('select public.save_form_template(%L, %L, null, %L, %L)', pg_temp.id('org_a'), pg_temp.id('loc_a2'), 'Pool opening', pg_temp.gid('f1'))),
  '22023 the location of a form cannot change', 'the location of a form cannot change');
select is(pg_temp.fd(format('select public.save_form_template(%L, %L, %L, %L, %L)', pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'incident', 'Pool opening', pg_temp.gid('f1'))),
  '22023 the kind of a form cannot change', 'the kind of a form cannot change');
select is(pg_temp.fd(format('select public.save_form_template(%L, %L, null, %L, %L)', pg_temp.id('org_b'), pg_temp.id('loc_a1'), 'Pool opening', pg_temp.gid('f1'))),
  '42501 not allowed', 'a form id with another organization id is refused');
select pg_temp.act_as('postgres');
select results_eq(format('select name, kind, location_id, created_by_person_id from public.form_templates where id = %L', pg_temp.gid('f1')),
  $$values ('Pool opening'::text, 'checklist'::text, pg_temp.id('loc_a1'), pg_temp.id('p_locadmin_a1'))$$, 'the form row: trimmed new name, kind, location, creator');

-- ===========================================================================
-- 3. Drafts: field validation, one draft, publish, immutability
-- ===========================================================================
create temp table bad (n int, fields text, detail text);
grant all on bad to public;
insert into bad values
  (1,  '{"key":"a"}', 'fields must be a list'),
  (2,  (select jsonb_agg(jsonb_build_object('key', 'k' || i, 'label', 'L', 'type', 'text'))::text from generate_series(1, 201) i), 'a form has 1 to 200 fields'),
  (3,  '[1]', 'field 1: not an object'),
  (4,  '[{"key":"Bad","label":"L","type":"text"}]', 'field 1: invalid key'),
  (5,  '[{"key":"a","label":"L","type":"text"},{"key":"a","label":"L","type":"text"}]', 'field 2: duplicate key'),
  (6,  '[{"key":"a","label":" ","type":"text"}]', 'field 1: a label needs 1 to 200 characters'),
  (7,  '[{"key":"a","label":"L","type":"signature"}]', 'field 1: unknown type'),
  (8,  '[{"key":"a","label":"L","type":"text","colour":"red"}]', 'field 1: unknown property'),
  (9,  '[{"key":"a","label":"L","type":"text","required":"yes"}]', 'field 1: required must be true or false'),
  (10, '[{"key":"a","label":"L","type":"choice"}]', 'field 1: a choice needs 1 to 50 options'),
  (11, '[{"key":"a","label":"L","type":"choice","options":["x","x"]}]', 'field 1: options must differ'),
  (12, '[{"key":"a","label":"L","type":"text","options":["x"]}]', 'field 1: options are only for choice fields'),
  (13, '[{"key":"a","label":"L","type":"number","min":5,"max":1}]', 'field 1: min is above max'),
  (14, '[{"key":"a","label":"L","type":"text","max":5}]', 'field 1: min and max are only for number fields'),
  (15, '[{"key":"a","label":"L","type":"yes_no","fail_creates_task":true}]', 'field 1: fail_creates_task is only for pass_fail fields (true or false)'),
  (16, '[{"key":"a","label":"L","type":"text","help":"' || repeat('h', 501) || '"}]', 'field 1: help is at most 500 characters');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd(format('select public.save_form_draft(%L, %L)', pg_temp.gid('f1'), b.fields)), '22023 invalid form fields [' || b.detail || ']',
  'save_form_draft refuses bad fields: ' || b.detail) from bad b order by b.n;
insert into ids values ('d1', pg_temp.f(format('select public.save_form_draft(%L, %L)', pg_temp.gid('f1'), '[]'))::uuid);
select isnt(pg_temp.gid('d1'), null, 'an empty draft can be saved');
select is(pg_temp.f(format('select public.publish_form_draft(%L)', pg_temp.gid('f1'))), '22023 a form needs at least one field', 'an empty draft cannot be published');
select is(pg_temp.f(format('select public.save_form_draft(%L, %L)', pg_temp.gid('f1'),
  '[{"key":"deck_clear","label":"Deck clear","type":"pass_fail","fail_creates_task":true,"required":true,"help":"Look under the benches"},{"key":"chlorine","label":"Chlorine","type":"number","min":0,"max":10}]'))::uuid,
  pg_temp.gid('d1'), 'saving fields updates the same draft (one draft per form)');
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.fd(format('select public.save_form_draft(%L, %L)', pg_temp.gid('f1'), '[]')), '42501 not allowed', 'a manager (forms view) cannot edit the draft');
select is(pg_temp.fd(format('select public.publish_form_draft(%L)', pg_temp.gid('f1'))), '42501 not allowed', 'nor publish it');
select is(pg_temp.fd(format('select public.archive_form_template(%L)', pg_temp.gid('f1'))), '42501 not allowed', 'nor archive it');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd(format('select public.save_form_draft(%L, %L)', pg_temp.gid('forg'), '[]')), '42501 not allowed', 'a location admin cannot edit an organization-wide form');
select is(pg_temp.f(format('select public.publish_form_draft(%L)', pg_temp.gid('f1')))::uuid, pg_temp.gid('d1'), 'publish returns the version it published');
select is(pg_temp.f(format('select public.publish_form_draft(%L)', pg_temp.gid('f1'))), '22023 there is no draft to publish', 'publishing again: nothing to publish');
insert into ids values ('d2', pg_temp.f(format('select public.save_form_draft(%L, %L)', pg_temp.gid('f1'), '[{"key":"deck_clear","label":"Deck clear (v2)","type":"pass_fail"}]'))::uuid);
select isnt(pg_temp.gid('d2'), pg_temp.gid('d1'), 'saving after a publish starts a new draft');
select pg_temp.act_as('postgres');
select results_eq(format('select version, status, published_by_person_id is not null, fields -> 0 ->> ''label'' from public.form_template_versions where template_id = %L order by version', pg_temp.gid('f1')),
  $$values (1, 'published'::text, true, 'Deck clear'::text), (2, 'draft', false, 'Deck clear (v2)')$$, 'version 1 published (unchanged), version 2 is the draft');
select is(pg_temp.f(format('update public.form_template_versions set fields = %L where id = %L', '[{"key":"x","label":"X","type":"text"}]', pg_temp.gid('d1'))),
  '23514 a published form cannot be changed', 'a published version cannot be changed, even by the owner');
select is(pg_temp.f(format('update public.form_template_versions set status = ''draft'', published_at = null, published_by_person_id = null where id = %L', pg_temp.gid('d1'))),
  '23514 a published form cannot be changed', 'nor un-published');
select is(pg_temp.f(format('update public.form_template_versions set version = 9 where id = %L', pg_temp.gid('d2'))),
  '23514 form_template_versions.version cannot be changed', 'a draft''s version number never changes');
select is(pg_temp.f(format('insert into public.form_template_versions (organization_id, template_id, version) values (%L, %L, 3)', pg_temp.id('org_a'), pg_temp.gid('f1'))),
  '23505 duplicate key value violates unique constraint "form_template_versions_one_draft_key"', 'a second draft of one form is refused (owner included)');
select is(pg_temp.f(format('insert into public.form_template_versions (organization_id, template_id, version, status, published_at) values (%L, %L, 3, ''published'', now())', pg_temp.id('org_a'), pg_temp.gid('f1'))),
  '23514 new row for relation "form_template_versions" violates check constraint "form_template_versions_fields_valid"', 'a published version without valid fields is refused (CHECK)');
select is(pg_temp.f(format('update public.form_templates set kind = ''incident'' where id = %L', pg_temp.gid('f1'))),
  '23514 form_templates.kind cannot be changed', 'the kind of a form never changes (owner included)');

-- archive and restore
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd(format('select public.archive_form_template(%L)', pg_temp.gid('f1'))), 'ok', 'the location admin archives the form');
select is(pg_temp.fd(format('select public.save_form_draft(%L, %L)', pg_temp.gid('f1'), '[]')), '22023 this form is archived', 'an archived form takes no draft');
select is(pg_temp.fd(format('select public.publish_form_draft(%L)', pg_temp.gid('f1'))), '22023 this form is archived', 'and cannot be published');
select is(pg_temp.fd(format('select public.archive_form_template(%L, false)', pg_temp.gid('f1'))), 'ok', 'restore');
select is(pg_temp.fd(format('select public.publish_form_draft(%L)', pg_temp.gid('f1'))), 'ok', 'after a restore the draft can be published (version 2)');
select pg_temp.act_as('postgres');

-- ===========================================================================
-- 4. Reads by level and location
-- ===========================================================================
-- f1: checklist at A1 (v1, v2 published; add a v3 draft); forg: org-wide checklist (one draft); finc: incident form at A1 (published).
select pg_temp.act_as('u_locadmin_a1');
select pg_temp.f(format('select public.save_form_draft(%L, %L)', pg_temp.gid('f1'), '[]'));
select pg_temp.act_as('u_orgadmin_a');
select pg_temp.f(format('select public.save_form_draft(%L, %L)', pg_temp.gid('forg'), '[{"key":"lights","label":"Lights off","type":"yes_no"}]'));
select pg_temp.f(format('select public.save_form_draft(%L, %L)', pg_temp.gid('finc'), '[{"key":"what","label":"What happened","type":"long_text","required":true}]'));
select pg_temp.f(format('select public.publish_form_draft(%L)', pg_temp.gid('finc')));
select pg_temp.act_as('postgres');
select pg_temp.mkform('b', 'org_b', 'loc_b1', 'checklist', '[{"key":"a","label":"A","type":"text"}]');

create temp table rf (who text, aal text, expect text, note text);
-- expect: templates of A / versions of A / templates of B / versions of B
insert into rf values
  ('u_orgadmin_a',  'aal2', '3/5/0/0', 'org admin A: every form and version of A (drafts too)'),
  ('u_locadmin_a1', 'aal2', '3/5/0/0', 'location admin A1: A1 forms and the org-wide one (forms admin)'),
  ('u_manager_a1',  'aal2', '3/5/0/0', 'manager A1 (forms view): reads all, drafts included'),
  ('u_staff_a1',    'aal2', '3/3/0/0', 'staff A1 (forms none, checklists edit, incidents edit): the checklist forms and the incident form, published versions only (incident forms: 20261209000100)'),
  ('u_staff_a2',    'aal2', '1/0/0/0', 'staff A2: only the org-wide checklist (its only version is a draft)'),
  ('u_orgadmin_b',  'aal2', '0/0/1/1', 'org admin B: only B'),
  ('u_platform',    'aal2', '3/5/1/1', 'platform admin: both'),
  ('u_orgadmin_a',  'aal1', '0/0/0/0', 'org admin A at aal1: nothing'),
  ('u_noaccount',   'aal2', '0/0/0/0', 'no account: nothing'),
  ('anon',          'aal2', '-1/-1/-1/-1', 'anon: no privilege');
grant all on rf to public;
create temp table rf_got (who text, aal text, got text);
grant all on rf_got to public;
create function pg_temp.rf_now() returns text language sql as $$
  select pg_temp.cnt('form_templates', format('organization_id = %L', pg_temp.id('org_a'))) || '/' ||
         pg_temp.cnt('form_template_versions', format('organization_id = %L', pg_temp.id('org_a'))) || '/' ||
         pg_temp.cnt('form_templates', format('organization_id = %L', pg_temp.id('org_b'))) || '/' ||
         pg_temp.cnt('form_template_versions', format('organization_id = %L', pg_temp.id('org_b'))) $$;
grant execute on function pg_temp.rf_now() to public;
do $$
declare r record;
begin
  for r in select * from rf loop
    perform pg_temp.act_as(r.who, r.aal);
    insert into rf_got values (r.who, r.aal, pg_temp.rf_now());
  end loop;
  perform pg_temp.act_as('postgres');
end $$;
select is((select g.got from rf_got g where g.who = r.who and g.aal = r.aal), r.expect, 'form reads: ' || r.note) from rf r;
-- module switches apply: checklists off at A1 hides the A1 checklist form from staff A1; forms off hides it from the manager
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'checklists', false);
select pg_temp.act_as('u_staff_a1');
select is(pg_temp.rf_now(), '1/1/0/0', 'checklists off at A1: staff A1 reads no checklist form (A1''s is hidden; the org-wide one has only a draft), only the published incident form (incidents edit)');
select pg_temp.act_as('postgres');
insert into public.location_modules (organization_id, location_id, module_key, enabled) values (pg_temp.id('org_a'), pg_temp.id('loc_a1'), 'forms', false);
select pg_temp.act_as('u_manager_a1');
select is(pg_temp.rf_now(), '1/1/0/0', 'forms and checklists off at A1: the manager reads no checklist form of A1, only the published incident form (incidents admin)');
select pg_temp.act_as('postgres');
delete from public.location_modules;

-- ===========================================================================
-- 5. Answer validation (private.validate_form_answers / form_answers_problem)
-- ===========================================================================
create temp table fx as select '[
  {"key":"t","label":"T","type":"text","required":true},
  {"key":"n","label":"N","type":"number","min":0,"max":10},
  {"key":"y","label":"Y","type":"yes_no"},
  {"key":"p","label":"P","type":"pass_fail"},
  {"key":"c","label":"C","type":"choice","options":["red","blue"]},
  {"key":"m","label":"M","type":"multi_choice","options":["a","b","c"]},
  {"key":"d","label":"D","type":"date"},
  {"key":"h","label":"H","type":"time"},
  {"key":"l","label":"L","type":"long_text"}]'::jsonb as f;
create temp table ans (n int, a text, expect text);
insert into ans values
  (1,  '{"t":"ok","n":3.5,"y":true,"p":"fail","c":"red","m":["a","c"],"d":"2026-02-28","h":"23:59","l":"long"}', null),
  (2,  '{"t":"ok"}', null),
  (3,  '{"t":"ok","n":null,"m":[],"c":""}', null),
  (4,  '{}', 't: an answer is required'),
  (5,  '{"t":"   "}', 't: an answer is required'),
  (6,  '{"t":"ok","zz":1}', 'unknown field'),
  (7,  '{"t":"' || repeat('x', 4001) || '"}', 't: text of at most 4000 characters'),
  (8,  '{"t":"ok","n":"3"}', 'n: a number'),
  (9,  '{"t":"ok","n":11}', 'n: out of range'),
  (10, '{"t":"ok","y":"yes"}', 'y: yes or no'),
  (11, '{"t":"ok","p":"maybe"}', 'p: pass or fail'),
  (12, '{"t":"ok","c":"green"}', 'c: one of the options'),
  (13, '{"t":"ok","m":["a","a"]}', 'm: distinct options from the list'),
  (14, '{"t":"ok","m":["z"]}', 'm: distinct options from the list'),
  (15, '{"t":"ok","d":"2026-13-01"}', 'd: a date (YYYY-MM-DD)'),
  (16, '{"t":"ok","h":"24:00"}', 'h: a time (HH:MM)'),
  (17, '[]', 'answers must be an object');
select is(private.form_answers_problem((select f from fx), a.a::jsonb), a.expect, 'answers case ' || a.n || ': ' || coalesce(a.expect, 'valid')) from ans a order by a.n;
select is(private.validate_form_answers((select f from fx), '{"t":"ok"}'), true, 'validate_form_answers is the boolean form of it');
select is((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'private' and p.proname in ('validate_form_fields', 'validate_form_answers', 'form_fields_problem', 'form_answers_problem')
             and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('service_role', p.oid, 'execute'))), 0::bigint,
  'the validators are callable by no API role (they back a CHECK and the definer RPCs)');

-- ===========================================================================
-- 6. Audit redaction, write limit
-- ===========================================================================
select is((select count(*) from public.audit_log where table_name = 'form_templates' and (new_row ->> 'name') <> '[redacted]'), 0::bigint,
  'audit rows of form_templates never carry the name');
select cmp_ok((select count(*) from public.audit_log where table_name = 'form_templates' and new_row ->> 'name' = '[redacted]'), '>', 0::bigint, 'twin: they exist, redacted');
select is((select count(*) from public.audit_log where table_name = 'form_template_versions' and ((new_row ->> 'fields') <> '[redacted]' or (old_row ->> 'fields') <> '[redacted]')), 0::bigint,
  'audit rows of form_template_versions never carry the fields (labels, help, options)');
select cmp_ok((select count(*) from public.audit_log where table_name = 'form_template_versions' and actor_person_id = pg_temp.id('p_locadmin_a1')), '>', 0::bigint,
  'twin: the draft changes are audited with the actor');
select pg_temp.fill('form_edit', 'u_orgadmin_a');
select pg_temp.act_as('u_orgadmin_a');
select is(pg_temp.fd(format('select public.save_form_draft(%L, %L)', pg_temp.gid('forg'), '[]')), 'PT429 slow down', 'past the form_edit limit: PT429');
select pg_temp.act_as('postgres');
select pg_temp.fill('form_publish', 'u_locadmin_a1');
select pg_temp.act_as('u_locadmin_a1');
select is(pg_temp.fd(format('select public.publish_form_draft(%L)', pg_temp.gid('f1'))), 'PT429 slow down', 'past the form_publish limit: PT429');
select pg_temp.act_as('postgres');

select * from finish();
rollback;
