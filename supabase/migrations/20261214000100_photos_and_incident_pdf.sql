-- Phase 4 slice 4d (roadmap lane 3): photos on incidents, accidents and work orders, and the
-- incident / accident PDF (docs/plans/phase-4.md "Slice 4d"). Built with the Phase 4 and 5 review
-- lessons from the start:
--   * every write is a SECURITY DEFINER RPC (search_path '', in-body checks); tenants get SELECT
--     policies only and service_role gets nothing on the tables here;
--   * photos live in two PRIVATE Storage buckets, one per domain (the incident / maintenance wall
--     holds: no table, function, bucket or policy here touches both sides):
--       incident-photos     <organization_id>/<incident_id>/<photo_id>.jpg
--       work-order-photos   <organization_id>/<work_order_id>/<photo_id>.jpg
--     JPEG only, at most 2 MiB a photo (bucket limits and the finish RPC both check). The app turns
--     every picture into a JPEG on the phone and strips its metadata (EXIF, GPS) on the server.
--   * Storage is reached only with the signed-in person's own session (never the service-role key),
--     so the storage.objects policies below decide every upload, read and delete. They let a person
--       upload  only to the exact path of a photo they reserved (begin_*_photo) in the last 15
--               minutes and have not finished yet (no overwrite: there is no UPDATE policy);
--       read    a finished photo of a report or work order they can read (an ACCIDENT photo only
--               for one minute after open_incident_photo wrote an audit row for it), or their own
--               unfinished upload;
--       delete  a photo they removed (remove_*_photo) in the last 15 minutes.
--   * ACCIDENT photos are Restricted, like injury details: only an accidents admin at the location
--     (and platform admins) see them, and every open writes an audit_log 'view' row (who, when,
--     which report, which photo; never a value). The reporter may add photos to their own accident
--     report but never sees them again (they see how many they sent).
--   * a PDF export of a report writes an audit_log 'view' row (record_incident_export).
--   * per-person write limits (PT429); at most 10 photos per report and per work order.
--   * photos are evidence: nobody edits one. A module admin may remove one (it stays in the table
--     as removed, with who and when, and the file is deleted from Storage).
--   * no event: adding a photo notifies nobody and makes no task.
--
--   incident_photos     a photo of an incident or accident report (incident_kind is the report's
--                       kind, kept here so the policies need no join). status pending (reserved,
--                       uploading) -> ready -> removed (or pending -> removed).
--   work_order_photos   a photo of a work order; same life cycle.
--   private.incident_photo_view_grants   the one-minute read pass an audited open gives an
--                       accidents admin for one accident photo.
--
-- Levels (no new module key):
--   incident photos   add: incidents admin at the location, or the reporter with incidents >= edit,
--                     while the report is not archived. see: whoever reads the report. remove:
--                     incidents admin.
--   accident photos   add: accidents admin at the location, or the reporter with accidents >= edit,
--                     while not archived. see: accidents admin only (audited). remove: accidents
--                     admin.
--   work order photos add: maintenance admin at the location, or the work order's owner with
--                     maintenance >= edit, while it is not cancelled. see: whoever reads the work
--                     order. remove: maintenance admin.
--
-- If the database has no storage schema (the plain-Postgres test stand-in without its storage
-- stub), the buckets and storage policies are skipped; everything else is created.

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261213000100, every earlier row kept, slice 4d rows added.
create or replace function private.write_limits()
returns table (action text, max_hits integer, window_seconds integer)
language sql
immutable
set search_path = ''
as $$
  values
    ('task_create',     60,   600),   -- create_task: 60 per 10 minutes
    ('task_comment',    60,   600),   -- add_task_comment: 60 per 10 minutes
    ('task_transition', 120,  600),   -- start/complete/reopen/assign/cancel: 120 per 10 minutes
    ('message_send',    30,   600),   -- send_message: 30 per 10 minutes
    ('notice_publish',  20,   3600),  -- publish_notice: 20 per hour
    ('notice_critical', 5,    86400), -- publish_notice of a critical notice: 5 per day (on top of the above)
    ('push_save',       10,   3600),  -- save_push_subscription: 10 per hour
    -- Phase 3 (20261113000100)
    ('staffing_config', 120,  600),   -- positions, qualifications, person qualifications, templates: 120 per 10 minutes
    ('shift_edit',      300,  600),   -- create_schedule/create/update/assign/cancel shift, apply template: 300 per 10 minutes
    ('schedule_publish', 20,  3600),  -- publish_schedule: 20 per hour
    ('shift_exchange',  30,   600),   -- request/respond/cancel swap, drop, claim: 30 per 10 minutes
    ('shift_decide',    120,  600),   -- decide_shift_swap, decide_shift_claim: 120 per 10 minutes
    ('availability_edit', 60, 600),   -- add/remove availability: 60 per 10 minutes
    ('time_off_request', 20,  3600),  -- request_time_off, cancel_time_off: 20 per hour
    ('time_off_decide', 120,  600),   -- decide_time_off: 120 per 10 minutes
    -- Phase 4a (20261208000100)
    ('module_switch',   30,   600),   -- set_location_module: 30 per 10 minutes
    ('form_edit',       120,  600),   -- save_form_template, save_form_draft, archive_form_template: 120 per 10 minutes
    ('form_publish',    30,   3600),  -- publish_form_draft: 30 per hour
    ('checklist_config', 120, 600),   -- save / archive checklist assignments: 120 per 10 minutes
    ('checklist_submit', 120, 600),   -- submit_checklist_run: 120 per 10 minutes
    -- Phase 4a review fixes (20261208000200)
    ('checklist_adhoc', 30,   600),   -- submit_checklist_run on the spot: 30 per 10 minutes (on top of checklist_submit)
    -- Phase 4b (20261209000100)
    ('incident_config', 120,  600),   -- save / reorder / archive incident choices: 120 per 10 minutes
    ('incident_submit', 20,   600),   -- submit_incident, submit_accident: 20 per 10 minutes
    ('accident_submit', 10,   600),   -- submit_accident: 10 per 10 minutes (on top of incident_submit)
    ('incident_review', 120,  600),   -- transition_incident: 120 per 10 minutes
    ('incident_note',   60,   600),   -- add_incident_note: 60 per 10 minutes
    -- Phase 4b review fixes (20261209000200): below the location event caps (M2)
    ('incident_hourly', 6,    3600),  -- submit_incident: 6 per hour (on top of incident_submit)
    ('accident_hourly', 3,    3600),  -- submit_accident: 3 per hour (on top of incident_submit and accident_submit)
    -- Phase 4c (20261210000100)
    ('daily_log_config', 120, 600),   -- save / archive daily log categories: 120 per 10 minutes
    ('daily_log_post',  60,   600),   -- post_daily_log_entry: 60 per 10 minutes
    ('handoff_post',    6,    3600),  -- post_daily_log_entry of a handoff: 6 per hour (below the location cap of 20)
    ('handoff_read',    300,  600),   -- mark_handoff_read (first read only): 300 per 10 minutes
    ('headcount_config', 120, 600),   -- save / archive counting points: 120 per 10 minutes
    ('headcount_record', 60,  600),   -- record_headcount: 60 per 10 minutes
    ('starter_apply',   10,   3600),  -- apply_starter_checklists: 10 per hour
    -- Phase 5a (20261211000100)
    ('booking_edit',    120,  600),   -- create_booking, update_booking, cancel_booking: 120 per 10 minutes
    ('booking_series',  10,   3600),  -- create_booking_series, cancel_booking_series: 10 per hour
    ('facility_config', 120,  600),   -- save / archive booking task templates and coverage rules: 120 per 10 minutes
    -- Phase 5a review fixes (20261211000200, L5): booked occurrences, not calls
    ('booking_volume',  1000, 3600),  -- bookings written by create_booking (1) and create_booking_series (each one): 1,000 per hour
    -- Phase 5b (20261212000100)
    ('equipment_config', 120, 600),   -- asset categories, save_asset, set_asset_status, archive_asset: 120 per 10 minutes
    ('maintenance_report', 10, 3600), -- report_maintenance_problem: 10 per hour (below the location cap of 30)
    ('maintenance_triage', 120, 600), -- decline / accept requests, create / update / cancel work orders: 120 per 10 minutes
    ('work_order_update', 60, 600),   -- add_work_order_update: 60 per 10 minutes
    ('maintenance_config', 120, 600), -- save / archive maintenance plans: 120 per 10 minutes
    -- Phase 5c (20261213000100)
    ('time_clock_punch', 20,  3600),  -- clock_in, clock_out (a replay is free): 20 per hour
    ('time_clock_fix',  120,  600),   -- admin_fix_punch, admin_add_punch: 120 per 10 minutes
    -- Slice 4d (20261214000100)
    ('photo_add',       30,   600),   -- begin_incident_photo, begin_work_order_photo (a replay is free): 30 per 10 minutes
    ('photo_remove',    30,   600),   -- remove_incident_photo, remove_work_order_photo: 30 per 10 minutes
    ('report_export',   30,   600)    -- record_incident_export (a PDF): 30 per 10 minutes
