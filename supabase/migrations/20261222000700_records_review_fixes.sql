-- Records lane review fixes (Phase 7, PR 18 security review, Dec 20, 2026). Replaced functions are
-- restated in full; where a return type changes the function is dropped and created again (all are
-- private, or service-only / RPCs whose grants are restated here).
--
-- H1  Restricted archives (accidents with injury details; the restricted class of the audit log)
--     need two-step sign-in (aal2) whatever the role's rank, like get_accident_details since
--     20261221000200 (M1): private.can_download_archive answers false at aal1 for them, and
--     download_retention_archive refuses with 42501 `not allowed` and writes nothing. The accidents
--     export (report_export, p_report = 'accidents') refuses at aal1 the same way.
-- H2  The work order purge deleted the problem reports of every work order of the batch before the
--     work orders, so a work order the legal-hold guard kept lost its report and the foreign key
--     aborted the whole job every night. Now the work orders are deleted first (RETURNING only what
--     was really deleted) and only their reports follow, in the same statement.
-- M1  The batch's root rows are locked (FOR UPDATE SKIP LOCKED) when they are read for the archive,
--     and the DELETE repeats the base filter (eligible, not blocked, not held and kept) and the hash
--     of the record and its children as archived: a row that changed in between, or gained or lost
--     a child, is skipped this run (counted as `skipped`) instead of being purged unarchived.
-- L2  run_retention runs each batch (one organization, location and record type) in its own
--     exception block: a failure is rolled back alone, its SQLSTATE (never a message or a value) is
--     kept in private.retention_archive_state (last_error_at, last_error_code, shown by
--     retention_overview), a WARNING names the record type and SQLSTATE, the run moves on, and
--     worker_run_retention answers `failed` (the count) as well.
-- M2  A hold placed by an organization-scope audit_log admin (legal_holds.placed_scope =
--     'organization') is released only by an organization-scope audit_log admin; a location admin
--     releases only holds placed at location scope. Existing holds become 'organization' (the
--     stricter reading, since who placed them at which scope was not recorded).
-- M3  approve_audit_destruction and cancel_audit_destruction check aal2 explicitly. The second
--     approval opens 24 hours after the first, and the second approver's account and person, and the
--     audit_log admin grant they hold now (an organization-scope user_permissions row, else the
--     organization-scope role assignment and that role's default, or the platform admin row), must all
--     be older than the proposal (requested_at). The first approval emits
--     audit_destruction.approved_once (the destruction id only); the drain tells every organization
--     audit_log admin except the first approver (worker_audit_destruction_recipients).
-- L1  The audit log queue and the destruction leave out audit rows of a record under an active
--     record hold: rows of the held record's root table with its id, and rows of its child tables
--     whose incident_id / work_order_id / task_id / punch_id / entry_id / notice_id is the held
--     record (private.audit_row_under_record_hold).

-- ===========================================================================
-- L2: failures kept per (organization, location, record type)
-- ===========================================================================
alter table private.retention_archive_state
  add column last_error_at timestamptz,
  add column last_error_code text check (last_error_code is null or last_error_code ~ '^[0-9A-Z]{5}$');

-- A successful batch clears the failure. Same signature as 20261222000100.
create or replace function private.retention_note_state(p_org uuid, p_loc uuid, p_type text, p_archived_until timestamptz,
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
        last_purged_count = case when excluded.last_purged_count > 0 then excluded.last_purged_count else s.last_purged_count end,
        last_error_at = null,
        last_error_code = null
$$;

-- A failed batch: when and the SQLSTATE only.
create function private.retention_note_failure(p_org uuid, p_loc uuid, p_type text, p_sqlstate text)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  insert into private.retention_archive_state as s (organization_id, location_id, record_type, last_run_at,
                                                    last_error_at, last_error_code)
  values (p_org, p_loc, p_type, now(), now(), case when p_sqlstate ~ '^[0-9A-Z]{5}$' then p_sqlstate else 'XX000' end)
  on conflict (organization_id, location_id, record_type) do update
    set last_run_at = now(), last_error_at = now(), last_error_code = excluded.last_error_code
$$;
revoke all on function private.retention_note_state(uuid, uuid, text, timestamptz, integer),
                       private.retention_note_failure(uuid, uuid, text, text)
from public, anon, authenticated, service_role;

-- ===========================================================================
-- H2, M1: one batch
-- ===========================================================================
-- One batch of one record type, organization and location: at most p_limit rows older than p_cutoff from
-- the oldest UTC month that has any, LOCKED (rows another transaction holds are left for a later run),
-- archived (held rows too, once) and then deleted (held rows skipped by the guard) in this transaction.
-- The DELETE repeats the base filter and the hash of what was archived (or kept earlier in
-- private.retention_kept_rows), so a row is purged only exactly as its archive holds it. Returns how many
-- rows it looked at (0 = nothing left to do), archived, purged, and skipped (looked at, not held, not
-- purged: changed since it was read, or blocked by then).
drop function private.retention_purge_batch(uuid, uuid, text, timestamptz, integer);
create function private.retention_purge_batch(p_org uuid, p_loc uuid, p_type text, p_cutoff timestamptz, p_limit integer)
returns table (considered integer, archived integer, purged integer, skipped integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r private.retention_registry%rowtype;
  v_base text;
  v_hash_sql text;
  v_month timestamptz;
  v_row record;
  v_hash text;
  v_ids uuid[] := '{}';
  v_hashes text[] := '{}';
  v_lines text[] := '{}';
  v_held_new text[] := '{}';
  v_held_hash text[] := '{}';
  v_held integer := 0;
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
  -- $1 organization, $2 location, $3 cutoff (every statement below keeps these three first).
  v_base := format(
    'x.organization_id = $1 and %s and (%s) and (%s) and not (%s) and x.%I < $3
     and not (private.record_is_held(x.organization_id, x.location_id, %L, x.id::text, x.%I)
              and exists (select 1 from private.retention_kept_rows k where k.record_type = %L and k.row_id = x.id::text))',
    case when v_r.location_mode = 'none' then 'true' else 'x.location_id is not distinct from $2' end,
    v_r.identity_sql, v_r.filter_sql, v_r.blocked_sql, v_r.ts_column, p_type, v_r.ts_column, p_type);
  -- The hash of a row and its children, exactly as the loop below computes it ($6 = the dropped columns).
  v_hash_sql := format(
    'encode(sha256(convert_to(jsonb_build_object(''record'', to_jsonb(x) - $6::text[], ''related'', %s)::text, ''UTF8'')), ''hex'')',
    v_r.related_sql);

  execute format('select min(x.%I) from public.%I x where %s', v_r.ts_column, v_r.root_table, v_base)
    into v_month using p_org, p_loc, p_cutoff;
  if v_month is null then
    return query select 0, 0, 0, 0;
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
           order by x.%I, x.id limit $4
           for update of x skip locked) c
     join public.%I x on x.id = c.id
     left join private.retention_kept_rows k on k.record_type = %L and k.row_id = c.id::text
     order by c.ts, c.id',
    v_r.related_sql, v_r.ts_column, p_type, v_r.ts_column, v_r.root_table, v_base, v_r.ts_column, v_r.ts_column,
    v_r.ts_column, v_r.root_table, p_type)
    using p_org, p_loc, p_cutoff, p_limit, v_r.drop_columns, v_month
  loop
    v_n := v_n + 1;
    v_oldest := least(v_oldest, v_row.ts);
    v_newest := greatest(v_newest, v_row.ts);
    v_hash := encode(sha256(convert_to(jsonb_build_object('record', v_row.rec, 'related', v_row.related)::text, 'UTF8')), 'hex');
    v_ids := v_ids || v_row.id;
    v_hashes := v_hashes || v_hash;
    if v_row.held then
      v_held := v_held + 1;
    end if;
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
    return query select 0, 0, 0, 0;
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
    -- (the foreign keys are checked at its end). The work orders go first and RETURN only what was really
    -- deleted (a held one is skipped by the guard), and only their problem reports follow: the one that
    -- points at a deleted work order, and the one it came from when no other work order still points at it.
    execute format(
      'with w as (delete from public.work_orders x using unnest($4::uuid[], $5::text[]) rr_u (rr_id, rr_hash)
                  where x.id = rr_u.rr_id and %s and %s = rr_u.rr_hash
                  returning x.id, x.source_request_id),
            r as (delete from public.maintenance_requests m
                  where m.organization_id = $1
                    and (m.work_order_id in (select w.id from w)
                         or (m.id in (select w.source_request_id from w where w.source_request_id is not null)
                             and not exists (select 1 from public.work_orders o
                                             where o.source_request_id = m.id and o.id not in (select w.id from w))))
                  returning m.id)
       select (select count(*) from w)::integer', v_base, v_hash_sql)
      into v_purged using p_org, p_loc, p_cutoff, v_ids, v_hashes, v_r.drop_columns;
  else
    execute format('delete from public.%I x using unnest($4::uuid[], $5::text[]) rr_u (rr_id, rr_hash)
                    where x.id = rr_u.rr_id and %s and %s = rr_u.rr_hash', v_r.root_table, v_base, v_hash_sql)
      using p_org, p_loc, p_cutoff, v_ids, v_hashes, v_r.drop_columns;
    get diagnostics v_purged = row_count;
  end if;
  perform private.retention_end_purge();

  execute format('delete from private.retention_kept_rows k where k.record_type = $1 and k.row_id = any ($2)
                  and not exists (select 1 from public.%I x where x.id::text = k.row_id)', v_r.root_table)
    using p_type, (select array_agg(i::text) from unnest(v_ids) i);

  perform private.retention_audit_summary(p_org, case when v_r.location_mode = 'none' then null else p_loc end, p_type,
                                          v_r.root_table, cardinality(v_lines), v_purged, v_oldest, v_newest,
                                          case when v_archive is null then '{}'::uuid[] else array[v_archive] end);
  perform private.retention_note_state(p_org, case when v_r.location_mode = 'none' then null else p_loc end, p_type,
                                       v_until, v_purged);
  return query select v_n, cardinality(v_lines), v_purged, greatest(v_n - v_purged - v_held, 0);
end;
$$;
revoke all on function private.retention_purge_batch(uuid, uuid, text, timestamptz, integer)
from public, anon, authenticated, service_role;

-- ===========================================================================
-- L1: audit rows of a record under a record hold
-- ===========================================================================
-- True when this audit row is about a record under an active RECORD hold of its organization: a row of
-- the held record's root table with its id, or a row of one of its child tables that names it.
create function private.audit_row_under_record_hold(p_org uuid, p_schema text, p_table text, p_row_id text,
                                                    p_new jsonb, p_old jsonb)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(p_schema = 'public' and exists (
    select 1
    from public.legal_holds h
    join private.retention_registry r on r.record_type = h.record_type
    where h.organization_id = p_org and h.released_at is null and h.scope = 'record'
      and ((r.root_table = p_table and h.record_id = p_row_id)
           or exists (select 1
                      from (values ('incident_history', 'incident_id', 'incidents'),
                                   ('incident_parties', 'incident_id', 'incidents'),
                                   ('incident_photos', 'incident_id', 'incidents'),
                                   ('incident_sensitive_details', 'incident_id', 'incidents'),
                                   ('work_order_updates', 'work_order_id', 'work_orders'),
                                   ('work_order_photos', 'work_order_id', 'work_orders'),
                                   ('maintenance_requests', 'work_order_id', 'work_orders'),
                                   ('task_events', 'task_id', 'tasks'),
                                   ('time_punch_edits', 'punch_id', 'time_punches'),
                                   ('daily_log_reads', 'entry_id', 'daily_log_entries'),
                                   ('notice_audiences', 'notice_id', 'notices'),
                                   ('acknowledgments', 'notice_id', 'notices')) c (child, col, parent)
                      where c.child = p_table and c.parent = r.root_table
                        and coalesce(p_new ->> c.col, p_old ->> c.col) = h.record_id))), false)
$$;
revoke all on function private.audit_row_under_record_hold(uuid, text, text, text, jsonb, jsonb)
from public, anon, authenticated, service_role;

-- The audit log: archive at most p_limit expired rows of the oldest UTC month that has any (held rows are
-- left out: they stay until released; since 20261222000700 also the rows of a record under a record
-- hold), and propose their destruction. Nothing is deleted here. Returns the rows proposed (0 when one is
-- already pending, one was cancelled in the last 30 days, or none expired). Same signature as 000100.
create or replace function private.retention_queue_audit(p_org uuid, p_cutoff timestamptz, p_limit integer)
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
    and not private.record_is_held(a.organization_id, a.location_id, 'audit_log', a.id::text, a.occurred_at)
    and not private.audit_row_under_record_hold(a.organization_id, a.table_schema, a.table_name, a.row_id, a.new_row, a.old_row);
  if v_month is null then
    return 0;
  end if;
  v_month := date_trunc('month', v_month at time zone 'UTC') at time zone 'UTC';
  for v_row in
    select a.* from public.audit_log a
    where a.organization_id = p_org and a.occurred_at >= v_month
      and a.occurred_at < least(p_cutoff, v_month + interval '1 month')
      and not private.record_is_held(a.organization_id, a.location_id, 'audit_log', a.id::text, a.occurred_at)
      and not private.audit_row_under_record_hold(a.organization_id, a.table_schema, a.table_name, a.row_id, a.new_row, a.old_row)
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

-- Destroy the rows of an approved destruction (rows placed under a range hold since are skipped by the
-- guard; rows of a record placed under a record hold since are left out here). Same signature as 000100.
create or replace function private.retention_destroy_audit(p_destruction_id uuid)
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
  delete from public.audit_log a
  where a.id = any (coalesce(v_ids, '{}')) and a.organization_id = v_d.organization_id
    and not private.audit_row_under_record_hold(a.organization_id, a.table_schema, a.table_name, a.row_id, a.new_row, a.old_row);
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

-- ===========================================================================
-- L2: the run, one exception block per batch
-- ===========================================================================
-- One run of the retention job: every record type, organization and location in turn, in batches, until
-- p_max_rows rows were looked at or p_max_seconds passed. Idempotent and resumable: a second run right
-- after the first finds nothing to do. A batch that fails is rolled back alone and recorded
-- (private.retention_note_failure, SQLSTATE only); the run goes on with the next location or type.
drop function public.worker_run_retention(integer, integer);
drop function private.run_retention(integer, integer);
create function private.run_retention(p_max_rows integer default 20000, p_max_seconds integer default 20)
returns table (batches integer, archived integer, purged integer, queued integer, failed integer)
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
  v_state text;
  v_broke boolean;
  v_seen integer := 0;
  v_batches integer := 0;
  v_archived integer := 0;
  v_purged integer := 0;
  v_queued integer := 0;
  v_failed integer := 0;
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
          begin
            v_n := private.retention_queue_audit(v_org, now() - make_interval(days => v_keep),
                                                 least(private.retention_audit_batch_rows(), greatest(p_max_rows - v_seen, 1)));
            v_queued := v_queued + v_n;
            v_seen := v_seen + v_n;
          exception when others then
            get stacked diagnostics v_state = returned_sqlstate;
            perform private.retention_note_failure(v_org, null, 'audit_log', v_state);
            v_failed := v_failed + 1;
            raise warning 'retention batch failed (record type %, sqlstate %)', v_r.record_type, v_state;
          end;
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
          v_broke := false;
          begin
            if v_r.archivable then
              select * into v_b from private.retention_purge_batch(v_org, v_loc, v_r.record_type, v_cutoff,
                                                                   least(private.retention_batch_rows(), p_max_rows - v_seen));
              v_n := v_b.considered;
            else
              v_n := private.retention_purge_housekeeping(v_org, v_r.record_type, v_cutoff,
                                                          least(private.retention_batch_rows(), p_max_rows - v_seen));
            end if;
          exception when others then
            get stacked diagnostics v_state = returned_sqlstate;
            perform private.retention_note_failure(v_org, case when v_r.location_mode = 'none' then null else v_loc end,
                                                   v_r.record_type, v_state);
            v_failed := v_failed + 1;
            v_broke := true;
            raise warning 'retention batch failed (record type %, sqlstate %)', v_r.record_type, v_state;
          end;
          exit when v_broke or v_n = 0;
          v_seen := v_seen + v_n;
          v_batches := v_batches + 1;
          if v_r.archivable then
            v_archived := v_archived + v_b.archived;
            v_purged := v_purged + v_b.purged;
            -- A batch that removed nothing and archived nothing new would repeat itself; one that skipped
            -- rows (changed since read) would archive them again: both wait for the next run.
            exit when v_b.skipped > 0 or (v_b.purged = 0 and v_b.archived = 0);
          else
            v_purged := v_purged + v_n;
          end if;
        end loop;
      end loop;
    end loop;
  end loop;
  return query select v_batches, v_archived, v_purged, v_queued, v_failed;
end;
$$;
revoke all on function private.run_retention(integer, integer) from public, anon, authenticated, service_role;

-- The job's entry point (the retention cron route, the server key only).
create function public.worker_run_retention(p_max_rows integer default 20000, p_max_seconds integer default 20)
returns table (batches integer, archived integer, purged integer, queued integer, failed integer)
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

-- Every record type with the organization's keep period, auto purge, the last purge and (L2) the last
-- failed batch (time and SQLSTATE) that no later batch cleared. Organization admins only (42501 otherwise).
drop function public.retention_overview(uuid);
create function public.retention_overview(p_organization_id uuid)
returns table (record_type text, label text, module_key text, floor_days integer, default_days integer,
               keep_days integer, auto_purge boolean, configurable boolean, archivable boolean,
               archived_until timestamptz, last_run_at timestamptz, last_purged_at timestamptz,
               purged_last_time integer, archive_count bigint, sort_order integer,
               last_error_at timestamptz, last_error_code text)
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
         r.sort_order,
         f.last_error_at, f.last_error_code
  from private.retention_registry r
  cross join lateral private.retention_effective(p_organization_id, null, r.record_type) e
  left join lateral (select s.last_error_at, s.last_error_code from private.retention_archive_state s
                     where s.organization_id = p_organization_id and s.record_type = r.record_type
                       and s.last_error_at is not null
                     order by s.last_error_at desc limit 1) f on true
  order by r.sort_order;
end;
$$;
revoke all on function public.retention_overview(uuid) from public, anon, authenticated, service_role;
grant execute on function public.retention_overview(uuid) to authenticated;

-- ===========================================================================
-- H1: restricted archives need aal2
-- ===========================================================================
-- May the caller download this archive (sealed: never; restricted: only at aal2). Same signature as 000100.
create or replace function private.can_download_archive(p_org uuid, p_loc uuid, p_type text, p_access text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(case
    when p_access = 'sealed' then false
    -- H1 (20261222000700): Restricted data needs two-step sign-in, whatever the role's rank.
    when p_access = 'restricted' and not private.session_is_aal2() then false
    when p_type = 'audit_log' then
      public.has_permission(p_org, null, 'audit_log', 'admin')
      and (p_access = 'module' or public.has_permission(p_org, null, 'accidents', 'admin'))
    when p_access = 'restricted' then public.has_permission(p_org, p_loc, 'accidents', 'admin')
    else public.has_permission(p_org, p_loc, (select r.module_key from private.retention_registry r where r.record_type = p_type), 'admin')
  end, false)
$$;

-- Download one archive's CSV. The record type's module admin (at the archive's location, or the
-- organization); an accidents archive only for an accidents admin; an audit log archive for an
-- organization-scope audit_log admin (its accident rows: also an accidents admin); a restricted archive
-- only at aal2; a sealed archive for nobody. Every download writes an audit_log 'view' row (who, when,
-- which archive; no value). Refusals: 42501 (unknown archive too); PT429. Same signature as 000100.
create or replace function public.download_retention_archive(p_archive_id uuid)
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
  if v_a.access = 'restricted' and not private.session_is_aal2() then
    -- H1 (20261222000700): Restricted data needs two-step sign-in, whatever the role's rank.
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

-- The accidents export needs aal2 too. Same signature and body as 20261222000400, the aal2 check added
-- after the permission check.
create or replace function public.report_export(p_location_id uuid, p_report text, p_from date, p_to date, p_format text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_l public.locations%rowtype;
  v_rows jsonb;
  v_n integer;
  v_truncated boolean := false;
  v_role text := current_setting('role', true);
begin
  if v_uid is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if private.report_source_module(p_report) is null then
    raise exception 'unknown report' using errcode = 'invalid_parameter_value';
  end if;
  if p_format is null or p_format not in ('csv', 'xlsx', 'pdf') then
    raise exception 'unknown file type' using errcode = 'invalid_parameter_value';
  end if;
  v_l := private.report_location(p_location_id, p_report, private.report_export_level(p_report), p_from, p_to,
                                 private.export_max_days());
  if p_report = 'accidents' and not private.session_is_aal2() then
    -- H1 (20261222000700): Restricted data needs two-step sign-in, whatever the role's rank.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('report_export');
  v_rows := private.report_export_rows(v_l.organization_id, v_l.id, v_l.timezone, p_from, p_to, p_report,
                                       private.export_max_rows() + 1);
  v_n := jsonb_array_length(v_rows);
  if v_n > private.export_max_rows() then
    v_truncated := true;
    v_rows := v_rows - private.export_max_rows();   -- drop the extra (oldest) row
    v_n := private.export_max_rows();
  end if;
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, new_row)
  values (v_l.organization_id, v_l.id, v_uid,
          (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = v_l.organization_id),
          v_role, 'view', 'public', private.report_export_table(p_report), v_l.id::text,
          jsonb_build_object('exported', p_format, 'report', p_report, 'from', p_from, 'to', p_to,
                             'rows', v_n, 'truncated', v_truncated)
          || case when p_report = 'accidents' then jsonb_build_object('kind', 'accident')
                  when p_report = 'incidents' then jsonb_build_object('kind', 'incident')
                  else '{}'::jsonb end);
  return jsonb_build_object('location_name', v_l.name, 'timezone', v_l.timezone, 'rows', v_rows,
                            'row_count', v_n, 'truncated', v_truncated);
end;
$$;

-- ===========================================================================
-- M3: audit log destruction
-- ===========================================================================
-- The second approval opens this long after the first.
create function private.audit_destruction_second_approval_wait()
returns interval language sql immutable set search_path = '' as $$ select interval '24 hours' $$;

-- Did this person hold, before p_before, the organization-scope audit_log admin grant they hold now?
-- Their account and person must be older, and so must the row the grant comes from: the platform admin
-- row; else an organization-scope user_permissions row for audit_log (admin, last changed before); else,
-- when there is no such row, an organization-scope role assignment (last changed before) of a role whose
-- default for audit_log is admin (last changed before). The caller checks the grant itself
-- (private.is_retention_admin); this only dates it.
create function private.audit_admin_granted_before(p_org uuid, p_person uuid, p_before timestamptz)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    exists (select 1 from public.accounts a
            join public.people p on p.id = a.person_id and p.organization_id = a.organization_id
            where a.organization_id = p_org and a.person_id = p_person and a.disabled_at is null and p.archived_at is null
              and a.created_at < p_before and p.created_at < p_before)
    and (
      exists (select 1 from public.accounts a join public.platform_admins pa on pa.user_id = a.user_id
              where a.organization_id = p_org and a.person_id = p_person and pa.created_at < p_before)
      or exists (select 1 from public.user_permissions up
                 where up.organization_id = p_org and up.person_id = p_person and up.location_id is null
                   and up.module_key = 'audit_log' and up.level = 'admin' and up.updated_at < p_before)
      or (not exists (select 1 from public.user_permissions up
                      where up.organization_id = p_org and up.person_id = p_person and up.location_id is null
                        and up.module_key = 'audit_log')
          and exists (select 1 from public.role_assignments ra
                      join public.roles r on r.id = ra.role_id
                      join public.role_default_permissions d on d.role_id = ra.role_id
                      where ra.organization_id = p_org and ra.person_id = p_person and ra.location_id is null
                        and r.archived_at is null and ra.updated_at < p_before
                        and d.module_key = 'audit_log' and d.level = 'admin' and d.updated_at < p_before))),
    false)
$$;
revoke all on function private.audit_destruction_second_approval_wait(),
                       private.audit_admin_granted_before(uuid, uuid, timestamptz)
from public, anon, authenticated, service_role;

-- Approve a pending destruction (aal2). The first approval is recorded ('approved') and emits
-- audit_destruction.approved_once; a second approval by a different organization admin, at least 24
-- hours after the first, whose account and grant predate the proposal, destroys the rows at once
-- ('destroyed'). Refusals: 42501 not allowed / "only an admin who had audit log admin before this
-- deletion was proposed can give the second approval"; 22023 "this destruction is no longer pending" /
-- "a second admin must approve" / "the second approval opens 24 hours after the first"; PT429.
create or replace function public.approve_audit_destruction(p_destruction_id uuid)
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
  if not private.session_is_aal2() then
    -- M3 (20261222000700): two-step sign-in, whatever the role's rank.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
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
  if v_d.first_approved_by_person_id is not null then
    if now() < v_d.first_approved_at + private.audit_destruction_second_approval_wait() then
      raise exception 'the second approval opens 24 hours after the first' using errcode = 'invalid_parameter_value';
    end if;
    if not private.audit_admin_granted_before(v_d.organization_id, v_me, v_d.requested_at) then
      raise exception 'only an admin who had audit log admin before this deletion was proposed can give the second approval'
        using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_retention_limit('audit_destruction');
  if v_d.first_approved_by_person_id is null then
    update public.audit_destructions set first_approved_by_person_id = v_me, first_approved_at = now()
    where id = v_d.id;
    perform private.emit_event(v_d.organization_id, null, 'audit_destruction.approved_once', 'audit_destructions', v_d.id,
                               jsonb_build_object('destruction_id', v_d.id));
    return 'approved';
  end if;
  update public.audit_destructions set second_approved_by_person_id = v_me, second_approved_at = now(),
                                       status = 'destroyed', destroyed_at = now(), destroyed_count = 0
  where id = v_d.id;
  perform private.retention_destroy_audit(v_d.id);
  return 'destroyed';
end;
$$;

-- Cancel a pending destruction (any organization admin, aal2). The archive stays; no new destruction is
-- proposed for 30 days. Refusals: 42501; 22023 "this destruction is no longer pending"; PT429.
create or replace function public.cancel_audit_destruction(p_destruction_id uuid)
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
  if not private.session_is_aal2() then
    -- M3 (20261222000700): two-step sign-in, whatever the role's rank.
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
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

-- Who to tell about audit_destruction.approved_once: every organization-scope audit_log admin who is an
-- active member, except the first approver, while the destruction still waits for its second approval.
-- Person ids and a reason only.
create function public.worker_audit_destruction_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_d public.audit_destructions%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.type <> 'audit_destruction.approved_once' or v_ev.entity_table <> 'audit_destructions' then
    return;
  end if;
  select * into v_d from public.audit_destructions d
  where d.id = v_ev.entity_id and d.organization_id = v_ev.organization_id;
  if not found or v_d.status <> 'pending' or v_d.first_approved_by_person_id is null
     or v_d.second_approved_by_person_id is not null then
    return;
  end if;
  return query
  select p.id, 'audit_log_admin'::text
  from public.people p
  where p.organization_id = v_d.organization_id and p.archived_at is null
    and p.id <> v_d.first_approved_by_person_id
    and private.person_is_active_member(v_d.organization_id, p.id)
    and coalesce(private.person_effective_level(v_d.organization_id, p.id, null, 'audit_log') = 'admin', false)
  order by p.id;
end;
$$;
revoke all on function public.worker_audit_destruction_recipients(uuid) from public, anon, authenticated;
grant execute on function public.worker_audit_destruction_recipients(uuid) to service_role;

-- ===========================================================================
-- M2: who placed a hold, at which scope
-- ===========================================================================
alter table public.legal_holds
  add column placed_scope text not null default 'organization' check (placed_scope in ('organization', 'location'));
-- The default is the stricter reading (existing rows, and any insert that does not say); place_legal_hold
-- always sets it.
alter table public.legal_holds
  add constraint legal_holds_placed_scope check (placed_scope = 'organization' or location_id is not null);

drop trigger legal_holds_immutable on public.legal_holds;
create trigger legal_holds_immutable before update on public.legal_holds
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'scope', 'record_type', 'record_id', 'from_date', 'until_date',
    'covers_from', 'covers_until', 'reason', 'placed_by_person_id', 'placed_at', 'placed_scope');

-- Place a legal hold. One record: p_record_type and p_record_id (the hold takes the record's location);
-- the caller also needs view on the record's module ("record not found" for a missing record and for one
-- the caller cannot see). A date range: p_from_date and p_until_date (days in the location's time zone, or
-- the organization's), an optional record type (null = every type) and an optional location. Audit log
-- rows are held by date range only. audit_log admin at organization scope or at the location; the hold
-- records which (placed_scope). Refusals: 42501; P0002 record not found; 22023 bad input / "an
-- organization can have at most 500 active legal holds"; PT429. Same signature as 000100.
create or replace function public.place_legal_hold(p_organization_id uuid, p_location_id uuid, p_record_type text, p_record_id text,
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
  v_scope text;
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
  -- M2 (20261222000700): an organization-scope admin places an organization-scope hold.
  v_scope := case when coalesce(public.has_permission(p_organization_id, null, 'audit_log', 'admin'), false)
                  then 'organization' else 'location' end;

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
    insert into public.legal_holds (organization_id, location_id, scope, record_type, record_id, reason, placed_by_person_id,
                                    placed_scope)
    values (p_organization_id, v_loc, 'record', p_record_type, p_record_id, v_reason, v_me, v_scope)
    returning id into v_id;
  else
    select coalesce((select l.timezone from public.locations l where l.id = v_loc),
                    (select s.default_timezone from public.organization_settings s where s.organization_id = p_organization_id),
                    'UTC') into v_tz;
    insert into public.legal_holds (organization_id, location_id, scope, record_type, from_date, until_date,
                                    covers_from, covers_until, reason, placed_by_person_id, placed_scope)
    values (p_organization_id, v_loc, 'range', p_record_type, p_from_date, p_until_date,
            p_from_date::timestamp at time zone v_tz, (p_until_date + 1)::timestamp at time zone v_tz, v_reason, v_me, v_scope)
    returning id into v_id;
  end if;
  return v_id;
end;
$$;

-- Release a hold, with a reason (3..1000). A hold placed at organization scope: an organization-scope
-- audit_log admin only; a hold placed at location scope: also an audit_log admin at its location.
-- Refusals: 42501; 22023 "this hold was released already" / reason; PT429. Same signature as 000100.
create or replace function public.release_legal_hold(p_hold_id uuid, p_reason text)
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
  if v_h.placed_scope = 'organization'
     and not coalesce(public.has_permission(v_h.organization_id, null, 'audit_log', 'admin'), false) then
    -- M2 (20261222000700): a location admin cannot release an organization admin's hold.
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
