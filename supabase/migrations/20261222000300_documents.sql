-- Phase 7 slice 7c: documents (module `documents`; docs/plans/phase-7-records.md "Slice 7c").
-- Facility paperwork with versions and expiry reminders: emergency action plans, the staff manual,
-- policies, permits, inspection certificates, insurance. Built with the Phase 4 and 5 review lessons
-- and the slice 4d photo life cycle (docs/SECURITY.md, "Photos and the report PDF"):
--   * every write is a SECURITY DEFINER RPC (search_path '', in-body checks); tenants get SELECT
--     policies only and service_role gets nothing on the tables here;
--   * files live in ONE PRIVATE Storage bucket, `documents`:
--       <organization_id>/<document_id>/<version_id>.<ext>
--     at most 25 MB a file, PDF, Word, Excel, PowerPoint, plain text, CSV, PNG or JPEG (the bucket
--     limits, the begin and finish RPCs and the app all check);
--   * Storage is reached only with the signed-in person's own session (never the service-role key),
--     so the storage.objects policies below decide every upload and read. A person may
--       upload  only to the exact path of a version they reserved (begin_document_version) in the last
--               30 minutes and have not finished yet (no overwrite: there is no UPDATE policy);
--       read    a finished version they may open (the current one: whoever reads the document; an
--               older one: documents admins only), or their own unfinished upload;
--       delete  never (versions are kept; there is no DELETE policy);
--     files leave Storage only through the app's route /app/documents/files/<version id>, which asks
--     open_document_version on every request;
--   * versions are append-only: replacing a file adds a version; a finished version never changes;
--   * expiry reminders 30 / 7 / 1 days before and on the last valid day (the same steps as 7b, in the
--     document location's time zone, the organization's for an organization-wide one), once per
--     (document, expires_on, step), to the documents admins of the document's scope;
--   * per-person write limits (PT429); at most 100 document.expiring events per location (per
--     organization for organization-wide documents) per clock hour.
--
--   document_categories   per-organization kinds of document (seeded for every organization:
--                         emergency action plan, employee handbook, staff manual, policy, safety, SOP,
--                         permit, inspection certificate, insurance, warranty, other)
--   documents             one document of a location, or of the whole organization (location_id null):
--                         category, title, description, audience (everyone / admins), expires_on (the
--                         last valid day, or null), current_version_no (0 until its first file is in),
--                         archived_at
--   document_versions     append-only: one file of a document. status pending (reserved, uploading)
--                         -> ready (version_no, size, eTag set). Old versions stay.
--   private.document_expiry_reminders   the reminder ledger (unique document, expires_on, step)
--
-- Levels (module `documents`, seeded in 20261111000200: staff view / manager edit / admin admin):
--   view   open the current version of the documents for everyone of the locations where you have
--          it, and of the organization-wide ones (view at organization scope or at any location)
--   edit   the same as view (no extra rights in the pilot)
--   admin  at a location: add documents there, replace their file, set the expiry, archive; open
--          every version, and documents for admins, archived ones included. At organization scope:
--          the same for organization-wide documents. A documents admin at any location also reads
--          the organization-wide documents for admins (and their versions), without changing them.
--
-- Event (schema_version 1; not a workflow trigger):
--   document.expiring  entity documents; payload document_id, location_id, expires_on, step.
--
-- The sweep, public.emit_document_expiry_reminders, is meant to be called once a day by the records
-- job (/api/cron/records, with the qualification sweep of 20261222000200). This migration does not
-- schedule it: the records wiring migration adds the job (docs/plans/phase-7-records.md).
--
-- If the database has no storage schema (the plain-Postgres test stand-in without its storage stub),
-- the bucket and storage policies are skipped; everything else is created.

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261214000100, every earlier row kept (including the two rows of
-- 20261221000200, the function review fixes), slice 7c rows added. Slice 7a keeps its own list in
-- private.retention_write_limits(); slices 7d and 7e call consume_rate_limit directly.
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
    ('report_export',   30,   600),   -- record_incident_export (a PDF): 30 per 10 minutes
    -- Function review fixes (20261221000200)
    ('profile_edit',    30,   600),   -- update_own_profile: 30 per 10 minutes
    ('person_create',   60,   600),   -- create_person_with_assignment: 60 per 10 minutes
    -- Slice 7c (20261222000300)
    ('document_edit',   60,   600),   -- create_document (a replay is free), update_document, archive_document: 60 per 10 minutes
    ('document_upload', 30,   600)    -- begin_document_version (a replay is free): 30 per 10 minutes
$$;

