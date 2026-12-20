-- Phase 7 slice 7a: retention and legal hold, audit log retention included
-- (docs/plans/phase-7-records.md "Slice 7a"). Same rules as Phases 4 and 5: tenants get SELECT policies
-- only and every write is a SECURITY DEFINER RPC that checks permission in its body; service_role gets
-- nothing on the tables here and reaches the job through one service-only function.
--
--   private.retention_registry   one row per record type: its root table, timestamp column, the module
--                                whose access governs it, floor and default keep periods, and the SQL
--                                pieces the purge uses (filter, what blocks a row, related rows). Written
--                                by migrations only. Later lanes register their own types here.
--   retention_settings           an organization's keep period per record type (optional per location),
--                                0 = forever or at least the floor (a trigger holds the floor for every
--                                role), and auto purge (off by default). Organization admins only.
--   private.retention_archives   a CSV per batch of one organization, location, record type and UTC
--                                month, stored IN THE DATABASE (Postgres compresses it). Archive and purge
--                                commit in the same transaction. Archives are never deleted
--                                automatically. Read only through download_retention_archive (module
--                                admin; accidents: accidents admin; audited; rate limited).
--   private.retention_archive_state   what is archived per (organization, location, record type), and
--                                the last purge.
--   private.retention_kept_rows  rows archived but kept (a legal hold), with the hash of what was archived,
--                                so a held row is archived once and, when released, purged without a
--                                second archive unless it changed.
--   legal_holds                  one record, or a date range with an optional record type. Held rows are
--                                skipped by the purge (a BEFORE DELETE guard returns NULL) and still archived.
--   audit_destructions           expired audit_log rows, archived and waiting for two different
--                                organization admins to approve their destruction (one can cancel).
--
-- "Organization admin" here = audit_log admin at organization scope (has_permission(org, null,
-- 'audit_log', 'admin'); the admin tier needs aal2). Legal holds: audit_log admin at organization scope
-- or at the hold's location.
--
-- THE PURGE BYPASS (needs security review, docs/SECURITY.md "Retention and legal hold"): audit_log's
-- append-only trigger, the append-only child tables (private.tg_append_only) and zz_audit
-- (private.tg_audit_row) let a DELETE through without a row per record only while the transaction holds a
-- purge token: the transaction-local setting rr.retention_purge equals a random token that the purge
-- functions (SECURITY DEFINER, owned by the migration role) wrote, for the current transaction id, into
-- private.retention_purge_tokens, which no API role can read or write. Setting rr.retention_purge alone
-- (set_config, a GUC header) does nothing. audit_log's (invoker) guard also refuses the bypass when the
-- current role is anon, authenticated or service_role. Each purged batch writes ONE summary audit row.
--
-- Messages and message_recipients are NOT in the registry (Kelly's rule: private messages and their
-- metadata never appear in an archive an admin can read). Notifications and outbox events are
-- housekeeping: purged after a fixed window, never archived. Audit rows of the person-private tables and of
-- message events go into a SEALED archive that nobody can download or list, then are destroyed with the
-- rest; audit rows about accidents go into a RESTRICTED archive (accidents admins).