$$;

-- At most this many photos (reserved or finished, not removed) per report and per work order.
create function private.max_photos_per_item()
returns integer language sql immutable set search_path = '' as $$ select 10 $$;
-- At most this many bytes per photo (2 MiB). The buckets carry the same limit.
create function private.max_photo_bytes()
returns integer language sql immutable set search_path = '' as $$ select 2097152 $$;
-- A reserved photo may be uploaded and finished for this long; a removed one deleted for this long.
create function private.photo_upload_window()
returns interval language sql immutable set search_path = '' as $$ select interval '15 minutes' $$;
-- An audited open of an accident photo lets its viewer read the file for this long.
create function private.accident_photo_view_window()
returns interval language sql immutable set search_path = '' as $$ select interval '1 minute' $$;
revoke all on function private.max_photos_per_item(), private.max_photo_bytes(), private.photo_upload_window(),
  private.accident_photo_view_window()
from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- incident_photos -------------------------------------------------------------------
create table public.incident_photos (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  incident_id uuid not null,
  incident_kind text not null check (incident_kind in ('incident', 'accident')),
  storage_path text not null unique,
  uploaded_by_person_id uuid not null,
  client_submission_id uuid not null,       -- the app's id for a retry; unique per uploader
  status text not null default 'pending' check (status in ('pending', 'ready', 'removed')),
  byte_size integer check (byte_size is null or byte_size between 1 and 2097152),
  object_etag text check (object_etag is null or char_length(object_etag) <= 200),  -- the finished file's eTag
  ready_at timestamptz,
  removed_at timestamptz,
  removed_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (uploaded_by_person_id, client_submission_id),
  constraint incident_photos_path check (
    storage_path = organization_id::text || '/' || incident_id::text || '/' || id::text || '.jpg'),
  constraint incident_photos_ready check ((ready_at is not null) = (byte_size is not null)),
  constraint incident_photos_ready_status check (status <> 'ready' or ready_at is not null),
  constraint incident_photos_removed check ((status = 'removed') = (removed_at is not null)),
  constraint incident_photos_removed_by check (removed_by_person_id is null or status = 'removed'),
  foreign key (incident_id, organization_id, location_id, incident_kind)
    references public.incidents (id, organization_id, location_id, kind) on delete cascade,
  foreign key (uploaded_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (removed_by_person_id, organization_id) references public.people (id, organization_id)
);
create index incident_photos_location_idx on public.incident_photos (organization_id, location_id, created_at);
create index incident_photos_incident_idx on public.incident_photos (incident_id, organization_id, location_id, incident_kind);
create index incident_photos_uploader_idx on public.incident_photos (uploaded_by_person_id, organization_id);
create index incident_photos_removed_by_idx on public.incident_photos (removed_by_person_id, organization_id)
  where removed_by_person_id is not null;

-- work_order_photos -----------------------------------------------------------------
create table public.work_order_photos (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  work_order_id uuid not null,
  storage_path text not null unique,
  uploaded_by_person_id uuid not null,
  client_submission_id uuid not null,
  status text not null default 'pending' check (status in ('pending', 'ready', 'removed')),
  byte_size integer check (byte_size is null or byte_size between 1 and 2097152),
  object_etag text check (object_etag is null or char_length(object_etag) <= 200),  -- the finished file's eTag
  ready_at timestamptz,
  removed_at timestamptz,
  removed_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (uploaded_by_person_id, client_submission_id),
  constraint work_order_photos_path check (
    storage_path = organization_id::text || '/' || work_order_id::text || '/' || id::text || '.jpg'),
  constraint work_order_photos_ready check ((ready_at is not null) = (byte_size is not null)),
  constraint work_order_photos_ready_status check (status <> 'ready' or ready_at is not null),
  constraint work_order_photos_removed check ((status = 'removed') = (removed_at is not null)),
  constraint work_order_photos_removed_by check (removed_by_person_id is null or status = 'removed'),
  foreign key (work_order_id, organization_id, location_id)
    references public.work_orders (id, organization_id, location_id) on delete cascade,
  foreign key (uploaded_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (removed_by_person_id, organization_id) references public.people (id, organization_id)
);
create index work_order_photos_location_idx on public.work_order_photos (organization_id, location_id, created_at);
create index work_order_photos_work_order_idx on public.work_order_photos (work_order_id, organization_id, location_id);
create index work_order_photos_uploader_idx on public.work_order_photos (uploaded_by_person_id, organization_id);
create index work_order_photos_removed_by_idx on public.work_order_photos (removed_by_person_id, organization_id)
  where removed_by_person_id is not null;

-- The read pass of an audited accident photo open (private: no API role reads or writes it).
create table private.incident_photo_view_grants (
  user_id uuid not null,
  photo_id uuid not null references public.incident_photos (id) on delete cascade,
  expires_at timestamptz not null,
  primary key (user_id, photo_id)
);
create index incident_photo_view_grants_photo_idx on private.incident_photo_view_grants (photo_id);
revoke all on table private.incident_photo_view_grants from public, anon, authenticated, service_role;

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
      and c.relname in ('incident_photos', 'work_order_photos')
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
-- Triggers: timestamps, immutable columns, audit
-- ===========================================================================
create trigger incident_photos_timestamps before insert or update on public.incident_photos
  for each row execute function private.tg_set_timestamps();
create trigger incident_photos_immutable before update on public.incident_photos
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'incident_id', 'incident_kind', 'storage_path',
    'uploaded_by_person_id', 'client_submission_id');
create trigger work_order_photos_timestamps before insert or update on public.work_order_photos
  for each row execute function private.tg_set_timestamps();
create trigger work_order_photos_immutable before update on public.work_order_photos
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'work_order_id', 'storage_path',
    'uploaded_by_person_id', 'client_submission_id');