-- At most this many bytes per file (25 MB). The bucket carries the same limit.
create function private.max_document_bytes()
returns integer language sql immutable set search_path = '' as $$ select 26214400 $$;
-- A reserved version may be uploaded and finished for this long (a 25 MB file on a slow line).
create function private.document_upload_window()
returns interval language sql immutable set search_path = '' as $$ select interval '30 minutes' $$;
-- At most this many unfinished reservations per document at a time.
create function private.max_pending_document_versions()
returns integer language sql immutable set search_path = '' as $$ select 5 $$;
-- At most this many documents (not archived) per organization, and versions per document.
create function private.max_documents_per_organization()
returns integer language sql immutable set search_path = '' as $$ select 5000 $$;
create function private.max_versions_per_document()
returns integer language sql immutable set search_path = '' as $$ select 200 $$;
-- At most this many document.expiring events per location (organization-wide documents: per
-- organization) per clock hour.
create function private.max_document_expiry_events_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 100 $$;
-- The file types a document may have, with the extension its stored file gets.
create function private.document_file_types()
returns table (mime_type text, ext text)
language sql immutable set search_path = '' as $$
  values
    ('application/pdf', 'pdf'),
    ('application/msword', 'doc'),
    ('application/vnd.openxmlformats-officedocument.wordprocessingml.document', 'docx'),
    ('application/vnd.ms-excel', 'xls'),
    ('application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', 'xlsx'),
    ('application/vnd.ms-powerpoint', 'ppt'),
    ('application/vnd.openxmlformats-officedocument.presentationml.presentation', 'pptx'),
    ('text/plain', 'txt'),
    ('text/csv', 'csv'),
    ('image/png', 'png'),
    ('image/jpeg', 'jpg')
$$;
revoke all on function private.max_document_bytes(), private.document_upload_window(),
  private.max_pending_document_versions(), private.max_documents_per_organization(),
  private.max_versions_per_document(), private.max_document_expiry_events_per_hour(),
  private.document_file_types()
from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- document_categories -----------------------------------------------------------------
create table public.document_categories (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  key text not null check (key ~ '^[a-z][a-z0-9_]{0,62}$'),
  label text not null check (char_length(label) between 1 and 100 and label = btrim(label)),
  sort_order integer not null default 0 check (sort_order between 0 and 100000),
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (organization_id, key)
);

-- documents -----------------------------------------------------------------------------
create table public.documents (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid,                          -- null = the whole organization
  category_id uuid not null,
  title text not null check (char_length(title) between 1 and 200 and title = btrim(title)),
  description text check (description is null or char_length(description) between 1 and 2000),
  audience text not null default 'everyone' check (audience in ('everyone', 'admins')),
  expires_on date,                           -- the last valid day, or null (does not expire)
  current_version_no integer not null default 0 check (current_version_no between 0 and 200),
  created_by_person_id uuid not null,
  client_submission_id uuid not null,        -- the app's id for a retry; unique per creator
  archived_at timestamptz,
  archived_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (created_by_person_id, client_submission_id),
  constraint documents_archived_by check (archived_by_person_id is null or archived_at is not null),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (category_id, organization_id) references public.document_categories (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (archived_by_person_id, organization_id) references public.people (id, organization_id)
);
create index documents_scope_idx on public.documents (organization_id, location_id, archived_at);
create index documents_location_idx on public.documents (location_id, organization_id) where location_id is not null;
create index documents_category_idx on public.documents (category_id, organization_id);
create index documents_created_by_idx on public.documents (created_by_person_id, organization_id);
create index documents_archived_by_idx on public.documents (archived_by_person_id, organization_id)
  where archived_by_person_id is not null;
create index documents_expires_idx on public.documents (expires_on) where expires_on is not null and archived_at is null;

-- document_versions ---------------------------------------------------------------------
create table public.document_versions (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  document_id uuid not null,
  version_no integer check (version_no is null or version_no between 1 and 200),   -- set when finished
  storage_path text not null unique,
  file_name text not null check (char_length(file_name) between 1 and 200 and file_name = btrim(file_name)
                                 and file_name !~ '[/\\[:cntrl:]]'),
  mime_type text not null check (char_length(mime_type) between 1 and 100),
  byte_size integer not null check (byte_size between 1 and 26214400),               -- declared at reserve, checked at finish
  object_etag text check (object_etag is null or char_length(object_etag) <= 200),   -- the finished file's eTag
  status text not null default 'pending' check (status in ('pending', 'ready')),
  uploaded_by_person_id uuid not null,
  client_submission_id uuid not null,
  ready_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (uploaded_by_person_id, client_submission_id),
  unique (document_id, version_no),
  constraint document_versions_path check (storage_path like organization_id::text || '/' || document_id::text || '/' || id::text || '.%'),
  constraint document_versions_ready check ((status = 'ready') = (ready_at is not null)
                                            and (status = 'ready') = (version_no is not null)),
  foreign key (document_id, organization_id) references public.documents (id, organization_id) on delete cascade,
  foreign key (uploaded_by_person_id, organization_id) references public.people (id, organization_id)
);
create index document_versions_org_idx on public.document_versions (organization_id, created_at);
create index document_versions_document_idx on public.document_versions (document_id, organization_id, status);
create index document_versions_uploader_idx on public.document_versions (uploaded_by_person_id, organization_id);

-- The reminder ledger (private: no API role reads or writes it). A row leaves with its document.
create table private.document_expiry_reminders (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  document_id uuid not null references public.documents (id) on delete cascade,
  expires_on date not null check (isfinite(expires_on)),
  step integer not null check (step in (30, 7, 1, 0)),
  event_id uuid,                       -- the document.expiring event (not a reference)
  created_at timestamptz not null default now(),
  unique (document_id, expires_on, step)
);
create index document_expiry_reminders_org_idx on private.document_expiry_reminders (organization_id, created_at);
alter table private.document_expiry_reminders enable row level security;
revoke all on table private.document_expiry_reminders from public, anon, authenticated, service_role;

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
      and c.relname in ('document_categories', 'documents', 'document_versions')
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
-- Triggers: timestamps, immutable columns, append-only versions, audit
-- ===========================================================================
create trigger document_categories_timestamps before insert or update on public.document_categories
  for each row execute function private.tg_set_timestamps();
create trigger document_categories_immutable before update on public.document_categories
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'key');
create trigger documents_timestamps before insert or update on public.documents
  for each row execute function private.tg_set_timestamps();
