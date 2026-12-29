-- Catalog guards (roadmap 1.6, "composite-key guard").
--
-- These read the system catalogs only, so they cover every table, foreign key
-- and function added by later migrations without being edited. A failure names
-- the offending objects. Allowlists below are deliberate and each carries its
-- reason; adding to one needs a reviewer to agree with that reason.
--
-- Notes for this directory (each *.test.sql runs on its own in one rolled-back
-- transaction, under `supabase test db` in CI and scripts/db/test-local.sh locally):
--   * pgTAP has no includes, so every file that needs data repeats the block between
--     "BEGIN SHARED FIXTURE" and "END SHARED FIXTURE". Edit one copy, then copy it to the rest.
--     Check they are in sync (prints one hash if they are):
--       for f in supabase/tests/database/*.test.sql; do
--         sed -n '/BEGIN SHARED FIXTURE/,/END SHARED FIXTURE/p' "$f"; done | grep -c . ;
--       for f in supabase/tests/database/*.test.sql; do sed -n '/BEGIN SHARED FIXTURE/,/END SHARED FIXTURE/p' "$f" | md5sum; done | sort | uniq -c
--     (files without a fixture, like this one, print the hash of empty input.)
--   * Test users are only ever inserted into auth.users (id, email). Identity is switched
--     with pg_temp.act_as('<user>') from the fixture, which sets role + request.jwt.claims.
begin;
-- Needed by `supabase test db` (a no-op if pgTAP is already there, as in scripts/db/test-local.sh).
create extension if not exists pgtap with schema extensions;
select plan(44);

-- Guarded objects: ordinary relations and functions in public/private that do
-- not belong to an extension.
create temp view gt as
  select c.oid, c.relname, c.relkind, n.nspname
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in ('public', 'private')
    and c.relkind in ('r', 'p', 'v', 'm', 'f')
    and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e');
create temp view gtp as select * from gt where nspname = 'public' and relkind in ('r', 'p');
create temp view gf as
  select p.oid, p.proname, p.prosecdef, p.proconfig, n.nspname, p.oid::regprocedure::text as sig
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'private')
    and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e');
create temp view gfk as
  select c.oid as conid, c.conname, c.conrelid, c.confrelid, c.conkey, c.confkey,
         cl.relname as child, pl.relname as parent,
         (select string_agg(a.attname, ',' order by k.i) from unnest(c.conkey) with ordinality k(attnum, i)
            join pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum) as child_cols
  from pg_constraint c
  join pg_class cl on cl.oid = c.conrelid and cl.relnamespace = 'public'::regnamespace
  join pg_class pl on pl.oid = c.confrelid and pl.relnamespace = 'public'::regnamespace
  where c.contype = 'f';
create function pg_temp.has_col(p_rel oid, p_col text) returns boolean language sql stable as $$
  select exists (select 1 from pg_attribute a where a.attrelid = p_rel and a.attname = p_col
                   and a.attnum > 0 and not a.attisdropped)
$$;
-- True when some column position pairs p_col on the child side with p_col on the parent side.
create function pg_temp.fk_pairs(p_conkey int2[], p_confkey int2[], p_child oid, p_parent oid, p_col text)
returns boolean language sql stable as $$
  select exists (
    select 1 from generate_subscripts(p_conkey, 1) i
    join pg_attribute a1 on a1.attrelid = p_child and a1.attnum = p_conkey[i]
    join pg_attribute a2 on a2.attrelid = p_parent and a2.attnum = p_confkey[i]
    where a1.attname = p_col and a2.attname = p_col)
$$;

-- ---------------------------------------------------------------------------
-- RLS
-- ---------------------------------------------------------------------------
select is((select coalesce(string_agg(t.relname, ', ' order by t.relname), '') from gtp t
           join pg_class c on c.oid = t.oid where not c.relrowsecurity),
  '', 'every table in public has row level security enabled');

select is((select coalesce(string_agg(t.relname, ', ' order by t.relname), '') from gtp t
           where not exists (select 1 from pg_policy p where p.polrelid = t.oid)
             and t.relname not in ('platform_admins', 'time_clock_pins')),
             -- platform_admins: service_role only, deliberately policy-less. time_clock_pins (20261221000300): kiosk PIN
             -- hashes, read only by the SECURITY DEFINER PIN and kiosk functions; no API role (service_role included) holds anything.
  '', 'every table in public has at least one policy, except the policy-less allowlist (platform_admins, time_clock_pins)');

select is((select coalesce(string_agg(t.relname, ', ' order by t.relname), '') from gtp t
           where t.relname in ('platform_admins', 'time_clock_pins')
             and (exists (select 1 from pg_policy p where p.polrelid = t.oid)
                  or has_any_column_privilege('authenticated', t.oid, 'select,insert,update,references')
                  or has_table_privilege('authenticated', t.oid, 'delete,truncate,trigger'))),
  '', 'policy-less tables (platform_admins, time_clock_pins) have no policies and no privileges for authenticated');

select is((select coalesce(string_agg(x, ', '), '') from unnest(array['platform_admins', 'time_clock_pins']) x
           where x not in (select relname from gtp)),
  '', 'the policy-less allowlist has no stale entries');

select is((select coalesce(string_agg(t.relname || '.' || p.polname, ', ' order by t.relname, p.polname), '')
           from gtp t join pg_policy p on p.polrelid = t.oid
           where 0::oid = any (p.polroles) or (select oid from pg_roles where rolname = 'anon') = any (p.polroles)),
  '', 'no policy applies to anon or PUBLIC');

select is((select coalesce(string_agg(t.relname, ', ' order by t.relname), '') from gtp t
           where has_table_privilege('authenticated', t.oid, 'update,truncate,references,trigger')),
  '', 'authenticated has no table-level UPDATE, TRUNCATE, REFERENCES or TRIGGER in public (UPDATE is granted per column)');

select is((select coalesce(string_agg(g.nspname || '.' || g.relname, ', ' order by g.relname), '') from gt g
           join pg_class c on c.oid = g.oid
           where g.relkind in ('v', 'm') and not coalesce('security_invoker=true' = any (c.reloptions), false)),
  '', 'every view in public/private is security_invoker (a definer view bypasses RLS)');

-- ---------------------------------------------------------------------------
-- organization_id on every table
-- ---------------------------------------------------------------------------
-- organizations: the tenant root (its id is the organization). modules: global
-- lookup. platform_admins: platform scope (super_admin tier).
select is((select coalesce(string_agg(t.relname, ', ' order by t.relname), '') from gtp t
           where not pg_temp.has_col(t.oid, 'organization_id')
             and t.relname not in ('organizations', 'modules', 'platform_admins')),
  '', 'every table in public has organization_id, except organizations, modules and platform_admins');

select is((select coalesce(string_agg(x, ', '), '') from unnest(array['organizations', 'modules', 'platform_admins']) x
           where x not in (select relname from gtp)
              or pg_temp.has_col((select oid from gtp where relname = x), 'organization_id')),
  '', 'the no-organization_id allowlist has no stale entries');

-- roles / role_default_permissions: null = system (global) row. audit_log: null = platform row.
select is((select coalesce(string_agg(t.relname, ', ' order by t.relname), '') from gtp t
           join pg_attribute a on a.attrelid = t.oid and a.attname = 'organization_id' and not a.attisdropped
           where (a.atttypid <> 'uuid'::regtype or not a.attnotnull)
             and t.relname not in ('roles', 'role_default_permissions', 'audit_log')),
  '', 'organization_id is uuid NOT NULL on every table, except roles, role_default_permissions and audit_log (null = system/platform row)');

-- audit_log has no foreign keys on purpose: its rows outlive the rows and organizations they describe.
select is((select coalesce(string_agg(t.relname, ', ' order by t.relname), '') from gtp t
           where pg_temp.has_col(t.oid, 'organization_id') and t.relname <> 'audit_log'
             and not exists (select 1 from gfk f where f.conrelid = t.oid and f.parent = 'organizations'
                             and f.child_cols = 'organization_id')),
  '', 'every tenant table has a foreign key organization_id -> organizations(id), except audit_log');

select is((select coalesce(string_agg(f.child || '(' || f.child_cols || ')', ', ' order by f.child), '') from gfk f
           where f.parent = 'organizations' and f.child_cols <> 'organization_id'),
  '', 'foreign keys to organizations come only from organization_id');

-- organization_id is immutable, for every role (private.tg_immutable_columns). audit_log
-- is covered by the append-only trigger instead.
select is((select coalesce(string_agg(t.relname, ', ' order by t.relname), '') from gtp t
           where pg_temp.has_col(t.oid, 'organization_id') and t.relname <> 'audit_log'
             -- role_default_permissions: organization_id is derived from the immutable role_id by a trigger.
             and t.relname <> 'role_default_permissions'
             and not exists (
               select 1 from pg_trigger g
               where g.tgrelid = t.oid and not g.tgisinternal
                 and g.tgfoid = 'private.tg_immutable_columns'::regproc
                 and (g.tgtype & 2) <> 0 and (g.tgtype & 16) <> 0   -- BEFORE ... UPDATE
                 and 'organization_id' = any (regexp_split_to_array(encode(g.tgargs, 'escape'), '\\000')))),
  '', 'every tenant table has an immutable-organization_id trigger (before update), except audit_log and role_default_permissions (derived from role_id)');

-- time_clock_pins (20261221000300) is not audited on purpose: a PIN hash and failure counters copied into audit_log would
-- still be a hash. Its functions write a 'pin_set' / 'pin_cleared' / 'pin_turned_off' row by hand, and it keeps the TRUNCATE guard.
select is((select coalesce(string_agg(t.relname, ', ' order by t.relname), '') from gtp t
           where t.relname not in ('audit_log', 'time_clock_pins')
             and not exists (select 1 from pg_trigger g where g.tgrelid = t.oid and g.tgname = 'zz_audit'
                             and g.tgfoid = 'private.tg_audit_row'::regproc and not g.tgisinternal)),
  '', 'every table in public except audit_log and time_clock_pins has the zz_audit trigger (private.enable_audit)');
select is((select string_agg(g.tgname, ', ' order by g.tgname) from pg_trigger g
           where g.tgrelid = 'public.time_clock_pins'::regclass and not g.tgisinternal and g.tgname like 'zz_audit%'),
  'zz_audit_no_truncate', 'time_clock_pins has no audit trigger, only the TRUNCATE guard');

-- ---------------------------------------------------------------------------
-- Composite foreign keys
-- ---------------------------------------------------------------------------
-- Allowlist, with reasons:
--   role_assignments.role_id, role_default_permissions.role_id -> roles(id): system
--   roles have organization_id null, so the pair cannot match. Triggers require
--   "system role or custom role of the same organization".
select is((select coalesce(string_agg(f.child || '(' || f.child_cols || ') -> ' || f.parent, ', ' order by f.child, f.child_cols), '')
           from gfk f
           where pg_temp.has_col(f.conrelid, 'organization_id') and pg_temp.has_col(f.confrelid, 'organization_id')
             and not pg_temp.fk_pairs(f.conkey, f.confkey, f.conrelid, f.confrelid, 'organization_id')
             and (f.child, f.child_cols) not in (('role_assignments', 'role_id'), ('role_default_permissions', 'role_id'))),
  '', 'every foreign key between two tenant tables includes organization_id on both sides');

select is((select coalesce(string_agg(x.c || '(' || x.k || ')', ', '), '') from (values
             ('role_assignments', 'role_id'), ('role_default_permissions', 'role_id')) x (c, k)
           where not exists (select 1 from gfk f where f.child = x.c and f.child_cols = x.k and f.parent = 'roles')),
  '', 'the composite-key exception allowlist (role_id -> roles) has no stale entries');

-- Allowlist, with reasons. The parent's location_id is nullable and null means "every location of
-- the organization", so a child cannot pair (id, organization_id, location_id) with it. In each case
-- the location rule is enforced by a trigger or function instead (and tested in the Phase 2 files):
--   tasks.task_template_id -> task_templates, workflow_rules.task_template_id -> task_templates:
--     a template with location_id null serves every location; a location template only serves rules
--     of the same location (private.tg_workflow_rules_validate), and match_workflow_rules checks it again.
--   tasks.source_rule_id -> workflow_rules: a rule with location_id null fires at any location; the task's
--     location is the event's location (create_task_from_event via match_workflow_rules).
--   notice_audiences.notice_id -> notices: a notice with location_id null is organization-wide and its audience
--     rows may name any location; a location notice can only target its own location
--     (private.can_edit_notice_audience, the audience insert policy).
--   shifts.position_id -> positions, shift_template_items.position_id -> positions: a position with location_id
--     null serves every location of the organization; the rule "org-wide or at the shift's location" is enforced
--     by the staffing RPCs and the shifts_validate trigger (tested in the Phase 3 files).
--   checklist_assignments.template_id -> form_templates: a form with location_id null serves every location of the
--     organization; save_checklist_assignment requires "org-wide or at the assignment's location" (tested in 330).
--   booking_task_templates.task_template_id -> task_templates, coverage_rules.position_id -> positions,
--     booking_coverage_alerts.position_id -> positions: an organization-wide template or position serves every
--     location; save_booking_task_template and save_coverage_rule require "org-wide or at this location", and
--     the coverage sweep only records positions of the rules it matched (tested in 440 and 460).
select is((select coalesce(string_agg(f.child || '(' || f.child_cols || ') -> ' || f.parent, ', ' order by f.child, f.child_cols), '')
           from gfk f
           where pg_temp.has_col(f.conrelid, 'location_id') and pg_temp.has_col(f.confrelid, 'location_id')
             and not pg_temp.fk_pairs(f.conkey, f.confkey, f.conrelid, f.confrelid, 'location_id')
             and (f.child, f.child_cols, f.parent) not in (
               ('tasks', 'task_template_id,organization_id', 'task_templates'),
               ('tasks', 'source_rule_id,organization_id', 'workflow_rules'),
               ('workflow_rules', 'task_template_id,organization_id', 'task_templates'),
               ('notice_audiences', 'notice_id,organization_id', 'notices'),
               ('shifts', 'position_id,organization_id', 'positions'),
               ('shift_template_items', 'position_id,organization_id', 'positions'),
               ('checklist_assignments', 'template_id,organization_id', 'form_templates'),
               ('booking_task_templates', 'task_template_id,organization_id', 'task_templates'),
               ('coverage_rules', 'position_id,organization_id', 'positions'),
               ('booking_coverage_alerts', 'position_id,organization_id', 'positions'))),
  '', 'a foreign key from a location-scoped table to a location-scoped parent also pairs location_id (a child stays in its parent''s location), except the reviewed "organization or location" parents');

select is((select coalesce(string_agg(x.c || '(' || x.k || ') -> ' || x.p, ', '), '') from (values
             ('tasks', 'task_template_id,organization_id', 'task_templates'),
             ('tasks', 'source_rule_id,organization_id', 'workflow_rules'),
             ('workflow_rules', 'task_template_id,organization_id', 'task_templates'),
             ('notice_audiences', 'notice_id,organization_id', 'notices'),
             ('shifts', 'position_id,organization_id', 'positions'),
             ('shift_template_items', 'position_id,organization_id', 'positions'),
             ('checklist_assignments', 'template_id,organization_id', 'form_templates'),
             ('booking_task_templates', 'task_template_id,organization_id', 'task_templates'),
             ('coverage_rules', 'position_id,organization_id', 'positions'),
             ('booking_coverage_alerts', 'position_id,organization_id', 'positions')) x (c, k, p)
           where not exists (select 1 from gfk f where f.child = x.c and f.child_cols = x.k and f.parent = x.p
                             and pg_temp.has_col(f.conrelid, 'location_id') and pg_temp.has_col(f.confrelid, 'location_id')
                             and not pg_temp.fk_pairs(f.conkey, f.confkey, f.conrelid, f.confrelid, 'location_id'))),
  '', 'the location-pairing exception allowlist (organization-or-location parents) has no stale entries');

-- ---------------------------------------------------------------------------
-- Every foreign key has an index whose leading columns cover it (partial indexes count).
-- ---------------------------------------------------------------------------
select is((select coalesce(string_agg(f.child || '(' || f.child_cols || ')', ', ' order by f.child, f.child_cols), '')
           from gfk f
           where not exists (
             select 1 from pg_index i
             where i.indrelid = f.conrelid and i.indisvalid
               and array_length(f.conkey, 1) <= i.indnkeyatts
               and (select array_agg(k order by k) from unnest((i.indkey::int2[])[0:array_length(f.conkey, 1) - 1]) k)
                   = (select array_agg(k order by k) from unnest(f.conkey) k))),
  '', 'every foreign key in public has a covering index (leading columns)');

-- ---------------------------------------------------------------------------
-- anon and PUBLIC hold nothing in public or private
-- ---------------------------------------------------------------------------
select is((select coalesce(string_agg(g.nspname || '.' || g.relname, ', ' order by g.relname), '') from gt g
           where has_table_privilege('anon', g.oid, 'select,insert,update,delete,truncate,references,trigger')),
  '', 'anon (and PUBLIC through it) has no table privilege in public or private');

select is((select coalesce(string_agg(g.nspname || '.' || g.relname, ', ' order by g.relname), '') from gt g
           where has_any_column_privilege('anon', g.oid, 'select,insert,update,references')),
  '', 'anon has no column privilege in public or private');

select is((select coalesce(string_agg(n.nspname || '.' || c.relname, ', ' order by c.relname), '')
           from pg_class c join pg_namespace n on n.oid = c.relnamespace
           where n.nspname in ('public', 'private') and c.relkind = 'S'
             and case when c.relkind = 'S' then has_sequence_privilege('anon', c.oid, 'usage,select,update') end),
  '', 'anon has no sequence privilege in public or private');

-- The one exception (20261221000300): the four kiosk functions, anon ONLY. The kiosk has no signed-in user; each looks up
-- the sha256 of its device token first and refuses a JWT with a sub (610 proves both).
select is((select coalesce(string_agg(g.sig || ' [owner ' || p.proowner::regrole::text || ', acl ' || coalesce(p.proacl::text, 'default') || ']', ', ' order by g.sig), '')
           from gf g join pg_proc p on p.oid = g.oid where has_function_privilege('anon', g.oid, 'execute')
             and not (g.nspname = 'public' and g.proname in ('kiosk_roster', 'kiosk_check', 'kiosk_clock_in', 'kiosk_clock_out')
                      and p.prosecdef)
             -- Phase 8 (20261225000100): the one other function anon may call. It takes a link token, compares only its
             -- SHA-256, returns only public columns and is rate-limited per token (901). Add nothing here lightly.
             -- Staff calendar sync (20261227000100): the same model, one person's own shifts by that person's token (940).
             -- RinkReports add-on (20261228000100): the RinkReports server swaps a one-time pass with its link secret,
             -- checked first, rate-limited per link (995).
             and g.sig not in ('public_facility_schedule(text,text,uuid)', 'staff_shift_feed(text)',
                               'rink_pass_swap(uuid,text,text,text)')),
  '', 'anon (and PUBLIC through it) cannot execute any function in public or private, except the kiosk functions, public_facility_schedule, staff_shift_feed and rink_pass_swap');
select is((select string_agg(g.sig, ', ' order by g.sig) from gf g
           where g.nspname = 'public' and g.proname in ('kiosk_roster', 'kiosk_check', 'kiosk_clock_in', 'kiosk_clock_out')
             and g.prosecdef and has_function_privilege('anon', g.oid, 'execute')
             and not has_function_privilege('authenticated', g.oid, 'execute')
             and not has_function_privilege('service_role', g.oid, 'execute')),
  'kiosk_check(text,uuid,text), kiosk_clock_in(text,uuid,text,uuid), kiosk_clock_out(text,uuid,text,uuid,integer,uuid), kiosk_roster(text)',
  'the kiosk functions are SECURITY DEFINER and executable by anon only (not authenticated, not service_role)');
select is((select coalesce(string_agg(p.oid::regprocedure::text || ' secdef=' || p.prosecdef || ' path=' || coalesce(array_to_string(p.proconfig, ','), ''), ', '), '')
           from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname in ('public', 'private') and has_function_privilege('anon', p.oid, 'execute')
             and not (n.nspname = 'public' and p.proname in ('kiosk_roster', 'kiosk_check', 'kiosk_clock_in', 'kiosk_clock_out'))
             and not (p.oid in ('public.public_facility_schedule(text, text, uuid)'::regprocedure, 'public.staff_shift_feed(text)'::regprocedure,
                                'public.rink_pass_swap(uuid, text, text, text)'::regprocedure)
                      and p.prosecdef and p.proconfig = array['search_path=""']
                      and not has_function_privilege('public', p.oid, 'execute'))),
  '', 'the Phase 8 anon exceptions are exactly public_facility_schedule, staff_shift_feed and rink_pass_swap: SECURITY DEFINER, search_path empty, not through PUBLIC');

select is((select coalesce(string_agg(g.nspname || '.' || g.relname, ', ' order by g.relname), '') from gt g
           join pg_class c on c.oid = g.oid, aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) a
           where a.grantee = 0),
  '', 'PUBLIC is granted nothing on any table in public or private');

select is((select coalesce(string_agg(g.nspname || '.' || g.relname || '.' || at.attname, ', ' order by g.relname), '') from gt g
           join pg_attribute at on at.attrelid = g.oid and at.attacl is not null, aclexplode(at.attacl) a
           where a.grantee = 0),
  '', 'PUBLIC is granted nothing on any column in public or private');

select is((select coalesce(string_agg(n.nspname || '.' || c.relname, ', ' order by c.relname), '')
           from pg_class c join pg_namespace n on n.oid = c.relnamespace,
                aclexplode(coalesce(c.relacl, acldefault('s', c.relowner))) a
           where n.nspname in ('public', 'private') and c.relkind = 'S' and a.grantee = 0),
  '', 'PUBLIC is granted nothing on any sequence in public or private');

-- A null proacl means the default ACL, which gives PUBLIC execute.
select is((select coalesce(string_agg(g.sig || ' [owner ' || p.proowner::regrole::text || ', acl ' || coalesce(p.proacl::text, 'default') || ']', ', ' order by g.sig), '') from gf g
           join pg_proc p on p.oid = g.oid, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
           where a.grantee = 0),
  '', 'PUBLIC cannot execute any function in public or private (no function left on the default ACL)');

select is((select coalesce(string_agg(nspname, ', '), '') from pg_namespace
           where nspname = 'private' and (has_schema_privilege('anon', oid, 'usage,create')
             or exists (select 1 from aclexplode(coalesce(nspacl, acldefault('n', nspowner))) a where a.grantee = 0 and a.privilege_type in ('USAGE', 'CREATE')))),
  '', 'anon and PUBLIC have no access to schema private');

select is((select coalesce(string_agg(nspname, ', '), '') from pg_namespace
           where nspname in ('public', 'private')
             and (has_schema_privilege('anon', oid, 'create') or has_schema_privilege('authenticated', oid, 'create'))),
  '', 'neither anon nor authenticated can create objects in public or private');

-- ---------------------------------------------------------------------------
-- SECURITY DEFINER functions
-- ---------------------------------------------------------------------------
select is((select coalesce(string_agg(sig, ', ' order by sig), '') from gf
           where prosecdef and not exists (select 1 from unnest(coalesce(proconfig, '{}')) c where c like 'search_path=%')),
  '', 'every SECURITY DEFINER function in public/private has a fixed search_path');

select is((select coalesce(string_agg(sig, ', ' order by sig), '') from gf
           where prosecdef and exists (select 1 from unnest(coalesce(proconfig, '{}')) c
                                       where c like 'search_path=%' and (c ~ '(^|[=, "])public([, "]|$)' or c like '%$user%'))),
  '', 'no SECURITY DEFINER function has public or $user on its search_path');

select is((select coalesce(string_agg(sig, ', ' order by sig), '') from gf
           where prosecdef and nspname = 'public' and has_function_privilege('authenticated', oid, 'execute')
             and proname not in ('is_platform_admin', 'auth_org_ids', 'auth_location_ids', 'current_person_id', 'has_role',
                                 'actor_rank', 'effective_permission', 'has_permission',
                                 'create_person_with_assignment', 'update_own_profile',
                                 'person_effective_permission', 'replace_role_assignment',
                                 -- Phase 2 (auth_hardening, outbox, tasks, communications, notifications)
                                 'session_needs_mfa', 'can_manage_person_account', 'retry_dead_outbox_event',
                                 'create_task', 'start_task', 'complete_task', 'reopen_task', 'assign_task',
                                 'cancel_task', 'add_task_comment', 'publish_notice', 'archive_notice',
                                 'acknowledge_notice', 'send_message', 'mark_message_read',
                                 'mark_notifications_read', 'mark_all_notifications_read',
                                 'save_push_subscription', 'delete_push_subscription',
                                 -- Phase 2 review fixes (000600)
                                 'notice_acknowledgment_status', 'my_notices', 'can_resend_person_invite',
                                 -- Phase 3 (staff scheduling, 20261113000100)
                                 'add_availability', 'add_shift_template_item', 'apply_shift_template', 'archive_position', 'archive_qualification', 'archive_shift_template',
                                 'assign_shift', 'cancel_shift', 'cancel_shift_claim', 'cancel_shift_swap', 'cancel_time_off', 'create_schedule',
                                 'create_shift', 'decide_shift_claim', 'decide_shift_swap', 'decide_time_off', 'my_claimable_shifts', 'publish_schedule',
                                 'remove_availability', 'remove_person_qualification', 'remove_shift_template_item', 'request_shift_claim', 'request_shift_drop', 'request_shift_swap',
                                 'request_time_off', 'respond_shift_swap', 'save_position', 'save_qualification', 'save_shift_template', 'set_person_qualification', 'update_shift',
                                 -- review fixes (20261113000200)
                                 'shift_overrides', 'swap_candidates', 'position_shifts_missing_qualification', 'set_staffing_switches',
                                 -- Phase 4a (module switches, forms, checklists, 20261208000100)
                                 'set_location_module', 'save_form_template', 'save_form_draft', 'publish_form_draft', 'archive_form_template',
                                 'save_checklist_assignment', 'archive_checklist_assignment', 'submit_checklist_run',
                                 -- Phase 4b (incidents and accidents, 20261209000100): each checks sign-in and the
                                 -- incidents / accidents level in its body; accident_summaries is the only read
                                 -- view-level accident readers get (time, place, status)
                                 'save_incident_lookup', 'reorder_incident_lookups', 'archive_incident_lookup',
                                 'submit_incident', 'submit_accident', 'transition_incident', 'add_incident_note',
                                 'accident_summaries',
                                 -- Phase 4b review fixes (20261209000200): the one audited read of injury details
                                 'get_accident_details',
                                 -- Phase 4c (daily log, headcounts, admin home, 20261210000100): each checks sign-in
                                 -- and the daily_log / headcounts / forms level in its body; admin_attention returns
                                 -- counts only, null for every module the caller lacks the level for
                                 'save_daily_log_category', 'archive_daily_log_category', 'post_daily_log_entry',
                                 'mark_handoff_read', 'save_headcount_point', 'archive_headcount_point', 'record_headcount',
                                 'admin_attention', 'apply_starter_checklists',
                                 -- Phase 4c review fixes (20261210000200): one-call category order
                                 'reorder_daily_log_categories',
                                 -- Phase 5a (facility schedule, 20261211000100): each checks sign-in and the
                                 -- facility_schedule level (coverage_gaps: or staff_schedule edit) in its body;
                                 -- find_free_spaces and coverage_gaps read only
                                 'create_booking', 'update_booking', 'cancel_booking', 'create_booking_series',
                                 'cancel_booking_series', 'find_free_spaces', 'save_booking_task_template',
                                 'archive_booking_task_template', 'save_coverage_rule', 'archive_coverage_rule',
                                 'coverage_gaps',
                                 -- Phase 5a review fixes (20261211000200): contacts, facility_schedule edit only
                                 'booking_contact',
                                 -- Phase 5b (equipment and maintenance, 20261212000100): each checks sign-in and the
                                 -- equipment / maintenance level (booking_space_warnings: facility_schedule view) in its
                                 -- body; add_work_order_update: the work order's owner or a maintenance admin
                                 'save_asset_category', 'archive_asset_category', 'save_asset', 'set_asset_status', 'archive_asset',
                                 'report_maintenance_problem', 'decline_maintenance_request', 'create_work_order_from_request',
                                 'create_work_order', 'update_work_order', 'add_work_order_update', 'cancel_work_order',
                                 'save_maintenance_plan', 'archive_maintenance_plan', 'booking_space_warnings',
                                 -- Phase 5c (time clock, 20261213000100): each checks sign-in and the time_clock level in
                                 -- its body; clock_in / clock_out act on the caller's own punches only; the two fixes
                                 -- refuse the caller's own punches; my_punches reads the caller's own punches only
                                 'clock_in', 'clock_out', 'admin_fix_punch', 'admin_add_punch', 'time_clock_day', 'my_punches', 'my_open_punch',
                                 -- Phase 11 (readings, 20261225000300): each checks sign-in and the readings level at the row's
                                 -- own location in its body; record_reading acts as the caller only; missed_logs_day needs
                                 -- readings or checklists admin there
                                 'save_reading_type', 'set_reading_type_status', 'archive_reading_type',
                                 'apply_starter_reading_types', 'record_reading', 'readings_day', 'missed_logs_day',
                                 -- Slice 4d (photos and the report PDF, 20261214000100): each checks sign-in and the
                                 -- incidents / accidents / maintenance level in its body; finish_* only for the uploader;
                                 -- open_incident_photo audits every accident photo; record_incident_export audits
                                 'begin_incident_photo', 'finish_incident_photo', 'open_incident_photo', 'remove_incident_photo',
                                 'record_incident_export', 'begin_work_order_photo', 'finish_work_order_photo',
                                 'open_work_order_photo', 'remove_work_order_photo',
                                 -- Slice 7a (retention and legal hold, 20261222000100): each checks sign-in and audit_log
                                 -- admin (organization scope; holds: or at the location) in its body; downloads also check
                                 -- the record type's module (accidents: accidents admin) and write an audit view row
                                 'set_retention_setting', 'retention_overview', 'list_retention_archives', 'download_retention_archive',
                                 'approve_audit_destruction', 'cancel_audit_destruction', 'place_legal_hold', 'release_legal_hold',
                                 -- Slice 7b (certification expiry, 20261222000200): reads only; expiring_qualifications
                                 -- checks certifications admin in its body and returns ids and dates only; my_expiring_qualifications
                                 -- returns the caller's own rows only
                                 'expiring_qualifications', 'my_expiring_qualifications',
                                 -- Slice 7c (documents, 20261222000300): each checks sign-in and the documents level in its
                                 -- body; finish_document_version only for the uploader; open_document_version: the current
                                 -- version for its readers, older ones for documents admins only
                                 'create_document', 'update_document', 'archive_document', 'begin_document_version',
                                 'finish_document_version', 'open_document_version',
                                 -- Slice 7d (reports and exports, 20261222000400): each checks sign-in, reports >= view and
                                 -- the source module in its body; counts only; report_export audits every call
                                 'report_checklists', 'report_incidents', 'report_accidents', 'report_daily_log',
                                 'report_headcounts', 'report_tasks', 'report_bookings', 'report_work_orders',
                                 'report_time_clock', 'report_export',
                                 -- Slice 7e (report emails, 20261222000500): reports admin at the location
                                 'period_report_people', 'set_period_report_recipient',
                                 -- Billing (20261223000100): each checks sign-in and the billing level in its body (settings:
                                 -- billing admin at organization scope; customers: billing edit anywhere in the organization);
                                 -- money columns are written only inside them; invoice_detail, billing_aging,
                                 -- uninvoiced_bookings and quote_booking read only
                                 'save_billing_settings', 'save_customer', 'archive_customer', 'save_rate_card', 'archive_rate_card',
                                 'quote_booking', 'set_booking_customer', 'set_series_customer', 'set_booking_price',
                                 'create_invoice_from_bookings', 'create_manual_invoice', 'add_invoice_line', 'update_invoice_line',
                                 'remove_invoice_line', 'update_invoice_notes', 'issue_invoice', 'void_invoice', 'delete_draft_invoice',
                                 'record_payment', 'reverse_payment', 'save_season_contract', 'activate_season_contract',
                                 'cancel_season_contract', 'attach_contract_bookings', 'generate_contract_invoice_now',
                                 'invoice_detail', 'billing_aging', 'uninvoiced_bookings',
                                 -- Slice 5e (timesheets, kiosk, location check, 20261221000300): each checks sign-in and the
                                 -- time_clock level in its body; my_* and set_my_* act on the caller's own person only; approve /
                                 -- reopen / clear refuse the caller's own person and apply the tier rule
                                 'time_clock_settings_get', 'set_time_clock_settings', 'time_clock_location_settings_get',
                                 'set_time_clock_location_settings', 'pay_period_for', 'pay_periods_near', 'timesheet_summary',
                                 'timesheet_status', 'timesheet_detail', 'my_timesheets', 'confirm_timesheet', 'approve_timesheet',
                                 'approve_timesheets', 'reopen_timesheet', 'payroll_report', 'set_my_time_clock_pin',
                                 'my_time_clock_pin', 'clear_time_clock_pin', 'time_clock_pin_people', 'create_time_clock_kiosk',
                                 'time_clock_kiosks_list', 'revoke_time_clock_kiosk', 'unlock_time_clock_kiosk',
                                 -- Lane 10 (schedule imports, 20261224000100): each checks sign-in and facility_schedule
                                 -- admin (import_schedule_status: view) at the source's location in its body; no secret
                                 -- is ever returned; start_import_run refuses 'cron' from a signed-in caller
                                 'save_import_source', 'set_import_source_secret', 'set_import_source_status', 'save_import_place_rule',
                                 'delete_import_place_rule', 'save_import_kind_rule', 'delete_import_kind_rule',
                                 'confirm_import_removal', 'start_import_run', 'import_schedule_status',
                                 -- Phase 8 (public schedule and feeds, 20261225000100): move_booking runs update_booking
                                 -- (facility_schedule edit); the public titles: facility_schedule edit; the link RPCs:
                                 -- facility_schedule admin
                                 'move_booking', 'set_booking_public_title', 'set_booking_series_public_title',
                                 'issue_public_link', 'turn_off_public_link', 'set_public_link_options',
                                 -- BEGIN PHASE 8 REQUESTS (20261225000200): each checks sign-in and the facility_schedule
                                 -- level on the row's own location in its body; withdraw / leave act on the caller's own
                                 -- rows only; approve books through create_booking; the contact only for editors
                                 'request_booking', 'approve_booking_request', 'decline_booking_request',
                                 'withdraw_booking_request', 'booking_request_contact', 'join_booking_waitlist',
                                 'leave_booking_waitlist',
                                 -- END PHASE 8 REQUESTS
                                 -- Staffing areas (20261226000100): staff_schedule edit at the shift's location, through
                                 -- lock_shift_for_scheduler
                                 'set_shift_space',
                                 -- Staffing areas on templates (20261226000200): staff_schedule edit at the template's location
                                 'set_shift_template_item_space',
                                 -- Staff calendar sync (20261227000100): the caller's own feed only
                                 'issue_my_shift_feed', 'turn_off_my_shift_feed',
                                 -- Phase 15 (20261227000400 to 000600): each checks sign-in and the level at the row's own
                                 -- location in its body; create_customer_organization is for platform admins only and
                                 -- apply_quick_setup for admins of the organization
                                 'record_lost_item', 'update_lost_item', 'return_lost_item', 'dispose_lost_item',
                                 'reopen_lost_item', 'set_lost_found_settings', 'lost_item_details', 'set_asset_lending',
                                 'lending_list', 'checkout_desk', 'check_out_asset', 'extend_checkout', 'return_asset',
                                 'save_reminder', 'set_reminder_status', 'create_customer_organization', 'apply_quick_setup',
                                 -- Payroll file (20261227000200): payroll_report's own checks, then an audit view row
                                 'payroll_export',
                                 -- Push to other locations (20261227000300): module admin at the source and every target
                                 'push_form', 'push_workflow_rule',
                                 -- RinkReports add-on (20261228000100): set_rink_addon for platform admins only; linking needs
                                 -- rink_modules admin of the organization with two-step sign-in; the rest check rink_modules
                                 -- at the link's location; passes and sign-out act on the caller's own person only
                                 'set_rink_addon', 'can_link_rink', 'rink_link_health', 'start_rink_link', 'end_rink_link',
                                 'set_rink_alert_work_orders', 'issue_rink_pass', 'end_my_rink_sessions'
                                 )),
  '', 'only the reviewed SECURITY DEFINER functions in public are callable by authenticated through /rpc (add new ones here on purpose)');

select is((select coalesce(string_agg(x, ', '), '') from unnest(array[
             'is_platform_admin', 'auth_org_ids', 'auth_location_ids', 'current_person_id', 'has_role',
             'actor_rank', 'effective_permission', 'has_permission',
             'create_person_with_assignment', 'update_own_profile',
             'person_effective_permission', 'replace_role_assignment',
             'session_needs_mfa', 'can_manage_person_account', 'retry_dead_outbox_event',
             'create_task', 'start_task', 'complete_task', 'reopen_task', 'assign_task',
             'cancel_task', 'add_task_comment', 'publish_notice', 'archive_notice',
             'acknowledge_notice', 'send_message', 'mark_message_read',
             'mark_notifications_read', 'mark_all_notifications_read',
             'save_push_subscription', 'delete_push_subscription',
             'notice_acknowledgment_status', 'my_notices', 'can_resend_person_invite',
             'add_availability', 'add_shift_template_item', 'apply_shift_template', 'archive_position', 'archive_qualification', 'archive_shift_template',
             'assign_shift', 'cancel_shift', 'cancel_shift_claim', 'cancel_shift_swap', 'cancel_time_off', 'create_schedule',
             'create_shift', 'decide_shift_claim', 'decide_shift_swap', 'decide_time_off', 'my_claimable_shifts', 'publish_schedule',
             'remove_availability', 'remove_person_qualification', 'remove_shift_template_item', 'request_shift_claim', 'request_shift_drop', 'request_shift_swap',
             'request_time_off', 'respond_shift_swap', 'save_position', 'save_qualification', 'save_shift_template', 'set_person_qualification', 'update_shift',
                                 -- review fixes (20261113000200)
                                 'shift_overrides', 'swap_candidates', 'position_shifts_missing_qualification', 'set_staffing_switches',
             -- Phase 4a (20261208000100)
             'set_location_module', 'save_form_template', 'save_form_draft', 'publish_form_draft', 'archive_form_template',
             'save_checklist_assignment', 'archive_checklist_assignment', 'submit_checklist_run',
             -- Phase 4b (20261209000100)
             'save_incident_lookup', 'reorder_incident_lookups', 'archive_incident_lookup',
             'submit_incident', 'submit_accident', 'transition_incident', 'add_incident_note',
             'accident_summaries',
             -- Phase 4b review fixes (20261209000200)
             'get_accident_details',
             -- Phase 4c (20261210000100)
             'save_daily_log_category', 'archive_daily_log_category', 'post_daily_log_entry',
             'mark_handoff_read', 'save_headcount_point', 'archive_headcount_point', 'record_headcount',
             'admin_attention', 'apply_starter_checklists',
             -- Phase 4c review fixes (20261210000200)
             'reorder_daily_log_categories',
             -- Phase 5a (20261211000100)
             'create_booking', 'update_booking', 'cancel_booking', 'create_booking_series',
             'cancel_booking_series', 'find_free_spaces', 'save_booking_task_template',
             'archive_booking_task_template', 'save_coverage_rule', 'archive_coverage_rule',
             'coverage_gaps',
             -- Phase 5a review fixes (20261211000200)
             'booking_contact',
             -- Phase 5b (20261212000100)
             'save_asset_category', 'archive_asset_category', 'save_asset', 'set_asset_status', 'archive_asset',
             'report_maintenance_problem', 'decline_maintenance_request', 'create_work_order_from_request',
             'create_work_order', 'update_work_order', 'add_work_order_update', 'cancel_work_order',
             'save_maintenance_plan', 'archive_maintenance_plan', 'booking_space_warnings',
             -- Phase 5c (20261213000100)
             'clock_in', 'clock_out', 'admin_fix_punch', 'admin_add_punch', 'time_clock_day', 'my_punches', 'my_open_punch',
             -- Phase 11 (20261225000300)
             'save_reading_type', 'set_reading_type_status', 'archive_reading_type',
             'apply_starter_reading_types', 'record_reading', 'readings_day', 'missed_logs_day',
             -- Slice 4d (20261214000100)
             'begin_incident_photo', 'finish_incident_photo', 'open_incident_photo', 'remove_incident_photo',
             'record_incident_export', 'begin_work_order_photo', 'finish_work_order_photo',
             'open_work_order_photo', 'remove_work_order_photo',
             -- Slice 7a (20261222000100)
             'set_retention_setting', 'retention_overview', 'list_retention_archives', 'download_retention_archive',
             'approve_audit_destruction', 'cancel_audit_destruction', 'place_legal_hold', 'release_legal_hold',
             -- Slice 7b (20261222000200)
             'expiring_qualifications', 'my_expiring_qualifications',
             -- Slice 7c (20261222000300)
             'create_document', 'update_document', 'archive_document', 'begin_document_version',
             'finish_document_version', 'open_document_version',
             -- Slice 7d (20261222000400)
             'report_checklists', 'report_incidents', 'report_accidents', 'report_daily_log',
             'report_headcounts', 'report_tasks', 'report_bookings', 'report_work_orders',
             'report_time_clock', 'report_export',
             -- Slice 7e (20261222000500)
             'period_report_people', 'set_period_report_recipient',
             -- Billing (20261223000100)
             'save_billing_settings', 'save_customer', 'archive_customer', 'save_rate_card', 'archive_rate_card',
             'quote_booking', 'set_booking_customer', 'set_series_customer', 'set_booking_price',
             'create_invoice_from_bookings', 'create_manual_invoice', 'add_invoice_line', 'update_invoice_line',
             'remove_invoice_line', 'update_invoice_notes', 'issue_invoice', 'void_invoice', 'delete_draft_invoice',
             'record_payment', 'reverse_payment', 'save_season_contract', 'activate_season_contract',
             'cancel_season_contract', 'attach_contract_bookings', 'generate_contract_invoice_now',
             'invoice_detail', 'billing_aging', 'uninvoiced_bookings',
             -- Slice 5e (20261221000300)
             'time_clock_settings_get', 'set_time_clock_settings', 'time_clock_location_settings_get',
             'set_time_clock_location_settings', 'pay_period_for', 'pay_periods_near', 'timesheet_summary',
             'timesheet_status', 'timesheet_detail', 'my_timesheets', 'confirm_timesheet', 'approve_timesheet',
             'approve_timesheets', 'reopen_timesheet', 'payroll_report', 'set_my_time_clock_pin',
             'my_time_clock_pin', 'clear_time_clock_pin', 'time_clock_pin_people', 'create_time_clock_kiosk',
             'time_clock_kiosks_list', 'revoke_time_clock_kiosk', 'unlock_time_clock_kiosk',
             -- Lane 10 (20261224000100)
             'save_import_source', 'set_import_source_secret', 'set_import_source_status', 'save_import_place_rule',
             'delete_import_place_rule', 'save_import_kind_rule', 'delete_import_kind_rule',
             'confirm_import_removal', 'start_import_run', 'import_schedule_status',
             -- Phase 8 requests (20261225000200)
             'request_booking', 'approve_booking_request', 'decline_booking_request', 'withdraw_booking_request',
             'booking_request_contact', 'join_booking_waitlist', 'leave_booking_waitlist',
             -- Staff calendar sync (20261227000100)
             'issue_my_shift_feed', 'turn_off_my_shift_feed',
             -- Phase 15 (20261227000400 to 000600)
             'record_lost_item', 'update_lost_item', 'return_lost_item', 'dispose_lost_item',
             'reopen_lost_item', 'set_lost_found_settings', 'lost_item_details', 'set_asset_lending',
             'lending_list', 'checkout_desk', 'check_out_asset', 'extend_checkout', 'return_asset',
             'save_reminder', 'set_reminder_status', 'create_customer_organization', 'apply_quick_setup',
             -- Payroll file (20261227000200)
             'payroll_export',
             -- Push to other locations (20261227000300)
             'push_form', 'push_workflow_rule',
             -- RinkReports add-on (20261228000100)
             'set_rink_addon', 'can_link_rink', 'rink_link_health', 'start_rink_link', 'end_rink_link',
             'set_rink_alert_work_orders', 'issue_rink_pass', 'end_my_rink_sessions']) x
           where not exists (select 1 from gf where gf.nspname = 'public' and gf.proname = x and gf.prosecdef)),
  '', 'the /rpc allowlist has no stale entries');

-- Phase 2 review fixes (000600): no timestamp or date column accepts +/-infinity. Every such column of every
-- table in public (audit_log excepted: only its trigger writes it, from now()) carries a CHECK named
-- finite_<column> that uses isfinite(). A new table with a time column has to follow the same rule.
select is((select string_agg(c.relname || '.' || a.attname, ', ' order by c.relname, a.attname)
           from pg_attribute a join pg_class c on c.oid = a.attrelid
           where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p') and c.relname <> 'audit_log'
             and a.attnum > 0 and not a.attisdropped and a.atttypid in ('timestamptz'::regtype, 'timestamp'::regtype, 'date'::regtype)
             and not exists (select 1 from pg_constraint k where k.conrelid = c.oid and k.contype = 'c'
                             and k.conname = left('finite_' || a.attname, 63) and pg_get_constraintdef(k.oid) like '%isfinite(%')),
  null, 'every timestamp and date column in public has a finite_<column> CHECK using isfinite()');
select is((select count(*) from pg_constraint k where k.conrelid = 'public.push_subscriptions'::regclass and k.contype = 'c'
             and k.conname = 'push_subscriptions_endpoint_allowed' and pg_get_constraintdef(k.oid) like '%push_endpoint_allowed%'),
  1::bigint, 'push_subscriptions.endpoint is held to the push allowlist by a CHECK');

-- Functions documented as service_role only (the worker API, the rate limiter, the fan-out helpers).
-- Each must be executable by service_role and by neither authenticated nor anon (a user with the
-- anon key must not be able to call them through /rpc). 090 also proves each one refuses a caller
-- that carries a user JWT. A new service-only function has to be added here on purpose.
create temp table svc_only (schema_name text, proname text);
insert into svc_only values
  ('public', 'consume_rate_limit'), ('private', 'purge_rate_limit_counters'),
  ('public', 'claim_outbox_events'), ('public', 'complete_outbox_event'), ('public', 'fail_outbox_event'),
  ('public', 'record_outbox_handler'), ('public', 'outbox_handlers_done'),
  ('public', 'match_workflow_rules'), ('public', 'create_task_from_event'), ('public', 'emit_overdue_task_events'),
  ('public', 'create_notification'), ('public', 'notice_audience_person_ids'), ('public', 'task_recipient_person_ids'),
  ('public', 'claim_notification_deliveries'), ('public', 'complete_notification_delivery'),
  ('public', 'fail_notification_delivery'), ('public', 'skip_notification_delivery'), ('public', 'disable_push_subscription'),
  -- Phase 2 review fixes (000600): batch create, worker read functions, claim release/extend, escalation
  ('public', 'create_notifications'), ('public', 'worker_task_for_event'), ('public', 'worker_notice_for_event'),
  ('public', 'worker_notification_for_delivery'), ('public', 'worker_email_for_delivery'),
  ('public', 'worker_push_subscriptions_for_delivery'), ('public', 'release_outbox_event'),
  ('public', 'release_notification_delivery'), ('public', 'extend_outbox_lock'), ('public', 'escalate_overdue_task'),
  -- 000700: message recipients for the notify handler
  ('public', 'worker_message_recipients_for_event'),
  -- Phase 3 (20261113000100): the uncovered-shift sweep and the shift worker reads
  ('public', 'emit_uncovered_shift_events'), ('public', 'worker_shift_for_event'), ('public', 'worker_shift_event_recipients'),
  -- Phase 4a (20261208000100): the checklist run generator and the missed-run sweep
  ('public', 'generate_checklist_runs'), ('public', 'mark_missed_checklist_runs'),
  -- Phase 4b (20261209000100): the incident/accident worker reads (no summary, names or injury details)
  ('public', 'worker_incident_for_event'), ('public', 'worker_incident_event_recipients'),
  -- Phase 4c (20261210000100): who to tell about a handoff / an over-capacity count (person ids and a reason only)
  ('public', 'worker_handoff_recipients'), ('public', 'worker_over_capacity_recipients'),
  -- Phase 4c review fixes (20261210000200): the place of a handoff / over-capacity event (names only)
  ('public', 'worker_place_for_event'),
  -- Phase 5a (20261211000100): the booking task handlers, the coverage sweep and the booking worker reads
  ('public', 'create_booking_tasks'), ('public', 'move_booking_tasks'), ('public', 'cancel_booking_tasks'),
  ('public', 'emit_coverage_gap_events'), ('public', 'worker_booking_for_event'), ('public', 'worker_coverage_gap_recipients'),
  -- Phase 5b (20261212000100): the work order handlers, the preventive sweep and notification lookups
  ('public', 'create_work_order_from_checklist_event'), ('public', 'open_preventive_work_orders'),
  ('public', 'worker_maintenance_request_for_event'), ('public', 'worker_maintenance_request_recipients'),
  ('public', 'worker_work_order_for_event'), ('public', 'worker_work_order_recipients'),
  -- Phase 5b review fixes (20261212000200): the recovery of checklist work orders a cap held back
  ('public', 'open_missed_checklist_work_orders'),
  -- Phase 5c (20261213000100): the time clock sweep and the notification lookups (ids, place and times only)
  ('public', 'flag_time_clock_exceptions'), ('public', 'worker_time_clock_for_event'), ('public', 'worker_time_clock_recipients'),
  -- Service-role lockdown (20261221000100): mock logins for scripts/seed-users.mjs (@example.com people only)
  ('public', 'worker_seed_login_candidates'),
  -- Slice 7a (20261222000100): the retention job (archive, purge, propose audit log destructions)
  ('public', 'worker_run_retention'),
  -- Slice 7b (20261222000200): the qualification reminder sweep and its notification lookups (ids, dates, the qualification's name)
  ('public', 'emit_qualification_expiry_reminders'), ('public', 'worker_qualification_for_event'),
  ('public', 'worker_qualification_expiry_recipients'),
  -- Slice 7c (20261222000300): the document reminder sweep and its notification lookups (ids, dates, title, category, place)
  ('public', 'emit_document_expiry_reminders'), ('public', 'worker_document_for_event'),
  ('public', 'worker_document_expiry_recipients'),
  -- Slice 7e (20261222000500): the period report sweep and its worker reads and send (ids, place, dates and counts only)
  ('public', 'emit_period_report_events'), ('public', 'worker_period_report_for_event'),
  ('public', 'worker_period_report_recipients'), ('public', 'worker_period_report_summary'),
  ('public', 'worker_send_period_report'),
  -- Records review fixes (20261222000700): who to tell that an audit log deletion has its first approval (person ids only)
  ('public', 'worker_audit_destruction_recipients'),
  -- Lane 10 (20261224000100): the sync (the feed link or key only while a run holds the lock) and the
  -- failure notification lookups (ids and names only)
  ('public', 'import_run_secret'), ('public', 'apply_import_run'), ('public', 'fail_import_run'),
  ('public', 'import_sources_due'), ('public', 'worker_import_alert_for_event'), ('public', 'worker_import_alert_recipients'),
  -- Billing (20261223000100): the contract-invoice job (drafts only; ids and amounts in its events)
  ('public', 'make_contract_invoices'),
  -- Billing review fixes (20261223000100, L5): the locations the job visits, one call per location
  ('public', 'billing_job_locations'),
  -- Phase 8 requests (20261225000200): booking request and waitlist notification lookups (ids, place and times only)
  ('public', 'worker_booking_request_for_event'), ('public', 'worker_booking_request_recipients'),
  ('public', 'worker_waitlist_recipients'),
  -- Phase 11 (20261225000300): the missed-log watch and the notification lookups (ids, place and times only)
  ('public', 'flag_missed_readings'), ('public', 'worker_reading_for_event'), ('public', 'worker_reading_recipients'),
  -- Phase 15 (20261227000500): the reminder sweep and its worker reads
  ('public', 'emit_due_reminders'), ('public', 'worker_reminder_for_event'), ('public', 'worker_reminder_recipients'),
  -- 20261227000700: gives waiting tasks to whoever is on shift
  ('public', 'give_on_shift_tasks'),
  -- RinkReports add-on (20261228000100): the link job (the secret it sends, never a person's id or name) and the
  -- alert lookups (ids, place, kind and time only); one work order per rink alert
  ('public', 'worker_rink_links_due'), ('public', 'worker_rink_link_answer'), ('public', 'worker_rink_alert_recipients'),
  ('public', 'worker_rink_alert_for_event'), ('public', 'create_work_order_from_rink_alert');

select is((select coalesce(string_agg(g.sig, ', ' order by g.sig), '') from gf g
           join svc_only s on s.schema_name = g.nspname and s.proname = g.proname
           where has_function_privilege('authenticated', g.oid, 'execute') or has_function_privilege('anon', g.oid, 'execute')
              or not has_function_privilege('service_role', g.oid, 'execute')),
  '', 'every documented service_role-only function is executable by service_role and by neither authenticated nor anon');

select is((select coalesce(string_agg(s.schema_name || '.' || s.proname, ', '), '') from svc_only s
           where not exists (select 1 from gf g where g.nspname = s.schema_name and g.proname = s.proname)),
  '', 'the service_role-only list has no stale entries');

select is((select coalesce(string_agg(g.sig, ', ' order by g.sig), '') from gf g
           where g.nspname in ('public', 'private') and has_function_privilege('service_role', g.oid, 'execute')
             and not has_function_privilege('authenticated', g.oid, 'execute')
             and not exists (select 1 from svc_only s where s.schema_name = g.nspname and s.proname = g.proname)),
  '', 'every function that service_role can execute but authenticated cannot is on the documented service_role-only list');

-- ---------------------------------------------------------------------------
-- TRUNCATE
-- ---------------------------------------------------------------------------
select is((select coalesce(string_agg(t.relname, ', ' order by t.relname), '') from gtp t
           where exists (select 1 from pg_trigger g where g.tgrelid = t.oid and g.tgname = 'zz_audit' and not g.tgisinternal)
             and not exists (select 1 from pg_trigger g where g.tgrelid = t.oid and g.tgname = 'zz_audit_no_truncate' and not g.tgisinternal
                             and g.tgfoid = 'private.tg_audit_no_truncate'::regproc and (g.tgtype & 2) <> 0 and (g.tgtype & 32) <> 0 and (g.tgtype & 1) = 0)),
  '', 'every audited table has the BEFORE TRUNCATE guard trigger (private.enable_audit installs it)');

select is((select coalesce(string_agg(t.relname, ', ' order by t.relname), '') from gtp t
           where has_table_privilege('service_role', t.oid, 'truncate,trigger,references')),
  '', 'service_role holds no TRUNCATE, TRIGGER or REFERENCES on any table in public');

-- ---------------------------------------------------------------------------
-- Legal holds
-- ---------------------------------------------------------------------------
select is((select coalesce(string_agg(distinct r.root_table, ', '), '') from private.retention_registry r
           where r.archivable and not exists (select 1 from pg_trigger g join pg_class c on c.oid = g.tgrelid
                                              where c.relnamespace = 'public'::regnamespace and c.relname = r.root_table and g.tgname = 'zz_legal_hold'
                                                and g.tgfoid = 'private.tg_legal_hold_guard'::regproc and g.tgenabled <> 'D')),
  '', 'every table that is archived and purged has the legal hold guard');

select * from finish();
rollback;