-- ===========================================================================
-- Registry
-- ===========================================================================
create table private.retention_registry (
  record_type text primary key check (record_type ~ '^[a-z][a-z0-9_]{1,40}$'),
  label text not null,
  root_table text not null,               -- public.<root_table>
  ts_column text not null,                -- the record's time (archives are per UTC month of it)
  module_key text references public.modules (key),  -- null: housekeeping (no tenant module)
  floor_days integer not null check (floor_days >= 0),
  default_days integer not null check (default_days = 0 or default_days >= floor_days),
  archivable boolean not null,            -- false: housekeeping, purged after default_days without an archive
  configurable boolean not null,          -- false: fixed window, no setting
  location_mode text not null check (location_mode in ('required', 'optional', 'none')),
  access text not null default 'module' check (access in ('module', 'restricted')),
  identity_sql text not null default 'true',   -- which rows of root_table are this type (alias x)
  filter_sql text not null default 'true',     -- which of those may be purged at all (alias x)
  blocked_sql text not null default 'false',   -- a row that something else still points to waits (alias x)
  related_sql text not null default '''{}''::jsonb',  -- children archived with the row (alias x)
  drop_columns text[] not null default '{}',   -- never archived
  sort_order integer not null
);
revoke all on table private.retention_registry from public, anon, authenticated, service_role;

insert into private.retention_registry
  (record_type, label, root_table, ts_column, module_key, floor_days, default_days, archivable, configurable,
   location_mode, access, identity_sql, filter_sql, blocked_sql, related_sql, drop_columns, sort_order)
values
  -- Work orders go before checklist runs (a run a work order points to waits for it).
  ('work_orders', 'Work orders', 'work_orders', 'created_at', 'maintenance', 30, 1095, true, true, 'required', 'module',
   'true', $s$x.status in ('done', 'cancelled')$s$,
   $s$exists (select 1 from public.maintenance_requests m
              where (m.work_order_id = x.id or m.id = x.source_request_id)
                and private.record_is_held(m.organization_id, m.location_id, 'maintenance_requests', m.id::text, m.created_at))$s$,
   $s$jsonb_build_object(
        'updates', (select coalesce(jsonb_agg(to_jsonb(u) order by u.created_at, u.id), '[]'::jsonb) from public.work_order_updates u where u.work_order_id = x.id),
        'photos', (select coalesce(jsonb_agg(to_jsonb(p) order by p.created_at, p.id), '[]'::jsonb) from public.work_order_photos p where p.work_order_id = x.id),
        'problem_reports', (select coalesce(jsonb_agg(to_jsonb(m) order by m.created_at, m.id), '[]'::jsonb) from public.maintenance_requests m
                            where m.work_order_id = x.id or m.id = x.source_request_id))$s$,
   '{}', 10),
  ('maintenance_requests', 'Declined problem reports', 'maintenance_requests', 'created_at', 'maintenance', 30, 730, true, true,
   'required', 'module', 'true', $s$x.status = 'declined' and x.work_order_id is null$s$,
   $s$exists (select 1 from public.work_orders w where w.source_request_id = x.id)$s$, $s$'{}'::jsonb$s$, '{}', 20),
  ('checklist_runs', 'Checklists', 'checklist_runs', 'created_at', 'checklists', 30, 730, true, true, 'required', 'module',
   'true', $s$x.status in ('completed', 'missed')$s$,
   $s$exists (select 1 from public.work_orders w where w.source_checklist_run_id = x.id)$s$, $s$'{}'::jsonb$s$, '{}', 30),
  ('incidents', 'Incidents', 'incidents', 'occurred_at', 'incidents', 2555, 2555, true, true, 'required', 'module',
   $s$x.kind = 'incident'$s$, 'true', 'false',
   $s$jsonb_build_object(
        'history', (select coalesce(jsonb_agg(to_jsonb(h) order by h.created_at, h.id), '[]'::jsonb) from public.incident_history h where h.incident_id = x.id),
        'people', (select coalesce(jsonb_agg(to_jsonb(p) order by p.created_at, p.id), '[]'::jsonb) from public.incident_parties p where p.incident_id = x.id),
        'photos', (select coalesce(jsonb_agg(to_jsonb(f) order by f.created_at, f.id), '[]'::jsonb) from public.incident_photos f where f.incident_id = x.id))$s$,
   '{}', 40),
  -- Restricted: the archive includes the injury details, so only accidents admins download it.
  ('accidents', 'Accidents', 'incidents', 'occurred_at', 'accidents', 2555, 2555, true, true, 'required', 'restricted',
   $s$x.kind = 'accident'$s$, 'true', 'false',
   $s$jsonb_build_object(
        'history', (select coalesce(jsonb_agg(to_jsonb(h) order by h.created_at, h.id), '[]'::jsonb) from public.incident_history h where h.incident_id = x.id),
        'people', (select coalesce(jsonb_agg(to_jsonb(p) order by p.created_at, p.id), '[]'::jsonb) from public.incident_parties p where p.incident_id = x.id),
        'photos', (select coalesce(jsonb_agg(to_jsonb(f) order by f.created_at, f.id), '[]'::jsonb) from public.incident_photos f where f.incident_id = x.id),
        'injury_details', (select to_jsonb(d) from public.incident_sensitive_details d where d.incident_id = x.id))$s$,
   '{}', 50),
  -- A corrected entry waits for its corrections (they are newer, so they go first).
  ('daily_log', 'Daily log', 'daily_log_entries', 'created_at', 'daily_log', 30, 730, true, true, 'required', 'module',
   'true', 'true', $s$exists (select 1 from public.daily_log_entries c where c.corrects_entry_id = x.id)$s$,
   $s$jsonb_build_object('reads', (select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at, r.id), '[]'::jsonb) from public.daily_log_reads r where r.entry_id = x.id))$s$,
   '{}', 60),
  ('headcounts', 'Headcounts', 'headcounts', 'counted_at', 'headcounts', 30, 730, true, true, 'required', 'module',
   'true', 'true', 'false', $s$'{}'::jsonb$s$, '{}', 70),
  ('tasks', 'Tasks', 'tasks', 'created_at', 'tasks', 30, 730, true, true, 'required', 'module',
   'true', $s$x.status in ('done', 'cancelled')$s$, 'false',
   $s$jsonb_build_object('events', (select coalesce(jsonb_agg(to_jsonb(e) order by e.created_at, e.id), '[]'::jsonb) from public.task_events e where e.task_id = x.id))$s$,
   '{}', 80),
  ('notices', 'Notices', 'notices', 'created_at', 'communications', 30, 730, true, true, 'optional', 'module',
   'true', $s$x.status = 'archived' or (x.expires_at is not null and x.expires_at < now())$s$, 'false',
   $s$jsonb_build_object(
        'audiences', (select coalesce(jsonb_agg(to_jsonb(a) order by a.created_at, a.id), '[]'::jsonb) from public.notice_audiences a where a.notice_id = x.id),
        'acknowledgments', (select coalesce(jsonb_agg(to_jsonb(k) order by k.created_at, k.id), '[]'::jsonb) from public.acknowledgments k where k.notice_id = x.id))$s$,
   '{}', 90),
  -- Contact names and notes are never archived (they never go in a log either).
  ('bookings', 'Bookings', 'bookings', 'end_at', 'facility_schedule', 30, 730, true, true, 'required', 'module',
   'true', 'true', 'false', $s$'{}'::jsonb$s$, array['contact_name', 'contact_note'], 100),
  ('time_punches', 'Time punches', 'time_punches', 'clock_in_at', 'time_clock', 1095, 1095, true, true, 'required', 'module',
   'true', 'x.clock_out_at is not null', 'false',
   $s$jsonb_build_object('fixes', (select coalesce(jsonb_agg(to_jsonb(e) order by e.created_at, e.id), '[]'::jsonb) from public.time_punch_edits e where e.punch_id = x.id))$s$,
   '{}', 110),
  -- Housekeeping: fixed windows, no archive, no setting.
  ('notifications', 'Notifications', 'notifications', 'created_at', null, 90, 90, false, false, 'none', 'module',
   'true', 'true', 'false', $s$'{}'::jsonb$s$, '{}', 200),
  ('outbox_events', 'Background events', 'outbox_events', 'created_at', null, 30, 30, false, false, 'none', 'module',
   'true', $s$x.status in ('done', 'dead')$s$, 'false', $s$'{}'::jsonb$s$, '{}', 210),
  -- The audit log: archived, then destroyed only after two organization admins approve.
  ('audit_log', 'Audit log', 'audit_log', 'occurred_at', 'audit_log', 2555, 2555, true, true, 'none', 'module',
   'true', 'true', 'false', $s$'{}'::jsonb$s$, '{}', 300);

-- ===========================================================================
-- Limits
-- ===========================================================================
-- Per-person write limits of this slice (same PT429 refusal as private.enforce_write_limit). Kept apart
-- from private.write_limits() so this migration does not have to restate the other lanes' rows.
create function private.retention_write_limits()
returns table (action text, max_hits integer, window_seconds integer)
language sql
immutable
set search_path = ''
as $$
  values
    ('retention_config',   60, 600),   -- set_retention_setting: 60 per 10 minutes
    ('retention_download', 20, 600),   -- download_retention_archive: 20 per 10 minutes
    ('legal_hold',         30, 600),   -- place_legal_hold, release_legal_hold: 30 per 10 minutes
    ('audit_destruction',  30, 600)    -- approve / cancel an audit destruction: 30 per 10 minutes
$$;

create function private.enforce_retention_limit(p_action text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_max integer;
  v_window integer;
begin
  if v_uid is null then
    return;
  end if;
  select w.max_hits, w.window_seconds into v_max, v_window from private.retention_write_limits() w where w.action = p_action;
  if v_max is null then
    raise exception 'unknown write limit %', p_action using errcode = 'invalid_parameter_value';
  end if;
  if not public.consume_rate_limit('write.' || p_action, v_uid::text, v_max, v_window) then
    raise exception 'slow down' using errcode = 'PT429',
      hint = 'Too many changes in a short time. Wait a few minutes and try again.';
  end if;
end;
$$;

-- At most this many active legal holds per organization.
create function private.max_active_legal_holds()
returns integer language sql immutable set search_path = '' as $$ select 500 $$;
-- Rows per archive batch (records) and per audit destruction.
create function private.retention_batch_rows()
returns integer language sql immutable set search_path = '' as $$ select 1000 $$;
create function private.retention_audit_batch_rows()
returns integer language sql immutable set search_path = '' as $$ select 20000 $$;
-- After a cancelled audit destruction, no new one is proposed for this long.
create function private.audit_destruction_cooldown()
returns interval language sql immutable set search_path = '' as $$ select interval '30 days' $$;

revoke all on function private.retention_write_limits(), private.enforce_retention_limit(text),
  private.max_active_legal_holds(), private.retention_batch_rows(), private.retention_audit_batch_rows(),
  private.audit_destruction_cooldown()
from public, anon, authenticated, service_role;

-- ===========================================================================
-- The purge token (the narrow bypass; see the header)
-- ===========================================================================
create table private.retention_purge_tokens (
  txid bigint primary key,
  token uuid not null,
  created_at timestamptz not null default now()
);
revoke all on table private.retention_purge_tokens from public, anon, authenticated, service_role;

-- True only inside a purge: rr.retention_purge holds the token written for THIS transaction.
create function private.retention_purge_active()
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v text := current_setting('rr.retention_purge', true);
begin
  if v is null or v !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return false;
  end if;
  return exists (select 1 from private.retention_purge_tokens t
                 where t.txid = pg_catalog.pg_current_xact_id()::text::bigint and t.token = v::uuid);
end;
$$;

create function private.retention_begin_purge()
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_token uuid := gen_random_uuid();
  v_txid bigint := pg_catalog.pg_current_xact_id()::text::bigint;
begin
  delete from private.retention_purge_tokens t where t.created_at < now() - interval '1 day';
  insert into private.retention_purge_tokens (txid, token) values (v_txid, v_token)
  on conflict (txid) do update set token = excluded.token, created_at = now();
  perform set_config('rr.retention_purge', v_token::text, true);
end;
$$;

create function private.retention_end_purge()
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  perform set_config('rr.retention_purge', '', true);
  delete from private.retention_purge_tokens t where t.txid = pg_catalog.pg_current_xact_id()::text::bigint;
end;
$$;

revoke all on function private.retention_purge_active(), private.retention_begin_purge(), private.retention_end_purge()
from public, anon, authenticated, service_role;

-- audit_log: UPDATE, DELETE and TRUNCATE still raise for every role, except a DELETE inside a purge by a
-- role that is not an API role. Same signature as 20261111000400.
create or replace function private.tg_audit_log_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' and current_user::text not in ('anon', 'authenticated', 'service_role') then
    if private.retention_purge_active() then
      return old;
    end if;
  end if;
  raise exception 'audit_log is append-only (% blocked)', tg_op using errcode = 'insufficient_privilege';
end;
$$;
revoke all on function private.tg_audit_log_append_only() from public, anon, authenticated;

-- Append-only children: a DELETE inside a purge passes (it is the purge of their parent, or of the
-- append-only record itself). Same signature and behaviour as 20261112000600 otherwise.
create or replace function private.tg_append_only()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_parent_exists boolean;
begin
  if tg_op = 'DELETE' and private.retention_purge_active() then
    return old;
  end if;
  if tg_op = 'DELETE' and tg_nargs >= 2 then
    execute format('select exists (select 1 from %s x where x.id = $1)', tg_argv[0]::regclass)
      into v_parent_exists using (to_jsonb(old) ->> tg_argv[1])::uuid;
    if not v_parent_exists then
      return old;
    end if;
  end if;
  raise exception '% is append-only (% blocked)', tg_table_name, tg_op using errcode = 'insufficient_privilege';
end;
$$;
revoke all on function private.tg_append_only() from public, anon, authenticated;

-- zz_audit: a DELETE inside a purge writes no row (the purge writes one summary row per batch). Same
-- signature and body as 20261111000400 otherwise.
create or replace function private.tg_audit_row()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old jsonb := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  v_new jsonb := case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end;
  v_row jsonb := coalesce(v_new, v_old);
  v_pk text := coalesce(tg_argv[0], 'id');
  v_changed text[];
  v_org uuid;
  v_loc uuid;
  v_uid uuid := auth.uid();
  v_role text := current_setting('role', true);
  v_col text;
  i integer;
begin
  if tg_op = 'DELETE' and private.retention_purge_active() then
    return null;
  end if;
  if tg_op = 'UPDATE' then
    select array_agg(n.key order by n.key) into v_changed
    from jsonb_each(v_new) n
    where n.key <> 'updated_at' and n.value is distinct from (v_old -> n.key);
    if v_changed is null then
      return null; -- no-op update: nothing to record
    end if;
  end if;

  -- Redact listed columns (keep nulls as null so "was it set" stays visible).
  if tg_nargs > 1 then
    for i in 1 .. tg_nargs - 1 loop
      v_col := tg_argv[i];
      if v_old ? v_col and v_old -> v_col <> 'null'::jsonb then
        v_old := jsonb_set(v_old, array[v_col], '"[redacted]"'::jsonb);
      end if;
      if v_new ? v_col and v_new -> v_col <> 'null'::jsonb then
        v_new := jsonb_set(v_new, array[v_col], '"[redacted]"'::jsonb);
      end if;
    end loop;
  end if;

  if tg_table_schema = 'public' and tg_table_name = 'organizations' then
    v_org := (v_row ->> 'id')::uuid;
  else
    v_org := (v_row ->> 'organization_id')::uuid;
  end if;
  if tg_table_schema = 'public' and tg_table_name = 'locations' then
    v_loc := (v_row ->> 'id')::uuid;
  else
    v_loc := (v_row ->> 'location_id')::uuid;
  end if;

  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;

  insert into public.audit_log (
    organization_id, location_id, actor_user_id, actor_person_id, actor_role,
    action, table_schema, table_name, row_id, old_row, new_row, changed_columns)
  values (
    v_org, v_loc, v_uid,
    case when v_uid is not null and v_org is not null then
      (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = v_org)
    end,
    v_role,
    lower(tg_op), tg_table_schema, tg_table_name, v_row ->> v_pk,
    v_old, v_new, v_changed);
  return null;
end;
$$;
revoke all on function private.tg_audit_row() from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- retention_settings ----------------------------------------------------------------
create table public.retention_settings (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid,                        -- null = the organization's setting
  record_type text not null references private.retention_registry (record_type),
  keep_days integer not null check (keep_days = 0 or keep_days between 1 and 36500),  -- 0 = forever
  auto_purge boolean not null default false,
  updated_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  constraint retention_settings_one unique nulls not distinct (organization_id, location_id, record_type),
  foreign key (location_id, organization_id) references public.locations (id, organization_id) on delete cascade,
  foreign key (updated_by_person_id, organization_id) references public.people (id, organization_id)
);
create index retention_settings_location_idx on public.retention_settings (location_id, organization_id) where location_id is not null;
create index retention_settings_type_idx on public.retention_settings (record_type);
create index retention_settings_updated_by_idx on public.retention_settings (updated_by_person_id, organization_id)
  where updated_by_person_id is not null;

-- legal_holds -----------------------------------------------------------------------
create table public.legal_holds (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid,                        -- null = every location of the organization
  scope text not null check (scope in ('record', 'range')),
  record_type text references private.retention_registry (record_type),  -- range: null = every type
  record_id text check (record_id is null or record_id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'),
  from_date date,
  until_date date,
  covers_from timestamptz,                 -- range: from_date 00:00 in the location's (or organization's) time zone
  covers_until timestamptz,                -- range: the day after until_date, 00:00 (exclusive)
  reason text not null check (char_length(btrim(reason)) between 3 and 1000),
  placed_by_person_id uuid not null,
  placed_at timestamptz not null default now(),
  released_by_person_id uuid,
  released_at timestamptz,
  release_reason text check (release_reason is null or char_length(btrim(release_reason)) between 3 and 1000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  constraint legal_holds_record check (scope <> 'record' or (record_type is not null and record_id is not null
                                       and from_date is null and until_date is null and covers_from is null and covers_until is null)),
  constraint legal_holds_range check (scope <> 'range' or (record_id is null and from_date is not null and until_date is not null
                                      and from_date <= until_date and covers_from is not null and covers_until > covers_from)),
  constraint legal_holds_released check ((released_at is null) = (released_by_person_id is null)
                                         and (released_at is null) = (release_reason is null)),
  foreign key (location_id, organization_id) references public.locations (id, organization_id) on delete cascade,
  foreign key (placed_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (released_by_person_id, organization_id) references public.people (id, organization_id)
);
create index legal_holds_active_idx on public.legal_holds (organization_id, record_type, record_id) where released_at is null;
create index legal_holds_location_idx on public.legal_holds (location_id, organization_id) where location_id is not null;
create index legal_holds_type_idx on public.legal_holds (record_type) where record_type is not null;
create index legal_holds_placed_by_idx on public.legal_holds (placed_by_person_id, organization_id);
create index legal_holds_released_by_idx on public.legal_holds (released_by_person_id, organization_id)
  where released_by_person_id is not null;

-- private.retention_archives ------------------------------------------------------
create table private.retention_archives (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid references public.locations (id) on delete cascade,  -- null: organization-wide rows
  record_type text not null references private.retention_registry (record_type),
  -- module: the record type's module admin; restricted: accidents admin (audit rows: also audit_log admin);
  -- sealed: audit rows of person-private tables and message events, which nobody downloads or lists.
  access text not null check (access in ('module', 'restricted', 'sealed')),
  month date not null check (month = date_trunc('month', month)::date),   -- UTC month of covers_from
  covers_from timestamptz not null,
  covers_until timestamptz not null check (covers_until >= covers_from),
  row_count integer not null check (row_count > 0),
  byte_size integer not null check (byte_size > 0),
  sha256 text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  csv text not null,
  created_at timestamptz not null default now()
);
create index retention_archives_org_idx on private.retention_archives (organization_id, record_type, month);
create index retention_archives_location_idx on private.retention_archives (location_id) where location_id is not null;
revoke all on table private.retention_archives from public, anon, authenticated, service_role;

-- private.retention_archive_state -------------------------------------------------
create table private.retention_archive_state (
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid references public.locations (id) on delete cascade,
  record_type text not null references private.retention_registry (record_type),
  archived_until timestamptz,              -- the newest record time in any archive (the watermark)
  last_run_at timestamptz,
  last_purged_at timestamptz,
  last_purged_count integer not null default 0,
  constraint retention_archive_state_one unique nulls not distinct (organization_id, location_id, record_type)
);
revoke all on table private.retention_archive_state from public, anon, authenticated, service_role;

-- private.retention_kept_rows ------------------------------------------------------
create table private.retention_kept_rows (
  record_type text not null references private.retention_registry (record_type),
  row_id text not null,
  organization_id uuid not null references public.organizations (id) on delete cascade,
  archive_id uuid not null references private.retention_archives (id) on delete cascade,
  row_sha256 text not null,
  primary key (record_type, row_id)
);
create index retention_kept_rows_org_idx on private.retention_kept_rows (organization_id);
create index retention_kept_rows_archive_idx on private.retention_kept_rows (archive_id);
revoke all on table private.retention_kept_rows from public, anon, authenticated, service_role;

-- audit_destructions ----------------------------------------------------------------
create table public.audit_destructions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'destroyed', 'cancelled')),
  covers_from timestamptz not null,
  covers_until timestamptz not null check (covers_until >= covers_from),
  row_count integer not null check (row_count > 0),
  archive_ids uuid[] not null,             -- private.retention_archives of these rows
  requested_at timestamptz not null default now(),
  first_approved_by_person_id uuid,
  first_approved_at timestamptz,
  second_approved_by_person_id uuid,
  second_approved_at timestamptz,
  cancelled_by_person_id uuid,
  cancelled_at timestamptz,
  destroyed_at timestamptz,
  destroyed_count integer check (destroyed_count is null or destroyed_count >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  constraint audit_destructions_first check ((first_approved_at is null) = (first_approved_by_person_id is null)),
  constraint audit_destructions_second check ((second_approved_at is null) = (second_approved_by_person_id is null)
                                              and (second_approved_at is null or first_approved_at is not null)),
  constraint audit_destructions_two_people check (second_approved_by_person_id is null
                                                  or second_approved_by_person_id <> first_approved_by_person_id),
  constraint audit_destructions_destroyed check ((status = 'destroyed') = (destroyed_at is not null)
                                                 and (status = 'destroyed') = (second_approved_at is not null)
                                                 and (status = 'destroyed') = (destroyed_count is not null)),
  constraint audit_destructions_cancelled check ((status = 'cancelled') = (cancelled_at is not null)
                                                 and (cancelled_at is null) = (cancelled_by_person_id is null)),
  foreign key (first_approved_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (second_approved_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (cancelled_by_person_id, organization_id) references public.people (id, organization_id)
);
-- At most one pending destruction per organization.
create unique index audit_destructions_one_pending on public.audit_destructions (organization_id) where status = 'pending';
create index audit_destructions_org_idx on public.audit_destructions (organization_id, requested_at desc);
create index audit_destructions_first_idx on public.audit_destructions (first_approved_by_person_id, organization_id)
  where first_approved_by_person_id is not null;
create index audit_destructions_second_idx on public.audit_destructions (second_approved_by_person_id, organization_id)
  where second_approved_by_person_id is not null;
create index audit_destructions_cancelled_idx on public.audit_destructions (cancelled_by_person_id, organization_id)
  where cancelled_by_person_id is not null;

-- The exact audit_log ids of a pending destruction (private: the screen shows counts and dates only).
create table private.audit_destruction_rows (
  destruction_id uuid primary key references public.audit_destructions (id) on delete cascade,
  row_ids bigint[] not null
);
revoke all on table private.audit_destruction_rows from public, anon, authenticated, service_role;

-- No timestamp or date column accepts +/-infinity (000600 rule).
do $$
declare
  r record;
begin
  for r in
    select c.relname, a.attname
    from pg_catalog.pg_attribute a
    join pg_catalog.pg_class c on c.oid = a.attrelid
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
      and c.relname in ('retention_settings', 'legal_holds', 'audit_destructions')
      and a.attnum > 0 and not a.attisdropped
      and a.atttypid in ('timestamptz'::regtype, 'timestamp'::regtype, 'date'::regtype)
    order by c.relname, a.attnum
  loop
    execute format('alter table public.%I add constraint %I check (%I is null or isfinite(%I))',
                   r.relname, left('finite_' || r.attname, 63), r.attname, r.attname);
  end loop;
end;
$$;

-- ===========================================================================
-- Triggers: timestamps, immutable columns, the floor, audit
-- ===========================================================================
create trigger retention_settings_timestamps before insert or update on public.retention_settings
  for each row execute function private.tg_set_timestamps();
create trigger retention_settings_immutable before update on public.retention_settings
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'record_type');
create trigger legal_holds_timestamps before insert or update on public.legal_holds
  for each row execute function private.tg_set_timestamps();
create trigger legal_holds_immutable before update on public.legal_holds
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'scope', 'record_type', 'record_id', 'from_date', 'until_date',
    'covers_from', 'covers_until', 'reason', 'placed_by_person_id', 'placed_at');
create trigger audit_destructions_timestamps before insert or update on public.audit_destructions
  for each row execute function private.tg_set_timestamps();
create trigger audit_destructions_immutable before update on public.audit_destructions
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'covers_from', 'covers_until', 'row_count', 'archive_ids', 'requested_at');

-- The floor, for every role (owner and service_role included): keep_days is 0 (forever) or at least the
-- record type's floor; a fixed-window type takes no setting; the audit log is set for the organization only.
create function private.tg_retention_settings_floor()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_r private.retention_registry%rowtype;
begin
  select * into v_r from private.retention_registry r where r.record_type = new.record_type;
  if not found or not v_r.configurable then
    raise exception 'this record type has a fixed keep period' using errcode = 'check_violation';
  end if;
  if new.keep_days <> 0 and new.keep_days < v_r.floor_days then
    raise exception 'keep % for at least % days', lower(v_r.label), v_r.floor_days using errcode = 'check_violation';
  end if;
  if new.location_id is not null and v_r.location_mode = 'none' then
    raise exception 'this record type is set for the whole organization' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;
revoke all on function private.tg_retention_settings_floor() from public, anon, authenticated, service_role;
create trigger retention_settings_floor before insert or update on public.retention_settings
  for each row execute function private.tg_retention_settings_floor();

-- Reasons are free text (who is suing whom): redacted in the audit log.
do $$
begin
  perform private.enable_audit('public.retention_settings');
  perform private.enable_audit('public.legal_holds', 'id', array['reason', 'release_reason']);
  perform private.enable_audit('public.audit_destructions');
end;
$$;

-- ===========================================================================
-- Holds
-- ===========================================================================
-- Is this row under an active legal hold: a record hold on it, or a range hold of its organization (and
-- location, when the hold has one) whose record type is blank or this one, covering p_ts.
create function private.record_is_held(p_organization_id uuid, p_location_id uuid, p_record_type text,
                                       p_record_id text, p_ts timestamptz)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.legal_holds h
    where h.organization_id = p_organization_id and h.released_at is null
      and (h.location_id is null or h.location_id = p_location_id)
      and ((h.scope = 'record' and h.record_type = p_record_type and h.record_id = p_record_id)
           or (h.scope = 'range' and (h.record_type is null or h.record_type = p_record_type)
               and p_ts >= h.covers_from and p_ts < h.covers_until)))
$$;
revoke all on function private.record_is_held(uuid, uuid, text, text, timestamptz) from public, anon, authenticated, service_role;

-- BEFORE DELETE on every root table: a held row is skipped by a purge (NULL, so a bulk purge keeps going)
-- and refused to anything else; an organization that is being deleted takes its rows with it.
-- tg_argv[0] = the record type (incidents: chosen by kind).
create function private.tg_legal_hold_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row jsonb := to_jsonb(old);
  v_type text := tg_argv[0];
  v_ts_col text;
begin
  if tg_table_name = 'incidents' then
    v_type := case when v_row ->> 'kind' = 'accident' then 'accidents' else 'incidents' end;
  end if;
  select r.ts_column into v_ts_col from private.retention_registry r where r.record_type = v_type;
  if not private.record_is_held((v_row ->> 'organization_id')::uuid, (v_row ->> 'location_id')::uuid, v_type,
                                v_row ->> 'id', (v_row ->> v_ts_col)::timestamptz) then
    return old;
  end if;
  if private.retention_purge_active() then
    return null;
  end if;
  if not exists (select 1 from public.organizations o where o.id = (v_row ->> 'organization_id')::uuid) then
    return old;
  end if;
  raise exception 'this record is under a legal hold' using errcode = 'object_in_use';
end;
$$;
revoke all on function private.tg_legal_hold_guard() from public, anon, authenticated, service_role;

do $$
declare
  r record;
begin
  for r in select distinct on (g.root_table) g.root_table, g.record_type
           from private.retention_registry g where g.archivable order by g.root_table, g.sort_order
  loop
    execute format('create trigger zz_legal_hold before delete on public.%I for each row '
                   'execute function private.tg_legal_hold_guard(%L)', r.root_table, r.record_type);
  end loop;
end;
$$;

-- ===========================================================================
-- Archive helpers
-- ===========================================================================
-- One CSV field (RFC 4180, always quoted), with the spreadsheet formula guard: a value starting with
-- = + - @, a tab or a carriage return gets a leading apostrophe.
create function private.retention_csv_field(p_value text)
returns text
language sql
immutable
set search_path = ''
as $$
  select '"' || replace(case when coalesce(p_value, '') ~ '^[=+@\t\r-]' then '''' || p_value else coalesce(p_value, '') end,
                        '"', '""') || '"'