create trigger documents_immutable before update on public.documents
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'created_by_person_id', 'client_submission_id');
create trigger document_versions_timestamps before insert or update on public.document_versions
  for each row execute function private.tg_set_timestamps();
create trigger document_versions_immutable before update on public.document_versions
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'document_id', 'storage_path', 'file_name', 'mime_type', 'byte_size',
    'uploaded_by_person_id', 'client_submission_id');

-- A finished version never changes, for every role (the owner included); a reserved one only becomes
-- finished. DELETE and TRUNCATE raise; a DELETE passes only as the cascade of deleting its document
-- (or its organization).
create function private.tg_document_versions_append_only()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.status = 'ready' then
    raise exception 'document versions are append-only (UPDATE of a finished version blocked)'
      using errcode = 'insufficient_privilege';
  end if;
  return new;
end;
$$;
revoke all on function private.tg_document_versions_append_only() from public, anon, authenticated;
create trigger document_versions_append_only before update on public.document_versions
  for each row execute function private.tg_document_versions_append_only();
create trigger document_versions_append_only_delete before delete on public.document_versions
  for each row execute function private.tg_append_only('public.documents', 'document_id');
create trigger document_versions_append_only_truncate before truncate on public.document_versions
  for each statement execute function private.tg_append_only();

do $$
begin
  perform private.enable_audit('public.document_categories');
  perform private.enable_audit('public.documents');
  perform private.enable_audit('public.document_versions');
end;
$$;