do $$
begin
  perform private.enable_audit('public.incident_photos');
  perform private.enable_audit('public.work_order_photos');
end;
$$;

-- ===========================================================================
-- Read helpers
-- ===========================================================================

-- May the caller add a photo to this report: the module's admin at the location, or the reporter
-- with the module >= edit there; never to an archived report.
create function private.can_add_incident_photo(p_incident_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select i.status <> 'archived'
       and (public.has_permission(i.organization_id, i.location_id, private.incident_module(i.kind), 'admin')
            or (i.reported_by_person_id in (select private.my_person_ids())
                and public.has_permission(i.organization_id, i.location_id, private.incident_module(i.kind), 'edit')))
    from public.incidents i where i.id = p_incident_id), false)
$$;

-- May the caller see this photo row: an incident photo when they read the report; an accident
-- photo only as an accidents admin at the location; and always the photos they added themselves
-- (the row, never the file of an accident photo).
create function private.can_read_incident_photo_row(
  p_organization_id uuid, p_location_id uuid, p_incident_id uuid, p_kind text, p_uploader uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (p_uploader in (select private.my_person_ids())
     and public.has_permission(p_organization_id, p_location_id, private.incident_module(p_kind), 'edit'))
    or case when p_kind = 'incident' then private.can_read_incident_id(p_incident_id)
            else public.has_permission(p_organization_id, p_location_id, 'accidents', 'admin') end,
    false)