$$;

create function private.retention_csv_header()
returns text language sql immutable set search_path = '' as $$
  select 'record_type,id,location_id,recorded_at,held,record,related'
$$;

create function private.retention_csv_line(p_type text, p_id text, p_location_id uuid, p_ts timestamptz,
                                           p_held boolean, p_record jsonb, p_related jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select private.retention_csv_field(p_type) || ',' || private.retention_csv_field(p_id) || ','
      || private.retention_csv_field(p_location_id::text) || ','
      || private.retention_csv_field(to_char(p_ts at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')) || ','
      || private.retention_csv_field(case when p_held then 'yes' else 'no' end) || ','
      || private.retention_csv_field(p_record::text) || ',' || private.retention_csv_field(p_related::text)
$$;

-- Store one archive; returns its id.
create function private.retention_write_archive(p_org uuid, p_loc uuid, p_type text, p_access text, p_lines text[],
                                                p_from timestamptz, p_until timestamptz)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_csv text;
  v_id uuid;
begin
  v_csv := private.retention_csv_header() || E'\r\n' || array_to_string(p_lines, E'\r\n') || E'\r\n';
  insert into private.retention_archives (organization_id, location_id, record_type, access, month, covers_from,
                                          covers_until, row_count, byte_size, sha256, csv)
  values (p_org, p_loc, p_type, p_access, date_trunc('month', p_from at time zone 'UTC')::date, p_from, p_until,
          cardinality(p_lines), octet_length(v_csv), encode(sha256(convert_to(v_csv, 'UTF8')), 'hex'), v_csv)
  returning id into v_id;
  return v_id;
end;
$$;

-- One summary audit row per purged batch (action delete, no row id, counts and times only). Rows about
-- accidents carry kind 'accident', so the audit_log policy shows them to accidents admins only; rows about
-- notifications stay hidden like every notifications audit row.
create function private.retention_audit_summary(p_org uuid, p_loc uuid, p_type text, p_table text, p_archived integer,
                                                p_purged integer, p_oldest timestamptz, p_newest timestamptz,
                                                p_archive_ids uuid[], p_extra jsonb default '{}')
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_role text := current_setting('role', true);
begin
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, new_row)
  values (p_org, p_loc, v_uid,
          case when v_uid is not null then
            (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = p_org) end,
          v_role, 'delete', 'public', p_table, null,
          jsonb_build_object('retention', 'purge', 'record_type', p_type, 'archived', p_archived, 'purged', p_purged,
                             'oldest', p_oldest, 'newest', p_newest, 'archive_ids', to_jsonb(coalesce(p_archive_ids, '{}')))
          || case when p_type in ('incidents', 'accidents')
                  then jsonb_build_object('kind', case when p_type = 'accidents' then 'accident' else 'incident' end)
                  else '{}'::jsonb end
          || coalesce(p_extra, '{}'));
end;
$$;

create function private.retention_note_state(p_org uuid, p_loc uuid, p_type text, p_archived_until timestamptz,
                                             p_purged integer)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  insert into private.retention_archive_state as s (organization_id, location_id, record_type, archived_until, last_run_at,
                                                    last_purged_at, last_purged_count)
  values (p_org, p_loc, p_type, p_archived_until, now(), case when p_purged > 0 then now() end, coalesce(p_purged, 0))
  on conflict (organization_id, location_id, record_type) do update
    set archived_until = greatest(s.archived_until, excluded.archived_until),
        last_run_at = now(),
        last_purged_at = case when excluded.last_purged_count > 0 then now() else s.last_purged_at end,
        last_purged_count = case when excluded.last_purged_count > 0 then excluded.last_purged_count else s.last_purged_count end
$$;

-- The keep period and auto purge for a record type at a location (the location's setting, else the
-- organization's, else the default; fixed windows for housekeeping).
create function private.retention_effective(p_org uuid, p_loc uuid, p_type text)
returns table (keep_days integer, auto_purge boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select case when not r.configurable then r.default_days
              else coalesce(ls.keep_days, os.keep_days, r.default_days) end,
         case when not r.configurable then true
              else coalesce(ls.auto_purge, os.auto_purge, false) end
  from private.retention_registry r
  left join public.retention_settings os
    on os.organization_id = p_org and os.location_id is null and os.record_type = r.record_type
  left join public.retention_settings ls
    on p_loc is not null and ls.organization_id = p_org and ls.location_id = p_loc and ls.record_type = r.record_type
  where r.record_type = p_type
$$;

revoke all on function
  private.retention_csv_field(text), private.retention_csv_header(),
  private.retention_csv_line(text, text, uuid, timestamptz, boolean, jsonb, jsonb),
  private.retention_write_archive(uuid, uuid, text, text, text[], timestamptz, timestamptz),
  private.retention_audit_summary(uuid, uuid, text, text, integer, integer, timestamptz, timestamptz, uuid[], jsonb),
  private.retention_note_state(uuid, uuid, text, timestamptz, integer),
  private.retention_effective(uuid, uuid, text)
from public, anon, authenticated, service_role;

-- ===========================================================================
-- The purge
-- ===========================================================================
-- One batch of one record type, organization and location: at most p_limit rows older than p_cutoff from
-- the oldest UTC month that has any, archived (held rows too, once) and then deleted (held rows skipped by
-- the guard) in this transaction. A row is deleted only if this batch archived it or an earlier archive
-- holds exactly what it is now (private.retention_kept_rows), so nothing is purged without an archive.
-- Returns how many rows it looked at (0 = nothing left to do).
create function private.retention_purge_batch(p_org uuid, p_loc uuid, p_type text, p_cutoff timestamptz, p_limit integer)
returns table (considered integer, archived integer, purged integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r private.retention_registry%rowtype;
  v_base text;
  v_month timestamptz;
  v_row record;
  v_hash text;
  v_ids uuid[] := '{}';
  v_lines text[] := '{}';
  v_held_new text[] := '{}';
  v_held_hash text[] := '{}';
  v_from timestamptz;
  v_until timestamptz;
  v_oldest timestamptz;
  v_newest timestamptz;
  v_archive uuid;
  v_purged integer := 0;
  v_n integer := 0;
begin
  select * into v_r from private.retention_registry r where r.record_type = p_type and r.archivable and r.record_type <> 'audit_log';
  if not found then
    raise exception 'unknown record type' using errcode = 'invalid_parameter_value';
  end if;
  v_base := format(
    'x.organization_id = $1 and %s and (%s) and (%s) and not (%s) and x.%I < $3
     and not (private.record_is_held(x.organization_id, x.location_id, %L, x.id::text, x.%I)
              and exists (select 1 from private.retention_kept_rows k where k.record_type = %L and k.row_id = x.id::text))',
    case when v_r.location_mode = 'none' then 'true' else 'x.location_id is not distinct from $2' end,
    v_r.identity_sql, v_r.filter_sql, v_r.blocked_sql, v_r.ts_column, p_type, v_r.ts_column, p_type);

  execute format('select min(x.%I) from public.%I x where %s', v_r.ts_column, v_r.root_table, v_base)
    into v_month using p_org, p_loc, p_cutoff;
  if v_month is null then
    return query select 0, 0, 0;
    return;
  end if;
  v_month := date_trunc('month', v_month at time zone 'UTC') at time zone 'UTC';

  for v_row in execute format(
    'select c.id, c.ts, c.loc, c.held, k.row_sha256 as kept_hash,
            to_jsonb(x) - $5::text[] as rec, %s as related
     from (select x.id, x.%I as ts, x.location_id as loc,
                  private.record_is_held(x.organization_id, x.location_id, %L, x.id::text, x.%I) as held
           from public.%I x
           where %s and x.%I >= $6 and x.%I < least($3, $6 + interval ''1 month'')
           order by x.%I, x.id limit $4) c
     join public.%I x on x.id = c.id
     left join private.retention_kept_rows k on k.record_type = %L and k.row_id = c.id::text
     order by c.ts, c.id',
    v_r.related_sql, v_r.ts_column, p_type, v_r.ts_column, v_r.root_table, v_base, v_r.ts_column, v_r.ts_column,
    v_r.ts_column, v_r.root_table, p_type)
    using p_org, p_loc, p_cutoff, p_limit, v_r.drop_columns, v_month
  loop
    v_n := v_n + 1;
    v_ids := v_ids || v_row.id;
    v_oldest := least(v_oldest, v_row.ts);
    v_newest := greatest(v_newest, v_row.ts);
    v_hash := encode(sha256(convert_to(jsonb_build_object('record', v_row.rec, 'related', v_row.related)::text, 'UTF8')), 'hex');
    if v_row.kept_hash is distinct from v_hash then
      v_lines := v_lines || private.retention_csv_line(p_type, v_row.id::text, v_row.loc, v_row.ts, v_row.held,
                                                       v_row.rec, v_row.related);
      v_from := least(v_from, v_row.ts);
      v_until := greatest(v_until, v_row.ts);
      if v_row.held then
        v_held_new := v_held_new || v_row.id::text;
        v_held_hash := v_held_hash || v_hash;
      end if;
    end if;
  end loop;
  if v_n = 0 then
    return query select 0, 0, 0;
    return;
  end if;

  if cardinality(v_lines) > 0 then
    v_archive := private.retention_write_archive(p_org, case when v_r.location_mode = 'none' then null else p_loc end,
                                                 p_type, v_r.access, v_lines, v_from, v_until);
    insert into private.retention_kept_rows (record_type, row_id, organization_id, archive_id, row_sha256)
    select p_type, u.id, p_org, v_archive, u.h from unnest(v_held_new, v_held_hash) u (id, h)
    on conflict (record_type, row_id) do update set archive_id = excluded.archive_id, row_sha256 = excluded.row_sha256;
  end if;

  perform private.retention_begin_purge();
  if v_r.root_table = 'work_orders' then
    -- A work order and the problem report it came from point at each other: one statement deletes both
    -- (the foreign keys are checked at its end).
    execute 'with r as (delete from public.maintenance_requests m
                        where m.work_order_id = any ($1)
                           or m.id in (select w.source_request_id from public.work_orders w where w.id = any ($1)))
             delete from public.work_orders x where x.id = any ($1)'
      using v_ids;
  else
    execute format('delete from public.%I x where x.id = any ($1)', v_r.root_table) using v_ids;
  end if;
  get diagnostics v_purged = row_count;
  perform private.retention_end_purge();

  execute format('delete from private.retention_kept_rows k where k.record_type = $1 and k.row_id = any ($2)
                  and not exists (select 1 from public.%I x where x.id::text = k.row_id)', v_r.root_table)
    using p_type, (select array_agg(i::text) from unnest(v_ids) i);

  perform private.retention_audit_summary(p_org, case when v_r.location_mode = 'none' then null else p_loc end, p_type,
                                          v_r.root_table, cardinality(v_lines), v_purged, v_oldest, v_newest,
                                          case when v_archive is null then '{}'::uuid[] else array[v_archive] end);
  perform private.retention_note_state(p_org, case when v_r.location_mode = 'none' then null else p_loc end, p_type,
                                       v_until, v_purged);
  return query select v_n, cardinality(v_lines), v_purged;
end;
$$;

-- Housekeeping (notifications, done and dead outbox events): at most p_limit rows older than the fixed
-- window, deleted without an archive, one summary audit row per batch.
create function private.retention_purge_housekeeping(p_org uuid, p_type text, p_cutoff timestamptz, p_limit integer)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r private.retention_registry%rowtype;
  v_ids uuid[];
  v_oldest timestamptz;
  v_newest timestamptz;
  v_n integer;
begin
  select * into v_r from private.retention_registry r where r.record_type = p_type and not r.archivable;
  if not found then
    raise exception 'unknown record type' using errcode = 'invalid_parameter_value';
  end if;
  execute format('select array_agg(c.id), min(c.ts), max(c.ts) from (
                    select x.id, x.%I as ts from public.%I x
                    where x.organization_id = $1 and (%s) and (%s) and x.%I < $2
                    order by x.%I, x.id limit $3) c',
                 v_r.ts_column, v_r.root_table, v_r.identity_sql, v_r.filter_sql, v_r.ts_column, v_r.ts_column)
    into v_ids, v_oldest, v_newest using p_org, p_cutoff, p_limit;
  if v_ids is null then
    return 0;
  end if;
  perform private.retention_begin_purge();
  execute format('delete from public.%I x where x.id = any ($1)', v_r.root_table) using v_ids;
  get diagnostics v_n = row_count;
  perform private.retention_end_purge();
  perform private.retention_audit_summary(p_org, null, p_type, v_r.root_table, 0, v_n, v_oldest, v_newest, '{}');
  perform private.retention_note_state(p_org, null, p_type, null, v_n);
  return cardinality(v_ids);
end;
$$;

-- The archive class of one audit row: sealed (person-private tables, message events: nobody downloads it),
-- restricted (an accident's report, people, history and photos, or a report that no longer exists), or
-- module (audit_log admins).
create function private.retention_audit_access(p_schema text, p_table text, p_new jsonb, p_old jsonb)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_id text;
begin
  if p_schema = 'public' and (p_table = any (private.audit_hidden_tables())
                              or (p_table = 'outbox_events'
                                  and private.outbox_type_is_private(coalesce(p_new ->> 'type', p_old ->> 'type')))) then
    return 'sealed';
  end if;
  if p_schema = 'public' and p_table in ('incidents', 'incident_history', 'incident_parties', 'incident_photos') then
    if p_table = 'incidents' then
      v_kind := coalesce(p_new ->> 'kind', p_old ->> 'kind');
    else
      v_id := coalesce(p_new ->> 'incident_id', p_old ->> 'incident_id');
      if v_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        select i.kind into v_kind from public.incidents i where i.id = v_id::uuid;
      end if;
    end if;
    if v_kind is distinct from 'incident' then
      return 'restricted';
    end if;
  end if;
  return 'module';
end;
$$;

-- The audit log: archive at most p_limit expired rows of the oldest UTC month that has any (held rows are
-- left out: they stay until released), and propose their destruction. Nothing is deleted here. Returns the
-- rows proposed (0 when one is already pending, one was cancelled in the last 30 days, or none expired).
create function private.retention_queue_audit(p_org uuid, p_cutoff timestamptz, p_limit integer)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_month timestamptz;
  v_row record;
  v_ids bigint[] := '{}';
  v_lines jsonb := '{}';
  v_from jsonb := '{}';
  v_until jsonb := '{}';
  v_access text;
  v_archives uuid[] := '{}';
  v_min timestamptz;
  v_max timestamptz;
  v_dest uuid;
  k text;
begin
  if exists (select 1 from public.audit_destructions d where d.organization_id = p_org and d.status = 'pending')
     or exists (select 1 from public.audit_destructions d where d.organization_id = p_org and d.status = 'cancelled'
                and d.cancelled_at > now() - private.audit_destruction_cooldown()) then
    return 0;
  end if;
  select min(a.occurred_at) into v_month from public.audit_log a
  where a.organization_id = p_org and a.occurred_at < p_cutoff
    and not private.record_is_held(a.organization_id, a.location_id, 'audit_log', a.id::text, a.occurred_at);
  if v_month is null then
    return 0;
  end if;
  v_month := date_trunc('month', v_month at time zone 'UTC') at time zone 'UTC';
  for v_row in
    select a.* from public.audit_log a
    where a.organization_id = p_org and a.occurred_at >= v_month
      and a.occurred_at < least(p_cutoff, v_month + interval '1 month')
      and not private.record_is_held(a.organization_id, a.location_id, 'audit_log', a.id::text, a.occurred_at)
    order by a.occurred_at, a.id
    limit p_limit
  loop
    v_access := private.retention_audit_access(v_row.table_schema, v_row.table_name, v_row.new_row, v_row.old_row);
    v_ids := v_ids || v_row.id;
    v_min := least(v_min, v_row.occurred_at);
    v_max := greatest(v_max, v_row.occurred_at);
    v_lines := jsonb_set(v_lines, array[v_access],
                         coalesce(v_lines -> v_access, '[]'::jsonb)
                         || to_jsonb(private.retention_csv_line('audit_log', v_row.id::text, v_row.location_id,
                                                                v_row.occurred_at, false, to_jsonb(v_row), '{}'::jsonb)));
    v_from := jsonb_set(v_from, array[v_access], to_jsonb(least((v_from ->> v_access)::timestamptz, v_row.occurred_at)));
    v_until := jsonb_set(v_until, array[v_access], to_jsonb(greatest((v_until ->> v_access)::timestamptz, v_row.occurred_at)));
  end loop;
  if cardinality(v_ids) = 0 then
    return 0;
  end if;
  for k in select jsonb_object_keys(v_lines) order by 1 loop
    v_archives := v_archives || private.retention_write_archive(
      p_org, null, 'audit_log', k, array(select jsonb_array_elements_text(v_lines -> k)),
      (v_from ->> k)::timestamptz, (v_until ->> k)::timestamptz);
  end loop;
  insert into public.audit_destructions (organization_id, covers_from, covers_until, row_count, archive_ids)
  values (p_org, v_min, v_max, cardinality(v_ids), v_archives)
  returning id into v_dest;
  insert into private.audit_destruction_rows (destruction_id, row_ids) values (v_dest, v_ids);
  perform private.retention_note_state(p_org, null, 'audit_log', v_max, 0);
  return cardinality(v_ids);
end;
$$;

-- Destroy the rows of an approved destruction (rows placed under a hold since are skipped by the guard).
create function private.retention_destroy_audit(p_destruction_id uuid)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_d public.audit_destructions%rowtype;
  v_ids bigint[];
  v_n integer;
begin
  select * into v_d from public.audit_destructions d where d.id = p_destruction_id;
  select r.row_ids into v_ids from private.audit_destruction_rows r where r.destruction_id = p_destruction_id;
  perform private.retention_begin_purge();
  delete from public.audit_log a where a.id = any (coalesce(v_ids, '{}')) and a.organization_id = v_d.organization_id;
  get diagnostics v_n = row_count;
  perform private.retention_end_purge();
  delete from private.audit_destruction_rows r where r.destruction_id = p_destruction_id;
  update public.audit_destructions set status = 'destroyed', destroyed_at = now(), destroyed_count = v_n
  where id = p_destruction_id;
  perform private.retention_audit_summary(v_d.organization_id, null, 'audit_log', 'audit_log', 0, v_n, v_d.covers_from,
                                          v_d.covers_until, v_d.archive_ids, jsonb_build_object('destruction_id', v_d.id));
  perform private.retention_note_state(v_d.organization_id, null, 'audit_log', null, v_n);
  return v_n;
end;
$$;

-- One run of the retention job: every record type, organization and location in turn, in batches, until
-- p_max_rows rows were looked at or p_max_seconds passed. Idempotent and resumable: a second run right
-- after the first finds nothing to do.
create function private.run_retention(p_max_rows integer default 20000, p_max_seconds integer default 20)
returns table (batches integer, archived integer, purged integer, queued integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_start timestamptz := clock_timestamp();
  v_r private.retention_registry%rowtype;
  v_org uuid;
  v_loc uuid;
  v_keep integer;
  v_auto boolean;
  v_cutoff timestamptz;
  v_b record;
  v_n integer;
  v_seen integer := 0;
  v_batches integer := 0;
  v_archived integer := 0;
  v_purged integer := 0;
  v_queued integer := 0;
begin
  if p_max_rows is null or p_max_rows not between 1 and 100000 or p_max_seconds is null or p_max_seconds not between 1 and 50 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  <<types>>
  for v_r in select * from private.retention_registry r order by r.sort_order loop
    for v_org in select o.id from public.organizations o order by o.id loop
      if v_r.record_type = 'audit_log' then
        select e.keep_days into v_keep from private.retention_effective(v_org, null, 'audit_log') e;
        if v_keep > 0 then
          v_n := private.retention_queue_audit(v_org, now() - make_interval(days => v_keep),
                                               least(private.retention_audit_batch_rows(), greatest(p_max_rows - v_seen, 1)));
          v_queued := v_queued + v_n;
          v_seen := v_seen + v_n;
        end if;
        continue;
      end if;
      for v_loc in
        select l.id from public.locations l where l.organization_id = v_org and v_r.location_mode <> 'none'
        union all
        select null::uuid where v_r.location_mode in ('optional', 'none')
      loop
        select e.keep_days, e.auto_purge into v_keep, v_auto from private.retention_effective(v_org, v_loc, v_r.record_type) e;
        if v_keep = 0 or not v_auto then
          continue;
        end if;
        v_cutoff := now() - make_interval(days => v_keep);
        loop
          exit types when v_seen >= p_max_rows or clock_timestamp() > v_start + make_interval(secs => p_max_seconds);
          if v_r.archivable then
            select * into v_b from private.retention_purge_batch(v_org, v_loc, v_r.record_type, v_cutoff,
                                                                 least(private.retention_batch_rows(), p_max_rows - v_seen));
            exit when v_b.considered = 0;
            v_seen := v_seen + v_b.considered;
            v_archived := v_archived + v_b.archived;
            v_purged := v_purged + v_b.purged;
            v_batches := v_batches + 1;
            -- A batch that removed nothing and archived nothing new would repeat itself.
            exit when v_b.purged = 0 and v_b.archived = 0;
          else
            v_n := private.retention_purge_housekeeping(v_org, v_r.record_type, v_cutoff,
                                                        least(private.retention_batch_rows(), p_max_rows - v_seen));
            exit when v_n = 0;
            v_seen := v_seen + v_n;
            v_purged := v_purged + v_n;
            v_batches := v_batches + 1;
          end if;
        end loop;
      end loop;
    end loop;
  end loop;
  return query select v_batches, v_archived, v_purged, v_queued;
end;
$$;

revoke all on function
  private.retention_purge_batch(uuid, uuid, text, timestamptz, integer),
  private.retention_purge_housekeeping(uuid, text, timestamptz, integer),
  private.retention_audit_access(text, text, jsonb, jsonb),
  private.retention_queue_audit(uuid, timestamptz, integer),
  private.retention_destroy_audit(uuid),
  private.run_retention(integer, integer)
from public, anon, authenticated, service_role;

-- The job's entry point (the retention cron route, the server key only).
create function public.worker_run_retention(p_max_rows integer default 20000, p_max_seconds integer default 20)
returns table (batches integer, archived integer, purged integer, queued integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  perform private.assert_service_caller();
  return query select * from private.run_retention(p_max_rows, p_max_seconds);
end;
$$;
revoke all on function public.worker_run_retention(integer, integer) from public, anon, authenticated;
grant execute on function public.worker_run_retention(integer, integer) to service_role;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.retention_settings enable row level security;
alter table public.legal_holds enable row level security;
alter table public.audit_destructions enable row level security;

create policy retention_settings_select on public.retention_settings for select to authenticated
  using ((select public.is_platform_admin())
         or organization_id in (select private.permitted_org_ids('audit_log', 'admin')));
create policy legal_holds_select on public.legal_holds for select to authenticated
  using ((select public.is_platform_admin())
         or organization_id in (select private.permitted_org_ids('audit_log', 'admin'))
         or location_id in (select private.permitted_location_ids('audit_log', 'admin')));
create policy audit_destructions_select on public.audit_destructions for select to authenticated
  using ((select public.is_platform_admin())
         or organization_id in (select private.permitted_org_ids('audit_log', 'admin')));

revoke all on table public.retention_settings, public.legal_holds, public.audit_destructions
from public, anon, authenticated, service_role;
grant select on table public.retention_settings, public.legal_holds, public.audit_destructions to authenticated;

-- ===========================================================================
-- RPCs: settings, overview, archives
-- ===========================================================================
create function private.is_retention_admin(p_org uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(public.has_permission(p_org, null, 'audit_log', 'admin'), false)
$$;
revoke all on function private.is_retention_admin(uuid) from public, anon, authenticated, service_role;

-- Set an organization's (or one location's) keep period and auto purge for a record type. p_keep_days
-- null removes the setting (back to the organization's, or the default). Organization admins only.
-- Refusals: 42501 not allowed; 22023 unknown type or location; 23514 below the floor / fixed window.
create function public.set_retention_setting(p_organization_id uuid, p_location_id uuid, p_record_type text,
                                             p_keep_days integer, p_auto_purge boolean)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_me uuid;
  v_id uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_organization_id is null or not private.is_retention_admin(p_organization_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(p_organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from private.retention_registry r where r.record_type = p_record_type) then
    raise exception 'unknown record type' using errcode = 'invalid_parameter_value';
  end if;
  if p_location_id is not null
     and not exists (select 1 from public.locations l where l.id = p_location_id and l.organization_id = p_organization_id) then
    raise exception 'unknown location' using errcode = 'invalid_parameter_value';
  end if;
  perform private.enforce_retention_limit('retention_config');
  if p_keep_days is null then
    delete from public.retention_settings s
    where s.organization_id = p_organization_id and s.location_id is not distinct from p_location_id
      and s.record_type = p_record_type;
    return null;
  end if;
  insert into public.retention_settings as s (organization_id, location_id, record_type, keep_days, auto_purge,
                                              updated_by_person_id)
  values (p_organization_id, p_location_id, p_record_type, p_keep_days, coalesce(p_auto_purge, false), v_me)
  on conflict (organization_id, location_id, record_type) do update
    set keep_days = excluded.keep_days, auto_purge = excluded.auto_purge, updated_by_person_id = excluded.updated_by_person_id
  returning s.id into v_id;
  return v_id;
end;
$$;

-- Every record type with the organization's keep period, auto purge and the last purge. Organization
-- admins only (42501 otherwise).
create function public.retention_overview(p_organization_id uuid)
returns table (record_type text, label text, module_key text, floor_days integer, default_days integer,
               keep_days integer, auto_purge boolean, configurable boolean, archivable boolean,
               archived_until timestamptz, last_run_at timestamptz, last_purged_at timestamptz,
               purged_last_time integer, archive_count bigint, sort_order integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if (select auth.uid()) is null or p_organization_id is null or not private.is_retention_admin(p_organization_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return query
  select r.record_type, r.label, r.module_key, r.floor_days, r.default_days, e.keep_days, e.auto_purge,
         r.configurable, r.archivable,
         (select max(s.archived_until) from private.retention_archive_state s
          where s.organization_id = p_organization_id and s.record_type = r.record_type),
         (select max(s.last_run_at) from private.retention_archive_state s
          where s.organization_id = p_organization_id and s.record_type = r.record_type),
         (select max(s.last_purged_at) from private.retention_archive_state s
          where s.organization_id = p_organization_id and s.record_type = r.record_type),
         (select coalesce(sum(s.last_purged_count), 0)::integer from private.retention_archive_state s
          where s.organization_id = p_organization_id and s.record_type = r.record_type
            and s.last_purged_at = (select max(s2.last_purged_at) from private.retention_archive_state s2
                                    where s2.organization_id = p_organization_id and s2.record_type = r.record_type)),
         (select count(*) from private.retention_archives a
          where a.organization_id = p_organization_id and a.record_type = r.record_type and a.access <> 'sealed'),
         r.sort_order
  from private.retention_registry r
  cross join lateral private.retention_effective(p_organization_id, null, r.record_type) e
  order by r.sort_order;
end;
$$;

-- May the caller download this archive (sealed: never).
create function private.can_download_archive(p_org uuid, p_loc uuid, p_type text, p_access text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(case
    when p_access = 'sealed' then false
    when p_type = 'audit_log' then
      public.has_permission(p_org, null, 'audit_log', 'admin')
      and (p_access = 'module' or public.has_permission(p_org, null, 'accidents', 'admin'))
    when p_access = 'restricted' then public.has_permission(p_org, p_loc, 'accidents', 'admin')
    else public.has_permission(p_org, p_loc, (select r.module_key from private.retention_registry r where r.record_type = p_type), 'admin')
  end, false)
$$;
revoke all on function private.can_download_archive(uuid, uuid, text, text) from public, anon, authenticated, service_role;

-- The archives of an organization, newest first (never a sealed one), with whether the caller may
-- download each. Organization admins only.
create function public.list_retention_archives(p_organization_id uuid, p_record_type text default null,
                                               p_limit integer default 100)
returns table (id uuid, record_type text, label text, location_id uuid, location_name text, access text,
               month date, covers_from timestamptz, covers_until timestamptz, row_count integer, byte_size integer,
               sha256 text, created_at timestamptz, can_download boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if (select auth.uid()) is null or p_organization_id is null or not private.is_retention_admin(p_organization_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_limit is null or p_limit not between 1 and 500 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  return query
  select a.id, a.record_type, r.label, a.location_id, l.name, a.access, a.month, a.covers_from, a.covers_until,
         a.row_count, a.byte_size, a.sha256, a.created_at,
         private.can_download_archive(a.organization_id, a.location_id, a.record_type, a.access)
  from private.retention_archives a
  join private.retention_registry r on r.record_type = a.record_type
  left join public.locations l on l.id = a.location_id
  where a.organization_id = p_organization_id and a.access <> 'sealed'
    and (p_record_type is null or a.record_type = p_record_type)
  order by a.created_at desc, a.id
  limit p_limit;
end;
$$;

-- Download one archive's CSV. The record type's module admin (at the archive's location, or the
-- organization); an accidents archive only for an accidents admin; an audit log archive for an
-- organization-scope audit_log admin (its accident rows: also an accidents admin); a sealed archive for
-- nobody. Every download writes an audit_log 'view' row (who, when, which archive; no value). Refusals:
-- 42501 (unknown archive too); PT429.
create function public.download_retention_archive(p_archive_id uuid)
returns table (file_name text, csv text, sha256 text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_uid uuid := (select auth.uid());
  v_a private.retention_archives%rowtype;
  v_role text := current_setting('role', true);
begin
  if v_uid is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_a from private.retention_archives a where a.id = p_archive_id;
  if not found or not private.can_download_archive(v_a.organization_id, v_a.location_id, v_a.record_type, v_a.access) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_retention_limit('retention_download');
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, new_row)
  values (v_a.organization_id, v_a.location_id, v_uid,
          (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = v_a.organization_id),
          v_role, 'view', 'private', 'retention_archives', v_a.id::text,
          jsonb_build_object('record_type', v_a.record_type, 'access', v_a.access, 'downloaded', 'csv',
                             'row_count', v_a.row_count));
  return query select v_a.record_type || '-' || to_char(v_a.month, 'YYYY-MM') || '-' || left(v_a.id::text, 8) || '.csv',
                      v_a.csv, v_a.sha256;
end;
$$;

-- ===========================================================================
-- RPCs: audit log destruction (two organization admins)
-- ===========================================================================
-- Approve a pending destruction. The first approval is recorded ('approved'); a second approval by a
-- different organization admin destroys the rows at once ('destroyed'). Refusals: 42501 not allowed;
-- 22023 "this destruction is no longer pending" / "a second admin must approve"; PT429.
create function public.approve_audit_destruction(p_destruction_id uuid)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_d public.audit_destructions%rowtype;
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_d from public.audit_destructions d where d.id = p_destruction_id for update;
  if not found or not private.is_retention_admin(v_d.organization_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_d.organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_d.status <> 'pending' then
    raise exception 'this destruction is no longer pending' using errcode = 'invalid_parameter_value';
  end if;
  if v_d.first_approved_by_person_id = v_me then
    raise exception 'a second admin must approve' using errcode = 'invalid_parameter_value';
  end if;
  perform private.enforce_retention_limit('audit_destruction');
  if v_d.first_approved_by_person_id is null then
    update public.audit_destructions set first_approved_by_person_id = v_me, first_approved_at = now()
    where id = v_d.id;
    return 'approved';
  end if;
  update public.audit_destructions set second_approved_by_person_id = v_me, second_approved_at = now(),
                                       status = 'destroyed', destroyed_at = now(), destroyed_count = 0
  where id = v_d.id;
  perform private.retention_destroy_audit(v_d.id);
  return 'destroyed';
end;
$$;

-- Cancel a pending destruction (any organization admin). The archive stays; no new destruction is
-- proposed for 30 days. Refusals: 42501; 22023 "this destruction is no longer pending"; PT429.
create function public.cancel_audit_destruction(p_destruction_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_d public.audit_destructions%rowtype;
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_d from public.audit_destructions d where d.id = p_destruction_id for update;
  if not found or not private.is_retention_admin(v_d.organization_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_d.organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_d.status <> 'pending' then
    raise exception 'this destruction is no longer pending' using errcode = 'invalid_parameter_value';
  end if;
  perform private.enforce_retention_limit('audit_destruction');
  update public.audit_destructions set status = 'cancelled', cancelled_at = now(), cancelled_by_person_id = v_me
  where id = v_d.id;
  delete from private.audit_destruction_rows r where r.destruction_id = v_d.id;
end;
$$;

-- ===========================================================================
-- RPCs: legal holds
-- ===========================================================================
create function private.can_manage_holds(p_org uuid, p_loc uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(public.has_permission(p_org, null, 'audit_log', 'admin')
                  or (p_loc is not null and public.has_permission(p_org, p_loc, 'audit_log', 'admin')), false)
$$;
revoke all on function private.can_manage_holds(uuid, uuid) from public, anon, authenticated, service_role;

-- Place a legal hold. One record: p_record_type and p_record_id (the hold takes the record's location);
-- the caller also needs view on the record's module ("record not found" for a missing record and for one
-- the caller cannot see). A date range: p_from_date and p_until_date (days in the location's time zone, or
-- the organization's), an optional record type (null = every type) and an optional location. Audit log
-- rows are held by date range only. audit_log admin at organization scope or at the location. Refusals:
-- 42501; P0002 record not found; 22023 bad input / "an organization can have at most 500 active legal
-- holds"; PT429.
create function public.place_legal_hold(p_organization_id uuid, p_location_id uuid, p_record_type text, p_record_id text,
                                        p_from_date date, p_until_date date, p_reason text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_me uuid;
  v_r private.retention_registry%rowtype;
  v_loc uuid := p_location_id;
  v_rec_org uuid;
  v_rec_loc uuid;
  v_tz text;
  v_id uuid;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_organization_id is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_loc is not null
     and not exists (select 1 from public.locations l where l.id = v_loc and l.organization_id = p_organization_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if char_length(v_reason) not between 3 and 1000 then
    raise exception 'a reason of 3 to 1000 characters is required' using errcode = 'invalid_parameter_value';
  end if;
  if p_record_type is not null then
    select * into v_r from private.retention_registry r where r.record_type = p_record_type and r.archivable;
    if not found then
      raise exception 'unknown record type' using errcode = 'invalid_parameter_value';
    end if;
  end if;

  if p_record_id is not null then
    -- One record.
    if p_record_type is null or p_record_type = 'audit_log' or p_from_date is not null or p_until_date is not null then
      raise exception 'a record hold needs a record type and a record, and no dates' using errcode = 'invalid_parameter_value';
    end if;
    if p_record_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      raise exception 'record not found' using errcode = 'no_data_found';
    end if;
    execute format('select x.organization_id, x.location_id from public.%I x where x.id = $1::uuid and x.organization_id = $2 and (%s)',
                   v_r.root_table, v_r.identity_sql)
      into v_rec_org, v_rec_loc using p_record_id, p_organization_id;
    if v_rec_org is null
       or (v_loc is not null and v_rec_loc is distinct from v_loc)
       or not coalesce(public.has_permission(p_organization_id, v_rec_loc, v_r.module_key, 'view'), false) then
      raise exception 'record not found' using errcode = 'no_data_found';
    end if;
    v_loc := v_rec_loc;
    if not private.can_manage_holds(p_organization_id, v_loc) then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  else
    -- A date range.
    if p_from_date is null or p_until_date is null or p_from_date > p_until_date
       or not isfinite(p_from_date) or not isfinite(p_until_date) then
      raise exception 'choose a first and a last day' using errcode = 'invalid_parameter_value';
    end if;
    if not private.can_manage_holds(p_organization_id, v_loc) then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;

  v_me := public.current_person_id(p_organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_retention_limit('legal_hold');
  perform 1 from public.organizations o where o.id = p_organization_id for update;
  if (select count(*) from public.legal_holds h where h.organization_id = p_organization_id and h.released_at is null)
     >= private.max_active_legal_holds() then
    raise exception 'an organization can have at most % active legal holds', private.max_active_legal_holds()
      using errcode = 'invalid_parameter_value';
  end if;

  if p_record_id is not null then
    insert into public.legal_holds (organization_id, location_id, scope, record_type, record_id, reason, placed_by_person_id)
    values (p_organization_id, v_loc, 'record', p_record_type, p_record_id, v_reason, v_me)
    returning id into v_id;
  else
    select coalesce((select l.timezone from public.locations l where l.id = v_loc),
                    (select s.default_timezone from public.organization_settings s where s.organization_id = p_organization_id),
                    'UTC') into v_tz;
    insert into public.legal_holds (organization_id, location_id, scope, record_type, from_date, until_date,
                                    covers_from, covers_until, reason, placed_by_person_id)
    values (p_organization_id, v_loc, 'range', p_record_type, p_from_date, p_until_date,
            p_from_date::timestamp at time zone v_tz, (p_until_date + 1)::timestamp at time zone v_tz, v_reason, v_me)
    returning id into v_id;
  end if;
  return v_id;
end;
$$;

-- Release a hold, with a reason (3..1000). audit_log admin at organization scope or at the hold's
-- location. Refusals: 42501; 22023 "this hold was released already" / reason; PT429.
create function public.release_legal_hold(p_hold_id uuid, p_reason text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_h public.legal_holds%rowtype;
  v_me uuid;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_h from public.legal_holds h where h.id = p_hold_id for update;
  if not found or not private.can_manage_holds(v_h.organization_id, v_h.location_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_h.organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_h.released_at is not null then
    raise exception 'this hold was released already' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_reason) not between 3 and 1000 then
    raise exception 'a reason of 3 to 1000 characters is required' using errcode = 'invalid_parameter_value';
  end if;
  perform private.enforce_retention_limit('legal_hold');
  update public.legal_holds set released_at = now(), released_by_person_id = v_me, release_reason = v_reason
  where id = v_h.id;
end;
$$;

revoke all on function
  public.set_retention_setting(uuid, uuid, text, integer, boolean),
  public.retention_overview(uuid),
  public.list_retention_archives(uuid, text, integer),
  public.download_retention_archive(uuid),
  public.approve_audit_destruction(uuid),
  public.cancel_audit_destruction(uuid),
  public.place_legal_hold(uuid, uuid, text, text, date, date, text),
  public.release_legal_hold(uuid, text)
from public, anon, authenticated, service_role;
grant execute on function
  public.set_retention_setting(uuid, uuid, text, integer, boolean),
  public.retention_overview(uuid),
  public.list_retention_archives(uuid, text, integer),
  public.download_retention_archive(uuid),
  public.approve_audit_destruction(uuid),
  public.cancel_audit_destruction(uuid),
  public.place_legal_hold(uuid, uuid, text, text, date, date, text),
  public.release_legal_hold(uuid, text)
to authenticated;

-- ===========================================================================
-- Photos of a held report or work order cannot be removed (same signatures as 20261214000100, the
-- hold check added after the permission check)
-- ===========================================================================
create or replace function public.remove_incident_photo(p_photo_id uuid)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p public.incident_photos%rowtype;
  v_me uuid;
  v_role text := current_setting('role', true);
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.incident_photos p where p.id = p_photo_id;
  if not found
     or public.has_permission(v_p.organization_id, v_p.location_id, private.incident_module(v_p.incident_kind), 'admin')
        is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_p.incident_kind = 'accident' and not private.session_is_aal2() then
    -- M1 (20261221000200): Restricted data needs two-step sign-in, whatever the role's rank.
    -- Kept here because this migration replaces the function after that one.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_p.organization_id);
  if v_p.status = 'removed' then
    if v_p.removed_by_person_id is distinct from v_me then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    return v_p.storage_path;
  end if;
  if v_me is null then
    -- A platform admin with no person here cannot be recorded as the remover.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if private.record_is_held(v_p.organization_id, v_p.location_id,
                            case when v_p.incident_kind = 'accident' then 'accidents' else 'incidents' end,
                            v_p.incident_id::text, (select i.occurred_at from public.incidents i where i.id = v_p.incident_id)) then
    raise exception 'this report is under a legal hold' using errcode = 'object_in_use';
  end if;
  perform private.enforce_write_limit('photo_remove');
  update public.incident_photos set status = 'removed', removed_at = now(), removed_by_person_id = v_me
  where id = v_p.id and status <> 'removed';
  if v_p.incident_kind = 'accident' then
    -- Deleting the file needs a read pass (a DELETE sees the row it deletes); like an open, it is audited.
    if v_role is null or v_role = 'none' then
      v_role := session_user;
    end if;
    insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                  table_schema, table_name, row_id, new_row)
    values (v_p.organization_id, v_p.location_id, (select auth.uid()), v_me, v_role, 'view', 'public', 'incidents',
            v_p.incident_id::text, jsonb_build_object('kind', 'accident', 'viewed', 'incident_photo', 'photo_id', v_p.id));
    insert into private.incident_photo_view_grants (user_id, photo_id, expires_at)
    values ((select auth.uid()), v_p.id, now() + private.accident_photo_view_window())
    on conflict (user_id, photo_id) do update set expires_at = excluded.expires_at;
  end if;
  return v_p.storage_path;
end;
$$;

create or replace function public.remove_work_order_photo(p_photo_id uuid)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p public.work_order_photos%rowtype;
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.work_order_photos p where p.id = p_photo_id;
  if not found or public.has_permission(v_p.organization_id, v_p.location_id, 'maintenance', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_p.organization_id);
  if v_p.status = 'removed' then
    if v_p.removed_by_person_id is distinct from v_me then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    return v_p.storage_path;
  end if;
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if private.record_is_held(v_p.organization_id, v_p.location_id, 'work_orders', v_p.work_order_id::text,
                            (select w.created_at from public.work_orders w where w.id = v_p.work_order_id)) then
    raise exception 'this work order is under a legal hold' using errcode = 'object_in_use';
  end if;
  perform private.enforce_write_limit('photo_remove');
  update public.work_order_photos set status = 'removed', removed_at = now(), removed_by_person_id = v_me
  where id = v_p.id and status <> 'removed';
  return v_p.storage_path;
end;
$$;