-- ===========================================================================
-- Default document categories, for every organization now and every new one. A trigger of its
-- own (not a change to private.tg_organization_bootstrap), so no other slice's change to that
-- function can drop it.
-- ===========================================================================
create function private.seed_document_categories(p_organization_id uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  insert into public.document_categories (organization_id, key, label, sort_order)
  select p_organization_id, v.key, v.label, v.sort_order
  from (values
    ('emergency_action_plan',  'Emergency action plan',  10),
    ('employee_handbook',      'Employee handbook',      20),
    ('staff_manual',           'Staff manual',           30),
    ('policy',                 'Policy',                 40),
    ('safety',                 'Safety',                 50),
    ('sop',                    'SOP',                    60),
    ('permit',                 'Permit',                 70),
    ('inspection_certificate', 'Inspection certificate', 80),
    ('insurance',              'Insurance',              90),
    ('warranty',               'Warranty',               95),
    ('other',                  'Other',                  100)) v (key, label, sort_order)
  on conflict (organization_id, key) do nothing
$$;
revoke all on function private.seed_document_categories(uuid) from public, anon, authenticated;

create function private.tg_organization_document_categories()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.seed_document_categories(new.id);
  return null;
end;
$$;
revoke all on function private.tg_organization_document_categories() from public, anon, authenticated;
create trigger organizations_document_categories after insert on public.organizations
  for each row execute function private.tg_organization_document_categories();

-- Backfill every organization that exists now (the two mock ones included).
select private.seed_document_categories(o.id) from public.organizations o;

-- Seeded module defaults (plan): documents view / edit / admin (already so since 20261111000200;
-- restated so the plan's levels hold whatever happened since).
update public.role_default_permissions d set level = v.level::public.permission_level
from public.roles r, (values ('staff', 'documents', 'view'), ('manager', 'documents', 'edit'),
                             ('admin', 'documents', 'admin'))
                     v (role_key, module_key, level)
where d.role_id = r.id and r.organization_id is null and r.key = v.role_key and d.module_key = v.module_key
  and d.level is distinct from v.level::public.permission_level;

-- ===========================================================================
-- Access helpers (policies, storage policies and RPCs; all return false, never null)
-- ===========================================================================

-- May the caller manage (add, replace, set expiry, archive) documents of this scope: documents admin
-- at the location, or at organization scope for an organization-wide document.
create function private.can_manage_documents(p_organization_id uuid, p_location_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(public.has_permission(p_organization_id, p_location_id, 'documents', 'admin'), false)
$$;

-- Is the caller a documents admin for reading this scope: at the location, or, for an
-- organization-wide document, at organization scope or at any location of the organization.
create function private.is_documents_admin_for(p_organization_id uuid, p_location_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(case when p_location_id is null
                       then private.has_permission_anywhere(p_organization_id, 'documents', 'admin')
                       else public.has_permission(p_organization_id, p_location_id, 'documents', 'admin') end, false)
$$;

-- May the caller read this document row: a documents admin for its scope (every document there,
-- archived and admins-only ones included, and those with no file yet); otherwise documents >= view in
-- its scope (organization-wide: at organization scope or at any location), for a document for
-- everyone, not archived, with a finished file.
create function private.can_read_document(
  p_organization_id uuid, p_location_id uuid, p_audience text, p_archived_at timestamptz, p_current_version_no integer)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    private.is_documents_admin_for(p_organization_id, p_location_id)
    or (p_audience = 'everyone' and p_archived_at is null and p_current_version_no > 0
        and case when p_location_id is null
                 then private.has_permission_anywhere(p_organization_id, 'documents', 'view')
                 else public.has_permission(p_organization_id, p_location_id, 'documents', 'view') end),
    false)
$$;

-- May the caller read this finished version: the current version of a document they read; any
-- version as a documents admin for its scope.
create function private.can_read_document_version(p_document_id uuid, p_version_no integer)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select private.is_documents_admin_for(d.organization_id, d.location_id)
        or (p_version_no = d.current_version_no
            and private.can_read_document(d.organization_id, d.location_id, d.audience, d.archived_at, d.current_version_no))
    from public.documents d where d.id = p_document_id), false)
$$;

-- May the caller read the categories of this organization: documents >= view somewhere in it.
create function private.can_read_document_categories(p_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(private.has_permission_anywhere(p_organization_id, 'documents', 'view'), false)
$$;

revoke all on function
  private.can_manage_documents(uuid, uuid),
  private.is_documents_admin_for(uuid, uuid),
  private.can_read_document(uuid, uuid, text, timestamptz, integer),
  private.can_read_document_version(uuid, integer),
  private.can_read_document_categories(uuid)
from public, anon, authenticated;
grant execute on function
  private.can_manage_documents(uuid, uuid),
  private.is_documents_admin_for(uuid, uuid),
  private.can_read_document(uuid, uuid, text, timestamptz, integer),
  private.can_read_document_version(uuid, integer),
  private.can_read_document_categories(uuid)
to authenticated;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.document_categories enable row level security;
alter table public.documents enable row level security;
alter table public.document_versions enable row level security;

create policy document_categories_select on public.document_categories for select to authenticated
  using (private.can_read_document_categories(organization_id));
create policy documents_select on public.documents for select to authenticated
  using (private.can_read_document(organization_id, location_id, audience, archived_at, current_version_no));
-- Finished versions the caller may read, and their own reserved uploads (so the app can tell an upload
-- is waiting) while they may still manage that document.
create policy document_versions_select on public.document_versions for select to authenticated
  using ((status = 'ready' and private.can_read_document_version(document_id, version_no))
         or (status = 'pending' and uploaded_by_person_id in (select private.my_person_ids())
             and exists (select 1 from public.documents d
                         where d.id = document_id and private.can_manage_documents(d.organization_id, d.location_id))));

revoke all on table public.document_categories, public.documents, public.document_versions
  from public, anon, authenticated, service_role;
-- Reads only, for signed-in people. Every write is an RPC below.
grant select on table public.document_categories, public.documents, public.document_versions to authenticated;

-- ===========================================================================
-- Storage: the file's metadata (plpgsql, so it is created even without a storage schema)
-- ===========================================================================
-- The size, type and eTag of a file in the documents bucket (private.photo_object_info, 20261214000100,
-- reads any bucket).

-- Storage policy helpers (called by the storage.objects policies as the signed-in person).

-- Upload: a version the caller reserved in the last 30 minutes and has not finished, to its exact
-- path, while the caller may still manage the document and it is not archived.
create function private.storage_can_put_document(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select v.status = 'pending'
       and v.created_at > now() - private.document_upload_window()
       and v.uploaded_by_person_id in (select private.my_person_ids())
       and d.archived_at is null
       and private.can_manage_documents(d.organization_id, d.location_id)
    from public.document_versions v
    join public.documents d on d.id = v.document_id and d.organization_id = v.organization_id
    where v.storage_path = p_name), false)
$$;

-- Read: a finished version whose file is still the one that was finished (size and eTag), for those
-- who may read that version; the caller's own reserved upload.
create function private.storage_can_get_document(p_name text, p_metadata jsonb)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select case
             when v.status = 'pending' then
               v.created_at > now() - private.document_upload_window()
               and v.uploaded_by_person_id in (select private.my_person_ids())
             when not private.photo_file_matches(p_metadata, v.byte_size, v.object_etag) then false
             else private.can_read_document_version(v.document_id, v.version_no)
           end
    from public.document_versions v where v.storage_path = p_name), false)
$$;

revoke all on function
  private.storage_can_put_document(text),
  private.storage_can_get_document(text, jsonb)
from public, anon, authenticated;
grant execute on function
  private.storage_can_put_document(text),
  private.storage_can_get_document(text, jsonb)
to authenticated;