$$;

-- May the caller add a photo to this work order: a maintenance admin at the location, or its owner
-- with maintenance >= edit there; never to a cancelled one.
create function private.can_add_work_order_photo(p_work_order_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select w.status <> 'cancelled'
       and (public.has_permission(w.organization_id, w.location_id, 'maintenance', 'admin')
            or (w.assigned_person_id in (select private.my_person_ids())
                and public.has_permission(w.organization_id, w.location_id, 'maintenance', 'edit')))
    from public.work_orders w where w.id = p_work_order_id), false)
$$;

-- May the caller read this work order (the work_orders_select rule).
create function private.can_read_work_order_id(p_work_order_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select public.has_permission(w.organization_id, w.location_id, 'maintenance', 'admin')
        or (w.assigned_person_id in (select private.my_person_ids())
            and public.has_permission(w.organization_id, w.location_id, 'maintenance', 'edit'))
    from public.work_orders w where w.id = p_work_order_id), false)
$$;

revoke all on function
  private.can_add_incident_photo(uuid),
  private.can_read_incident_photo_row(uuid, uuid, uuid, text, uuid),
  private.can_add_work_order_photo(uuid),
  private.can_read_work_order_id(uuid)
from public, anon, authenticated;
grant execute on function
  private.can_add_incident_photo(uuid),
  private.can_read_incident_photo_row(uuid, uuid, uuid, text, uuid),
  private.can_add_work_order_photo(uuid),
  private.can_read_work_order_id(uuid)
to authenticated;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.incident_photos enable row level security;
alter table public.work_order_photos enable row level security;

-- Finished photos only (and your own reserved ones, so the app can tell you an upload is waiting).
create policy incident_photos_select on public.incident_photos for select to authenticated
  using ((status = 'ready' or (status = 'pending' and uploaded_by_person_id in (select private.my_person_ids())))
         and private.can_read_incident_photo_row(organization_id, location_id, incident_id, incident_kind,
                                                 uploaded_by_person_id));
create policy work_order_photos_select on public.work_order_photos for select to authenticated
  using ((status = 'ready' or (status = 'pending' and uploaded_by_person_id in (select private.my_person_ids())))
         and ((uploaded_by_person_id in (select private.my_person_ids())
               and public.has_permission(organization_id, location_id, 'maintenance', 'edit'))
              or private.can_read_work_order_id(work_order_id)));

revoke all on table public.incident_photos, public.work_order_photos from public, anon, authenticated, service_role;
-- Reads only, for signed-in people. Every write is an RPC below.
grant select on table public.incident_photos, public.work_order_photos to authenticated;

-- Audit rows of an accident's photos: accidents admins only (same rule as its report, people and
-- history). Same as 20261209000200, with incident_photos added to the incident tables.
drop policy audit_log_select on public.audit_log;
create policy audit_log_select on public.audit_log for select to authenticated
  using (not (table_schema = 'public' and table_name = any (private.audit_hidden_tables()))
         and not (table_schema = 'public' and table_name = 'outbox_events'
                  and private.outbox_type_is_private(coalesce(new_row ->> 'type', old_row ->> 'type')))
         and (case when table_schema = 'public'
                        and table_name in ('incidents', 'incident_history', 'incident_parties', 'incident_photos')
                   then private.audit_incident_row_visible(table_name, organization_id, location_id, new_row, old_row)
                   else true end)
         and ((select public.is_platform_admin())
              or organization_id in (select private.permitted_org_ids('audit_log', 'view'))
              or location_id in (select private.permitted_location_ids('audit_log', 'view'))));