-- ===========================================================================
-- Bucket and storage.objects policies (only where a storage schema exists)
-- ===========================================================================
do $$
begin
  if to_regclass('storage.buckets') is null or to_regclass('storage.objects') is null then
    raise notice 'no storage schema: documents bucket and storage policies skipped';
    return;
  end if;

  execute $sql$
    insert into storage.buckets (id, name, public) values ('documents', 'documents', false)
    on conflict (id) do update set public = false
  $sql$;
  if exists (select 1 from pg_catalog.pg_attribute
             where attrelid = 'storage.buckets'::regclass and attname = 'file_size_limit' and not attisdropped) then
    execute $sql$ update storage.buckets set file_size_limit = 26214400 where id = 'documents' $sql$;
  end if;
  if exists (select 1 from pg_catalog.pg_attribute
             where attrelid = 'storage.buckets'::regclass and attname = 'allowed_mime_types' and not attisdropped) then
    execute $sql$
      update storage.buckets set allowed_mime_types = (select array_agg(t.mime_type order by t.mime_type)
                                                       from private.document_file_types() t)
      where id = 'documents'
    $sql$;
  end if;

  -- Every policy names its bucket. No UPDATE policy (a file is never overwritten or moved) and no
  -- DELETE policy (versions are kept).
  execute $sql$
    create policy rr_documents_insert on storage.objects for insert to authenticated
      with check (bucket_id = 'documents' and private.storage_can_put_document(name))
  $sql$;
  execute $sql$
    create policy rr_documents_select on storage.objects for select to authenticated
      using (bucket_id = 'documents' and private.storage_can_get_document(name, metadata))
  $sql$;
end;
$$;

-- ===========================================================================
-- RPCs (authenticated)
-- ===========================================================================

-- Add a document (no file yet: add one with begin_document_version). p_location_id null = for the
-- whole organization. Needs documents admin there (organization scope for an organization-wide one).
-- The same person sending the same submission id again gets the first document back (nothing written,
-- no write limit used). Refusals: 42501 not signed in / not allowed (also another organization's
-- location or category, or the module off at the location); 22023 for the checks below.
create function public.create_document(
  p_organization_id uuid, p_location_id uuid, p_category_id uuid, p_title text, p_description text,
  p_audience text, p_expires_on date, p_client_submission_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_me uuid;
  v_prev public.documents%rowtype;
  v_id uuid;
  v_title text := btrim(coalesce(p_title, ''));
  v_desc text := nullif(btrim(coalesce(p_description, '')), '');
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_organization_id is null
     or (p_location_id is not null and not exists (select 1 from public.locations l
                                                   where l.id = p_location_id and l.organization_id = p_organization_id))
     or not private.can_manage_documents(p_organization_id, p_location_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(p_organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a submission id is required' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_prev from public.documents d
  where d.created_by_person_id = v_me and d.client_submission_id = p_client_submission_id;
  if found then
    if v_prev.organization_id <> p_organization_id or v_prev.location_id is distinct from p_location_id then
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    return v_prev.id;
  end if;
  perform private.enforce_write_limit('document_edit');
  if p_location_id is not null
     and exists (select 1 from public.locations l where l.id = p_location_id and l.archived_at is not null) then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if not exists (select 1 from public.document_categories c
                 where c.id = p_category_id and c.organization_id = p_organization_id and c.archived_at is null) then
    raise exception 'choose a category' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_title) not between 1 and 200 then
    raise exception 'enter a title (1 to 200 characters)' using errcode = 'invalid_parameter_value';
  end if;
  if v_desc is not null and char_length(v_desc) > 2000 then
    raise exception 'the description is at most 2000 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_audience is null or p_audience not in ('everyone', 'admins') then
    raise exception 'choose who can see it' using errcode = 'invalid_parameter_value';
  end if;
  if p_expires_on is not null and not isfinite(p_expires_on) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) from public.documents d where d.organization_id = p_organization_id and d.archived_at is null)
     >= private.max_documents_per_organization() then
    raise exception 'this organization has % documents already; archive some first',
      private.max_documents_per_organization() using errcode = 'invalid_parameter_value';
  end if;
  insert into public.documents (organization_id, location_id, category_id, title, description, audience, expires_on,
                                created_by_person_id, client_submission_id)
  values (p_organization_id, p_location_id, p_category_id, v_title, v_desc, p_audience, p_expires_on, v_me,
          p_client_submission_id)
  returning id into v_id;
  return v_id;
end;
$$;

-- Change a document's category, title, description, audience and expiry (null = does not expire). A
-- new expiry date starts its reminders afresh. Needs documents admin for its scope; not on an archived
-- document. Refusals: 42501 not allowed; 22023 as create_document, "this document is archived", "no
-- change".
create function public.update_document(
  p_document_id uuid, p_category_id uuid, p_title text, p_description text, p_audience text, p_expires_on date)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_d public.documents%rowtype;
  v_title text := btrim(coalesce(p_title, ''));
  v_desc text := nullif(btrim(coalesce(p_description, '')), '');
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_d from public.documents d where d.id = p_document_id for update;
  if not found or not private.can_manage_documents(v_d.organization_id, v_d.location_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('document_edit');
  if v_d.archived_at is not null then
    raise exception 'this document is archived' using errcode = 'invalid_parameter_value';
  end if;
  if not exists (select 1 from public.document_categories c
                 where c.id = p_category_id and c.organization_id = v_d.organization_id
                   and (c.archived_at is null or c.id = v_d.category_id)) then
    raise exception 'choose a category' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_title) not between 1 and 200 then
    raise exception 'enter a title (1 to 200 characters)' using errcode = 'invalid_parameter_value';
  end if;
  if v_desc is not null and char_length(v_desc) > 2000 then
    raise exception 'the description is at most 2000 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_audience is null or p_audience not in ('everyone', 'admins') then
    raise exception 'choose who can see it' using errcode = 'invalid_parameter_value';
  end if;
  if p_expires_on is not null and not isfinite(p_expires_on) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
  update public.documents
  set category_id = p_category_id, title = v_title, description = v_desc, audience = p_audience, expires_on = p_expires_on
  where id = v_d.id;
end;
$$;

-- Archive (p_archived true) or restore a document. Needs documents admin for its scope. Archiving an
-- archived document (or restoring a live one) does nothing. Refusals: 42501 not allowed.
create function public.archive_document(p_document_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_d public.documents%rowtype;
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_d from public.documents d where d.id = p_document_id for update;
  if not found or not private.can_manage_documents(v_d.organization_id, v_d.location_id) or p_archived is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if (v_d.archived_at is not null) = p_archived then
    return;
  end if;
  v_me := public.current_person_id(v_d.organization_id);
  if p_archived and v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('document_edit');
  if p_archived then
    update public.documents set archived_at = now(), archived_by_person_id = v_me where id = v_d.id;
  else
    if (select count(*) from public.documents d where d.organization_id = v_d.organization_id and d.archived_at is null)
       >= private.max_documents_per_organization() then
      raise exception 'this organization has % documents already; archive some first',
        private.max_documents_per_organization() using errcode = 'invalid_parameter_value';
    end if;
    update public.documents set archived_at = null, archived_by_person_id = null where id = v_d.id;
  end if;
end;
$$;

-- Reserve a new version (the first file, or a replacement) of a document: returns its id and the exact
-- Storage path to upload to (bucket documents, within 30 minutes). The file name is what the reader's
-- download is called; the type must be one of private.document_file_types() and the size 1 byte to
-- 25 MB (both checked again against the uploaded file at finish). The same person sending the same
-- submission id again gets the first reservation back (nothing written, no write limit used).
-- Refusals: 42501 not allowed (unknown document, no right, the module off); 22023 "a submission id is
-- required" / "this document is archived" / "that file type is not allowed" / "a file is at most 25 MB"
-- / "enter a file name (1 to 200 characters)" / "this upload took too long; add the file again" /
-- "this document has 200 versions already" / "wait for the other uploads of this document to finish".
create function public.begin_document_version(
  p_document_id uuid, p_file_name text, p_mime_type text, p_byte_size integer, p_client_submission_id uuid)
returns table (version_id uuid, storage_path text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_d public.documents%rowtype;
  v_me uuid;
  v_prev public.document_versions%rowtype;
  v_id uuid := gen_random_uuid();
  v_ext text;
  v_path text;
  v_name text := btrim(coalesce(p_file_name, ''));
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a submission id is required' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_d from public.documents d where d.id = p_document_id;
  if not found or not private.can_manage_documents(v_d.organization_id, v_d.location_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_d.organization_id);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  -- A replay of the same reservation.
  select * into v_prev from public.document_versions v
  where v.uploaded_by_person_id = v_me and v.client_submission_id = p_client_submission_id;
  if found then
    if v_prev.document_id <> v_d.id then
      raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
    end if;
    if v_prev.status = 'pending' and v_prev.created_at <= now() - private.document_upload_window() then
      raise exception 'this upload took too long; add the file again' using errcode = 'invalid_parameter_value';
    end if;
    return query select v_prev.id, v_prev.storage_path;
    return;
  end if;
  perform private.enforce_write_limit('document_upload');
  if v_d.archived_at is not null then
    raise exception 'this document is archived' using errcode = 'invalid_parameter_value';
  end if;
  select t.ext into v_ext from private.document_file_types() t where t.mime_type = p_mime_type;
  if v_ext is null then
    raise exception 'that file type is not allowed' using errcode = 'invalid_parameter_value';
  end if;
  if p_byte_size is null or p_byte_size < 1 or p_byte_size > private.max_document_bytes() then
    raise exception 'a file is at most 25 MB' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_name) not between 1 and 200 or v_name ~ '[/\\[:cntrl:]]' then
    raise exception 'enter a file name (1 to 200 characters)' using errcode = 'invalid_parameter_value';
  end if;
  -- One reservation at a time per document, so the counts below hold.
  perform 1 from public.documents d where d.id = v_d.id for update;
  if (select count(*) from public.document_versions v where v.document_id = v_d.id and v.status = 'ready')
     >= private.max_versions_per_document() then
    raise exception 'this document has % versions already', private.max_versions_per_document()
      using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) from public.document_versions v
      where v.document_id = v_d.id and v.status = 'pending' and v.created_at > now() - private.document_upload_window())
     >= private.max_pending_document_versions() then
    raise exception 'wait for the other uploads of this document to finish' using errcode = 'invalid_parameter_value';
  end if;
  v_path := v_d.organization_id::text || '/' || v_d.id::text || '/' || v_id::text || '.' || v_ext;
  insert into public.document_versions (id, organization_id, document_id, storage_path, file_name, mime_type, byte_size,
                                        uploaded_by_person_id, client_submission_id)
  values (v_id, v_d.organization_id, v_d.id, v_path, v_name, p_mime_type, p_byte_size, v_me, p_client_submission_id);
  return query select v_id, v_path;