-- ===========================================================================
-- Storage: the finished file's size and type (plpgsql, so it is created even without a storage
-- schema; it is only ever called where one exists)
-- ===========================================================================
create function private.photo_object_info(p_bucket text, p_name text)
returns table (byte_size bigint, mime_type text, etag text)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if to_regclass('storage.objects') is null then
    return;
  end if;
  return query execute
    'select nullif(o.metadata ->> ''size'', '''')::bigint, o.metadata ->> ''mimetype'', o.metadata ->> ''eTag''
     from storage.objects o where o.bucket_id = $1 and o.name = $2'
  using p_bucket, p_name;
end;
$$;
revoke all on function private.photo_object_info(text, text) from public, anon, authenticated;

-- Is a file's metadata (storage.objects.metadata) still that of the file that was finished: the same
-- size and eTag. A file replaced after finish (an upsert through a signed upload URL made while the
-- photo was reserved, or a resumed upload) no longer matches, so nobody can read or open it.
create function private.photo_file_matches(p_metadata jsonb, p_byte_size integer, p_etag text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(p_metadata ->> 'size' = p_byte_size::text and (p_metadata ->> 'eTag') is not distinct from p_etag, false)
$$;
revoke all on function private.photo_file_matches(jsonb, integer, text) from public, anon, authenticated;
grant execute on function private.photo_file_matches(jsonb, integer, text) to authenticated;

-- ===========================================================================
-- Storage policy helpers (called by the storage.objects policies as the signed-in person)
-- ===========================================================================

-- Upload: a photo the caller reserved in the last 15 minutes and has not finished, to its exact
-- path, while the caller may still add photos there.
create function private.storage_can_put_incident_photo(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select p.status = 'pending'
       and p.created_at > now() - private.photo_upload_window()
       and p.uploaded_by_person_id in (select private.my_person_ids())
       and private.can_add_incident_photo(p.incident_id)
    from public.incident_photos p where p.storage_path = p_name), false)
$$;

-- Delete: a photo the caller removed in the last 15 minutes (an accident photo also needs the read
-- pass that remove_incident_photo gives, since a DELETE must also see the row: see the read rule).
create function private.storage_can_delete_incident_photo(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select p.status = 'removed'
       and p.removed_at > now() - private.photo_upload_window()
       and p.removed_by_person_id in (select private.my_person_ids())
       and (p.incident_kind = 'incident'
            or exists (select 1 from private.incident_photo_view_grants g
                       where g.user_id = (select auth.uid()) and g.photo_id = p.id and g.expires_at > now()))
    from public.incident_photos p where p.storage_path = p_name), false)
$$;

-- Read: an incident photo that is finished, for whoever reads the report; an accident photo only
-- with a live pass from an audited open; the caller's own reserved photo (the upload itself).
create function private.storage_can_get_incident_photo(p_name text, p_metadata jsonb)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select case
             when p.status = 'pending' then
               p.created_at > now() - private.photo_upload_window()
               and p.uploaded_by_person_id in (select private.my_person_ids())
             -- the remover, while deleting the file (a DELETE must see the row it deletes)
             when p.status = 'removed' then private.storage_can_delete_incident_photo(p_name)
             when p.status <> 'ready' then false
             when not private.photo_file_matches(p_metadata, p.byte_size, p.object_etag) then false
             when p.incident_kind = 'incident' then private.can_read_incident_id(p.incident_id)
             else public.has_permission(p.organization_id, p.location_id, 'accidents', 'admin')
                  and exists (select 1 from private.incident_photo_view_grants g
                              where g.user_id = (select auth.uid()) and g.photo_id = p.id and g.expires_at > now())
           end
    from public.incident_photos p where p.storage_path = p_name), false)
$$;

-- The same three rules for work order photos (no audited pass: none of them is Restricted).
create function private.storage_can_put_work_order_photo(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select p.status = 'pending'
       and p.created_at > now() - private.photo_upload_window()
       and p.uploaded_by_person_id in (select private.my_person_ids())
       and private.can_add_work_order_photo(p.work_order_id)
    from public.work_order_photos p where p.storage_path = p_name), false)
$$;

create function private.storage_can_delete_work_order_photo(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select p.status = 'removed'
       and p.removed_at > now() - private.photo_upload_window()
       and p.removed_by_person_id in (select private.my_person_ids())
    from public.work_order_photos p where p.storage_path = p_name), false)
$$;

create function private.storage_can_get_work_order_photo(p_name text, p_metadata jsonb)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select case
             when p.status = 'pending' then
               p.created_at > now() - private.photo_upload_window()
               and p.uploaded_by_person_id in (select private.my_person_ids())
             -- the remover, while deleting the file (a DELETE must see the row it deletes)
             when p.status = 'removed' then private.storage_can_delete_work_order_photo(p_name)
             when p.status <> 'ready' then false
             when not private.photo_file_matches(p_metadata, p.byte_size, p.object_etag) then false
             else private.can_read_work_order_id(p.work_order_id)
           end
    from public.work_order_photos p where p.storage_path = p_name), false)
$$;


revoke all on function
  private.storage_can_put_incident_photo(text),
  private.storage_can_get_incident_photo(text, jsonb),
  private.storage_can_delete_incident_photo(text),
  private.storage_can_put_work_order_photo(text),
  private.storage_can_get_work_order_photo(text, jsonb),
  private.storage_can_delete_work_order_photo(text)
from public, anon, authenticated;
grant execute on function
  private.storage_can_put_incident_photo(text),
  private.storage_can_get_incident_photo(text, jsonb),
  private.storage_can_delete_incident_photo(text),
  private.storage_can_put_work_order_photo(text),
  private.storage_can_get_work_order_photo(text, jsonb),
  private.storage_can_delete_work_order_photo(text)
to authenticated;

-- ===========================================================================
-- Buckets and storage.objects policies (only where a storage schema exists)
-- ===========================================================================
do $$
begin
  if to_regclass('storage.buckets') is null or to_regclass('storage.objects') is null then
    raise notice 'no storage schema: photo buckets and storage policies skipped';
    return;
  end if;

  -- Private buckets. Older storage schemas lack the limit columns; those are set only where present.
  execute $sql$
    insert into storage.buckets (id, name, public) values
      ('incident-photos', 'incident-photos', false),
      ('work-order-photos', 'work-order-photos', false)
    on conflict (id) do update set public = false
  $sql$;
  if exists (select 1 from pg_catalog.pg_attribute
             where attrelid = 'storage.buckets'::regclass and attname = 'file_size_limit' and not attisdropped) then
    execute $sql$
      update storage.buckets set file_size_limit = 2097152
      where id in ('incident-photos', 'work-order-photos')
    $sql$;
  end if;
  if exists (select 1 from pg_catalog.pg_attribute
             where attrelid = 'storage.buckets'::regclass and attname = 'allowed_mime_types' and not attisdropped) then
    execute $sql$
      update storage.buckets set allowed_mime_types = array['image/jpeg']
      where id in ('incident-photos', 'work-order-photos')
    $sql$;
  end if;

  -- Every policy names its bucket. No UPDATE policy: a file is never overwritten or moved.
  execute $sql$
    create policy rr_incident_photos_insert on storage.objects for insert to authenticated
      with check (bucket_id = 'incident-photos' and private.storage_can_put_incident_photo(name))
  $sql$;
  execute $sql$
    create policy rr_incident_photos_select on storage.objects for select to authenticated
      using (bucket_id = 'incident-photos' and private.storage_can_get_incident_photo(name, metadata))
  $sql$;
  execute $sql$
    create policy rr_incident_photos_delete on storage.objects for delete to authenticated
      using (bucket_id = 'incident-photos' and private.storage_can_delete_incident_photo(name))
  $sql$;
  execute $sql$
    create policy rr_work_order_photos_insert on storage.objects for insert to authenticated
      with check (bucket_id = 'work-order-photos' and private.storage_can_put_work_order_photo(name))
  $sql$;
  execute $sql$
    create policy rr_work_order_photos_select on storage.objects for select to authenticated
      using (bucket_id = 'work-order-photos' and private.storage_can_get_work_order_photo(name, metadata))
  $sql$;
  execute $sql$
    create policy rr_work_order_photos_delete on storage.objects for delete to authenticated
      using (bucket_id = 'work-order-photos' and private.storage_can_delete_work_order_photo(name))
  $sql$;
end;
$$;

-- ===========================================================================
-- Incident and accident photos: RPCs
-- ===========================================================================

-- Reserve a photo of a report: returns its id and the exact Storage path to upload to (in bucket
-- incident-photos, within 15 minutes). The same person sending the same submission id again gets
-- the first reservation back (nothing written, no write limit used). Refusals: 42501 not allowed
-- (unknown report, no right, an archived report); 22023 "this report has 10 photos already".
create function public.begin_incident_photo(p_incident_id uuid, p_client_submission_id uuid)
returns table (photo_id uuid, storage_path text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_i public.incidents%rowtype;
  v_me uuid;
  v_prev public.incident_photos%rowtype;
  v_id uuid := gen_random_uuid();
  v_path text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a submission id is required' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_i from public.incidents i where i.id = p_incident_id;
  if not found or not private.can_add_incident_photo(v_i.id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_i.organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  -- A replay of the same reservation.
  select * into v_prev from public.incident_photos p
  where p.uploaded_by_person_id = v_me and p.client_submission_id = p_client_submission_id;
  if found then
    if v_prev.incident_id <> v_i.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    if v_prev.status = 'removed'
       or (v_prev.status = 'pending' and v_prev.created_at <= now() - private.photo_upload_window()) then
      raise exception 'this upload took too long; add the photo again' using errcode = 'invalid_parameter_value';
    end if;
    return query select v_prev.id, v_prev.storage_path;
    return;
  end if;
  perform private.enforce_write_limit('photo_add');
  -- One reservation at a time per report, so the count below holds.
  perform 1 from public.incidents i where i.id = v_i.id for update;
  if (select count(*) from public.incident_photos p
      where p.incident_id = v_i.id
        and (p.status = 'ready' or (p.status = 'pending' and p.created_at > now() - private.photo_upload_window())))
     >= private.max_photos_per_item() then
    raise exception 'this report has % photos already', private.max_photos_per_item()
      using errcode = 'invalid_parameter_value';
  end if;
  v_path := v_i.organization_id::text || '/' || v_i.id::text || '/' || v_id::text || '.jpg';
  insert into public.incident_photos (id, organization_id, location_id, incident_id, incident_kind, storage_path,
                                      uploaded_by_person_id, client_submission_id)
  values (v_id, v_i.organization_id, v_i.location_id, v_i.id, v_i.kind, v_path, v_me, p_client_submission_id);
  return query select v_id, v_path;
end;
$$;

-- Finish a reserved photo once its file is in Storage: checks the file is there, a JPEG, at most
-- 2 MiB. Only its uploader, within 15 minutes. Finishing a finished photo again does nothing.
-- Refusals: 42501 not allowed; 22023 "the photo did not arrive" / "a photo must be a JPEG of at
-- most 2 MB" / "this upload took too long; add the photo again".
create function public.finish_incident_photo(p_photo_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p public.incident_photos%rowtype;
  v_size bigint;
  v_mime text;
  v_etag text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.incident_photos p where p.id = p_photo_id for update;
  if not found or v_p.uploaded_by_person_id not in (select private.my_person_ids())
     or v_p.status = 'removed' then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_p.status = 'ready' then
    return;
  end if;
  if v_p.created_at <= now() - private.photo_upload_window() then
    raise exception 'this upload took too long; add the photo again' using errcode = 'invalid_parameter_value';
  end if;
  if not private.can_add_incident_photo(v_p.incident_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select o.byte_size, o.mime_type, o.etag into v_size, v_mime, v_etag
  from private.photo_object_info('incident-photos', v_p.storage_path) o;
  if v_size is null then
    raise exception 'the photo did not arrive' using errcode = 'invalid_parameter_value';
  end if;
  if v_mime is distinct from 'image/jpeg' or v_size < 1 or v_size > private.max_photo_bytes() then
    raise exception 'a photo must be a JPEG of at most 2 MB' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_etag) > 200 then
    v_etag := null;
  end if;
  update public.incident_photos set status = 'ready', ready_at = now(), byte_size = v_size::integer, object_etag = v_etag
  where id = v_p.id;
end;
$$;

-- Open a finished photo to show it: returns its Storage path. An incident photo: whoever reads the
-- report. An ACCIDENT photo: an accidents admin at the location (and platform admins) only; every
-- call writes one audit_log 'view' row (who, when, which report and photo, no value) and gives the
-- caller one minute to read that one file. Anyone else, or a photo that is not finished: 42501.
create function public.open_incident_photo(p_photo_id uuid)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_p public.incident_photos%rowtype;
  v_role text := current_setting('role', true);
begin
  if v_uid is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.incident_photos p where p.id = p_photo_id;
  if not found or v_p.status <> 'ready' then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not private.can_read_incident_photo_row(v_p.organization_id, v_p.location_id, v_p.incident_id, v_p.incident_kind,
                                             v_p.uploaded_by_person_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from private.photo_object_info('incident-photos', v_p.storage_path) o
                 where o.byte_size = v_p.byte_size and o.etag is not distinct from v_p.object_etag) then
    raise exception 'this photo has changed since it was added' using errcode = 'invalid_parameter_value';
  end if;
  if v_p.incident_kind = 'incident' then
    if not private.can_read_incident_id(v_p.incident_id) then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    return v_p.storage_path;
  end if;
  if public.has_permission(v_p.organization_id, v_p.location_id, 'accidents', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, new_row)
  values (v_p.organization_id, v_p.location_id, v_uid,
          (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = v_p.organization_id),
          v_role, 'view', 'public', 'incidents', v_p.incident_id::text,
          jsonb_build_object('kind', 'accident', 'viewed', 'incident_photo', 'photo_id', v_p.id));
  delete from private.incident_photo_view_grants g where g.expires_at <= now();
  insert into private.incident_photo_view_grants (user_id, photo_id, expires_at)
  values (v_uid, v_p.id, now() + private.accident_photo_view_window())
  on conflict (user_id, photo_id) do update set expires_at = excluded.expires_at;
  return v_p.storage_path;
end;
$$;

-- Remove a photo (finished or reserved): the module's admin at the location. The row stays as
-- removed, with who and when; returns the Storage path, which the caller may delete for the next
-- 15 minutes. Removing a removed photo again returns its path. Refusals: 42501.
create function public.remove_incident_photo(p_photo_id uuid)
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

-- Record a PDF export of a report: the module's admin at the location. Writes one audit_log 'view'
-- row (who, when, which report, kind; no value). The app calls it before it builds the PDF.
create function public.record_incident_export(p_incident_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_i public.incidents%rowtype;
  v_role text := current_setting('role', true);
begin
  if v_uid is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_i from public.incidents i where i.id = p_incident_id;
  if not found
     or public.has_permission(v_i.organization_id, v_i.location_id, private.incident_module(v_i.kind), 'admin')
        is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('report_export');
  if v_role is null or v_role = 'none' then
    v_role := session_user;
  end if;
  insert into public.audit_log (organization_id, location_id, actor_user_id, actor_person_id, actor_role, action,
                                table_schema, table_name, row_id, new_row)
  values (v_i.organization_id, v_i.location_id, v_uid,
          (select a.person_id from public.accounts a where a.user_id = v_uid and a.organization_id = v_i.organization_id),
          v_role, 'view', 'public', 'incidents', v_i.id::text,
          jsonb_build_object('kind', v_i.kind, 'exported', 'pdf'));
end;
$$;

-- ===========================================================================
-- Work order photos: RPCs (same rules as above, for the work order's readers and workers)
-- ===========================================================================

-- Reserve a photo of a work order (bucket work-order-photos). Refusals: 42501 not allowed
-- (unknown, no right, a cancelled work order); 22023 "this work order has 10 photos already".
create function public.begin_work_order_photo(p_work_order_id uuid, p_client_submission_id uuid)
returns table (photo_id uuid, storage_path text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_w public.work_orders%rowtype;
  v_me uuid;
  v_prev public.work_order_photos%rowtype;
  v_id uuid := gen_random_uuid();
  v_path text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a submission id is required' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_w from public.work_orders w where w.id = p_work_order_id;
  if not found or not private.can_add_work_order_photo(v_w.id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_w.organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_prev from public.work_order_photos p
  where p.uploaded_by_person_id = v_me and p.client_submission_id = p_client_submission_id;
  if found then
    if v_prev.work_order_id <> v_w.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    if v_prev.status = 'removed'
       or (v_prev.status = 'pending' and v_prev.created_at <= now() - private.photo_upload_window()) then
      raise exception 'this upload took too long; add the photo again' using errcode = 'invalid_parameter_value';
    end if;
    return query select v_prev.id, v_prev.storage_path;
    return;
  end if;
  perform private.enforce_write_limit('photo_add');
  perform 1 from public.work_orders w where w.id = v_w.id for update;
  if (select count(*) from public.work_order_photos p
      where p.work_order_id = v_w.id
        and (p.status = 'ready' or (p.status = 'pending' and p.created_at > now() - private.photo_upload_window())))
     >= private.max_photos_per_item() then
    raise exception 'this work order has % photos already', private.max_photos_per_item()
      using errcode = 'invalid_parameter_value';
  end if;
  v_path := v_w.organization_id::text || '/' || v_w.id::text || '/' || v_id::text || '.jpg';
  insert into public.work_order_photos (id, organization_id, location_id, work_order_id, storage_path,
                                        uploaded_by_person_id, client_submission_id)
  values (v_id, v_w.organization_id, v_w.location_id, v_w.id, v_path, v_me, p_client_submission_id);
  return query select v_id, v_path;
end;
$$;

create function public.finish_work_order_photo(p_photo_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p public.work_order_photos%rowtype;
  v_size bigint;
  v_mime text;
  v_etag text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.work_order_photos p where p.id = p_photo_id for update;
  if not found or v_p.uploaded_by_person_id not in (select private.my_person_ids())
     or v_p.status = 'removed' then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_p.status = 'ready' then
    return;
  end if;
  if v_p.created_at <= now() - private.photo_upload_window() then
    raise exception 'this upload took too long; add the photo again' using errcode = 'invalid_parameter_value';
  end if;
  if not private.can_add_work_order_photo(v_p.work_order_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select o.byte_size, o.mime_type, o.etag into v_size, v_mime, v_etag
  from private.photo_object_info('work-order-photos', v_p.storage_path) o;
  if v_size is null then
    raise exception 'the photo did not arrive' using errcode = 'invalid_parameter_value';
  end if;
  if v_mime is distinct from 'image/jpeg' or v_size < 1 or v_size > private.max_photo_bytes() then
    raise exception 'a photo must be a JPEG of at most 2 MB' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_etag) > 200 then
    v_etag := null;
  end if;
  update public.work_order_photos set status = 'ready', ready_at = now(), byte_size = v_size::integer, object_etag = v_etag
  where id = v_p.id;
end;
$$;

-- Open a finished work order photo: whoever reads the work order. Returns its Storage path.
create function public.open_work_order_photo(p_photo_id uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_p public.work_order_photos%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.work_order_photos p where p.id = p_photo_id;
  if not found or v_p.status <> 'ready' or not private.can_read_work_order_id(v_p.work_order_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from private.photo_object_info('work-order-photos', v_p.storage_path) o
                 where o.byte_size = v_p.byte_size and o.etag is not distinct from v_p.object_etag) then
    raise exception 'this photo has changed since it was added' using errcode = 'invalid_parameter_value';
  end if;
  return v_p.storage_path;
end;
$$;

-- Remove a work order photo: a maintenance admin at the location.
create function public.remove_work_order_photo(p_photo_id uuid)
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
  perform private.enforce_write_limit('photo_remove');
  update public.work_order_photos set status = 'removed', removed_at = now(), removed_by_person_id = v_me
  where id = v_p.id and status <> 'removed';
  return v_p.storage_path;
end;
$$;

revoke all on function
  public.begin_incident_photo(uuid, uuid),
  public.finish_incident_photo(uuid),
  public.open_incident_photo(uuid),
  public.remove_incident_photo(uuid),
  public.record_incident_export(uuid),
  public.begin_work_order_photo(uuid, uuid),
  public.finish_work_order_photo(uuid),
  public.open_work_order_photo(uuid),
  public.remove_work_order_photo(uuid)
from public, anon, authenticated, service_role;
grant execute on function
  public.begin_incident_photo(uuid, uuid),
  public.finish_incident_photo(uuid),
  public.open_incident_photo(uuid),
  public.remove_incident_photo(uuid),
  public.record_incident_export(uuid),
  public.begin_work_order_photo(uuid, uuid),
  public.finish_work_order_photo(uuid),
  public.open_work_order_photo(uuid),
  public.remove_work_order_photo(uuid)
to authenticated;