end;
$$;

-- Finish a reserved version once its file is in Storage: the file must be there, of the declared type
-- and the declared size (at most 25 MB). It becomes the document's newest version (version_no = the
-- next number) and its current one. Only its uploader, within 30 minutes, while they may still manage
-- the document. Finishing a finished version again returns its number and changes nothing.
-- Refusals: 42501 not allowed; 22023 "the file did not arrive" / "the file is not what was sent; add
-- it again" / "this upload took too long; add the file again" / "this document is archived".
create function public.finish_document_version(p_version_id uuid)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_v public.document_versions%rowtype;
  v_d public.documents%rowtype;
  v_size bigint;
  v_mime text;
  v_etag text;
  v_no integer;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_v from public.document_versions v where v.id = p_version_id;
  if not found or v_v.uploaded_by_person_id not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  -- The document first, then the version: the same order as begin_document_version.
  select * into v_d from public.documents d where d.id = v_v.document_id for update;
  select * into v_v from public.document_versions v where v.id = p_version_id for update;
  if v_v.status = 'ready' then
    return v_v.version_no;
  end if;
  if not private.can_manage_documents(v_d.organization_id, v_d.location_id) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if v_v.created_at <= now() - private.document_upload_window() then
    raise exception 'this upload took too long; add the file again' using errcode = 'invalid_parameter_value';
  end if;
  if v_d.archived_at is not null then
    raise exception 'this document is archived' using errcode = 'invalid_parameter_value';
  end if;
  select o.byte_size, o.mime_type, o.etag into v_size, v_mime, v_etag
  from private.photo_object_info('documents', v_v.storage_path) o;
  if v_size is null then
    raise exception 'the file did not arrive' using errcode = 'invalid_parameter_value';
  end if;
  if v_mime is distinct from v_v.mime_type or v_size <> v_v.byte_size or v_size > private.max_document_bytes() then
    raise exception 'the file is not what was sent; add it again' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_etag) > 200 then
    v_etag := null;
  end if;
  v_no := coalesce((select max(v.version_no) from public.document_versions v where v.document_id = v_d.id), 0) + 1;
  if v_no > private.max_versions_per_document() then
    raise exception 'this document has % versions already', private.max_versions_per_document()
      using errcode = 'invalid_parameter_value';
  end if;
  update public.document_versions set status = 'ready', ready_at = now(), version_no = v_no, object_etag = v_etag
  where id = v_v.id;
  update public.documents set current_version_no = v_no where id = v_d.id;
  return v_no;
end;
$$;

-- Open a finished version to send it: its Storage path, file name, type and size. The current version:
-- whoever reads the document; an older one: documents admins for its scope. Anyone else, an unknown
-- id, or a version not finished: 42501. A file that changed since it was finished: 22023 "this file has
-- changed since it was added".
create function public.open_document_version(p_version_id uuid)
returns table (storage_path text, file_name text, mime_type text, byte_size integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_v public.document_versions%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_v from public.document_versions v where v.id = p_version_id;
  if not found or v_v.status <> 'ready' or not private.can_read_document_version(v_v.document_id, v_v.version_no) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from private.photo_object_info('documents', v_v.storage_path) o
                 where o.byte_size = v_v.byte_size and o.etag is not distinct from v_v.object_etag) then
    raise exception 'this file has changed since it was added' using errcode = 'invalid_parameter_value';
  end if;
  return query select v_v.storage_path, v_v.file_name, v_v.mime_type, v_v.byte_size;
end;
$$;

revoke all on function
  public.create_document(uuid, uuid, uuid, text, text, text, date, uuid),
  public.update_document(uuid, uuid, text, text, text, date),
  public.archive_document(uuid, boolean),
  public.begin_document_version(uuid, text, text, integer, uuid),
  public.finish_document_version(uuid),
  public.open_document_version(uuid)
from public, anon, authenticated, service_role;
grant execute on function
  public.create_document(uuid, uuid, uuid, text, text, text, date, uuid),
  public.update_document(uuid, uuid, text, text, text, date),
  public.archive_document(uuid, boolean),
  public.begin_document_version(uuid, text, text, integer, uuid),
  public.finish_document_version(uuid),
  public.open_document_version(uuid)
to authenticated;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a sub)
-- ===========================================================================

-- The local date today for a document: its location's time zone, or the organization's for an
-- organization-wide document.
create function private.document_today(p_organization_id uuid, p_location_id uuid)
returns date
language sql
stable
security definer
set search_path = ''
as $$
  select case when p_location_id is null then private.organization_today(p_organization_id)
              else (now() at time zone coalesce((select l.timezone from public.locations l where l.id = p_location_id),
                                                'UTC'))::date end
$$;
revoke all on function private.document_today(uuid, uuid) from public, anon, authenticated;

-- The documents admins of a document's scope: at the location (organization-scope admins included),
-- or at organization scope for an organization-wide document. Active, non-archived members.
create function private.document_admins(p_organization_id uuid, p_location_id uuid)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select p.id from public.people p
  where p.organization_id = p_organization_id and p.archived_at is null
    and private.person_is_active_member(p_organization_id, p.id)
    and coalesce(private.person_effective_level(p_organization_id, p.id, p_location_id, 'documents') = 'admin', false)
  order by p.id
$$;
revoke all on function private.document_admins(uuid, uuid) from public, anon, authenticated;

-- The daily document reminder sweep (/api/cron/records). Idempotent; concurrent runs share the work
-- through the unique ledger. Every document that is not archived, of an organization or a non-archived
-- location where documents is on, whose step is due today in its zone (steps 30 / 7 / 1 / 0, the rule of
-- 20261222000200) and not yet in the ledger, gets one ledger row and one document.expiring event, within
-- its location's (organization-wide: organization's) hourly cap of 100 (held back: no row, so a later
-- run sends it). At most p_limit (1 to 5000) per run, soonest expiry first. Returns the events emitted.
create function public.emit_document_expiry_reminders(p_limit integer default 500)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r record;
  v_row uuid;
  v_ev uuid;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  for v_r in
    with due as (
      select d.id, d.organization_id, d.location_id, d.expires_on,
             private.expiry_step_for((d.expires_on - private.document_today(d.organization_id, d.location_id))::integer) as step
      from public.documents d
      left join public.locations l on l.id = d.location_id and l.organization_id = d.organization_id
      where d.expires_on is not null and d.archived_at is null
        and d.expires_on between (now() at time zone 'UTC')::date - 2 and (now() at time zone 'UTC')::date + 32
        and (d.location_id is null or (l.archived_at is null and private.module_enabled_at(d.location_id, 'documents')))
    )
    select x.* from due x
    where x.step is not null
      and not exists (select 1 from private.document_expiry_reminders r
                      where r.document_id = x.id and r.expires_on = x.expires_on and r.step = x.step)
    order by x.expires_on, x.id
    limit p_limit
  loop
    continue when not public.consume_rate_limit('document.expiring',
                                                v_r.organization_id::text || ':' || coalesce(v_r.location_id::text, 'org'),
                                                private.max_document_expiry_events_per_hour(), 3600);
    v_row := null;
    insert into private.document_expiry_reminders (organization_id, document_id, expires_on, step)
    values (v_r.organization_id, v_r.id, v_r.expires_on, v_r.step)
    on conflict (document_id, expires_on, step) do nothing
    returning id into v_row;
    continue when v_row is null;
    v_ev := private.emit_event(
      v_r.organization_id, v_r.location_id, 'document.expiring', 'documents', v_r.id,
      jsonb_build_object('document_id', v_r.id, 'location_id', v_r.location_id, 'expires_on', v_r.expires_on,
                         'step', v_r.step));
    update private.document_expiry_reminders set event_id = v_ev where id = v_row;
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

-- What a document.expiring event is about, as it is now: the document's title (an admin-written label)
-- and category, its location's name (null: the whole organization), the expiry date and step of the
-- event, the days left today in its zone and that zone. Never a description or a file name.
create function public.worker_document_for_event(p_event_id uuid)
returns table (document_id uuid, location_id uuid, title text, category_label text, location_name text,
               expires_on date, step integer, days_left integer, timezone text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select d.id, d.location_id, d.title, c.label, l.name, (e.payload ->> 'expires_on')::date,
         (e.payload ->> 'step')::integer,
         ((e.payload ->> 'expires_on')::date - private.document_today(d.organization_id, d.location_id))::integer,
         coalesce(l.timezone,
                  (select s.default_timezone from public.organization_settings s where s.organization_id = d.organization_id),
                  'UTC')
  from public.outbox_events e
  join public.documents d on d.id = e.entity_id and d.organization_id = e.organization_id
  join public.document_categories c on c.id = d.category_id and c.organization_id = d.organization_id
  left join public.locations l on l.id = d.location_id and l.organization_id = d.organization_id
  where e.id = p_event_id and e.type = 'document.expiring' and e.entity_table = 'documents';
end;
$$;

-- Who to tell about a document.expiring event: 'documents_admin', the documents admins of its scope
-- (see private.document_admins), while the document is not archived and still has that expiry date.
create function public.worker_document_expiry_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_d public.documents%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.type <> 'document.expiring' or v_ev.entity_table <> 'documents' then
    return;
  end if;
  select * into v_d from public.documents d where d.id = v_ev.entity_id and d.organization_id = v_ev.organization_id;
  if not found or v_d.archived_at is not null or v_d.expires_on is null
     or v_d.expires_on::text is distinct from (v_ev.payload ->> 'expires_on') then
    return;
  end if;
  return query
  select a, 'documents_admin'::text from private.document_admins(v_d.organization_id, v_d.location_id) a;
end;
$$;

revoke all on function
  public.emit_document_expiry_reminders(integer),
  public.worker_document_for_event(uuid),
  public.worker_document_expiry_recipients(uuid)
from public, anon, authenticated;
grant execute on function
  public.emit_document_expiry_reminders(integer),
  public.worker_document_for_event(uuid),
  public.worker_document_expiry_recipients(uuid)
to service_role;
