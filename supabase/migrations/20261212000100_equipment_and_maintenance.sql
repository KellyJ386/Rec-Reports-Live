-- Phase 5 slice 5b: equipment and maintenance (modules `equipment` and `maintenance`, domain
-- `maintenance`; docs/plans/phase-5.md "Slice 5b"). One asset list for checklists, maintenance and
-- (later) checkout. Built with the Phase 4 and 5a review lessons from the start:
--   * every write is a SECURITY DEFINER RPC (search_path '', in-body checks); tenants get SELECT
--     policies only and service_role gets no SELECT on any table here (the worker calls the
--     functions at the end of this file);
--   * a problem report takes a required client_submission_id: the same person sending it again for
--     the same location gets the first request back and nothing is written;
--   * per-person write limits (PT429) below the per-location hourly cap of maintenance.requested;
--     the cap itself is silent (the request saves with events_capped = true);
--   * events carry ids, kinds, dates and times only, never a summary, a note, a title or a name;
--   * staff free text (request summaries, decline reasons, work order descriptions, notes, parts
--     used) is redacted in the audit log;
--   * every loop is bounded; every level check goes through has_permission /
--     person_effective_level, so a module switched off at a location refuses there.
--
--   asset_categories     per-organization choices for assets (seeded for every organization)
--   assets               equipment at a location, optionally in a space: tag unique per organization
--                        among active assets (case-insensitive), status in service / out of service /
--                        retired
--   maintenance_requests a problem reported by staff (summary, urgency, optional space and asset);
--                        an admin declines it with a reason or accepts it by opening a work order
--   work_orders          one job with one owner (assigned_person_id); from a request, a failed
--                        checklist item, a preventive plan or made by hand. Unique per request, per
--                        (checklist run, item key) and per (plan, due date)
--   work_order_updates   append-only history: created, assignments, notes, status changes, parts used
--   maintenance_plans    preventive maintenance of an asset every N days / weeks / months; a sweep
--                        opens one work order per plan and due date
--   checklist_runs (changed)   unique (id, organization_id, location_id), so a work order made from
--                        a failed item stays at the run's location
--   form fields (changed)      a pass_fail field may carry fail_creates_work_order (and an optional
--                        asset_id, checked at save and publish to be an active asset of the form's
--                        organization, at the form's location when it has one; checklists only)
--
-- Modules (keys seeded in 20261111000200; defaults staff / manager / admin):
--   equipment    (view / admin / admin)  view: see assets and categories; admin: add, edit, retire,
--                                        mark out of service, archive assets (categories: admin at
--                                        organization scope)
--   maintenance  (edit / admin / admin)  edit: report a problem and read your own requests; read
--                                        the work orders assigned to you and add notes, parts and
--                                        status (open / in progress / on hold / done) to them;
--                                        admin: every request and work order at the location,
--                                        decline, accept (open a work order), create, assign,
--                                        cancel, preventive plans, the admin home counts
--
-- Wall (Rink Reports rule, Dec 2, 2026): incidents and accidents never create, link to or show a
-- maintenance request or a work order. No table here has a column or foreign key that names an
-- incident table, and no incident table one that names a table here; supabase/tests/database/490
-- checks the catalog for any foreign key path between them and for any incident function that
-- mentions them.
--
-- Events (schema_version 1; ids, kinds, dates and times only; none is a workflow trigger):
--   maintenance.requested   report_maintenance_problem: request_id, location_id, space_id, asset_id,
--                           urgency, anchor_at. At most 30 per location per clock hour (the request
--                           saves with events_capped). Urgent ones notify the maintenance admins.
--   work_order.assigned     a work order gets a (new) owner: work_order_id, location_id,
--                           assigned_person_id, source, due_on, anchor_at. Notifies the owner.
--   work_order.completed    a work order is done for the first time: work_order_id, location_id,
--                           source, source_request_id, completed_at, anchor_at. Notifies whoever
--                           reported the request it came from. At most once per work order.
--   asset.out_of_service    set_asset_status: asset_id, location_id, space_id, anchor_at
--   asset.back_in_service   set_asset_status (out of service -> in service): the same
--   checklist.item_failed_maintenance  submit_checklist_run, once per failed pass_fail item marked
--                           fail_creates_work_order (at most 20 per run, and 60 per location per clock
--                           hour): run_id, location_id, space_id, item_key, asset_id, anchor_at.
--                           create_work_order_from_checklist_event opens exactly one work order per
--                           (run, item).

-- ===========================================================================
-- Limits and constants
-- ===========================================================================

-- Same signature as 20261211000200, every earlier row kept, Phase 5b rows added.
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
    ('maintenance_config', 120, 600)  -- save / archive maintenance plans: 120 per 10 minutes
$$;

-- At most this many asset categories (active and archived) per organization.
create function private.max_asset_categories()
returns integer language sql immutable set search_path = '' as $$ select 50 $$;
-- At most this many assets (active and archived) per location.
create function private.max_assets_per_location()
returns integer language sql immutable set search_path = '' as $$ select 5000 $$;
-- At most this many active maintenance plans per location.
create function private.max_maintenance_plans_per_location()
returns integer language sql immutable set search_path = '' as $$ select 500 $$;
-- At most this many maintenance.requested events per location per clock hour.
create function private.max_maintenance_requested_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 30 $$;
-- At most this many checklist.item_failed_maintenance events per location per clock hour.
create function private.max_checklist_work_orders_per_hour()
returns integer language sql immutable set search_path = '' as $$ select 60 $$;
-- Work order priorities and statuses.
create function private.work_order_priorities()
returns text[] language sql immutable set search_path = '' as $$ select array['low', 'normal', 'high', 'urgent'] $$;
-- The statuses a person moves a work order between (cancelled only through cancel_work_order).
create function private.work_order_working_statuses()
returns text[] language sql immutable set search_path = '' as $$ select array['open', 'in_progress', 'on_hold', 'done'] $$;

revoke all on function
  private.max_asset_categories(),
  private.max_assets_per_location(),
  private.max_maintenance_plans_per_location(),
  private.max_maintenance_requested_per_hour(),
  private.max_checklist_work_orders_per_hour(),
  private.work_order_priorities(),
  private.work_order_working_statuses()
from public, anon, authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

-- asset_categories ------------------------------------------------------------------
create table public.asset_categories (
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
create unique index asset_categories_active_label_key on public.asset_categories (organization_id, lower(label))
  where archived_at is null;

-- assets ------------------------------------------------------------------------------
create table public.assets (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  space_id uuid,                            -- a space of the same location
  category_id uuid not null,
  name text not null check (char_length(name) between 1 and 200 and name = btrim(name)),
  tag text check (tag is null or (char_length(tag) between 1 and 50 and tag = btrim(tag))),
  make text check (make is null or (char_length(make) between 1 and 100 and make = btrim(make))),
  model text check (model is null or (char_length(model) between 1 and 100 and model = btrim(model))),
  serial text check (serial is null or (char_length(serial) between 1 and 100 and serial = btrim(serial))),
  installed_on date,
  status text not null default 'in_service' check (status in ('in_service', 'out_of_service', 'retired')),
  out_of_service_reason text check (out_of_service_reason is null
                                    or (char_length(out_of_service_reason) between 1 and 500
                                        and out_of_service_reason = btrim(out_of_service_reason))),
  status_changed_at timestamptz,
  archived_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  constraint assets_reason_when_out check (out_of_service_reason is null or status = 'out_of_service'),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (category_id, organization_id) references public.asset_categories (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
-- A tag names one active asset per organization (case-insensitive).
create unique index assets_active_tag_key on public.assets (organization_id, lower(tag))
  where archived_at is null and tag is not null;
create index assets_location_idx on public.assets (organization_id, location_id);
create index assets_space_idx on public.assets (space_id, organization_id, location_id) where space_id is not null;
create index assets_category_idx on public.assets (category_id, organization_id);
create index assets_created_by_idx on public.assets (created_by_person_id, organization_id)
  where created_by_person_id is not null;
create index assets_out_of_service_idx on public.assets (organization_id, location_id, space_id)
  where status = 'out_of_service' and archived_at is null;

-- maintenance_requests --------------------------------------------------------------
create table public.maintenance_requests (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  space_id uuid,
  asset_id uuid,
  summary text not null check (char_length(summary) between 1 and 2000 and summary = btrim(summary)),
  urgency text not null default 'normal' check (urgency in ('low', 'normal', 'urgent')),
  status text not null default 'new' check (status in ('new', 'accepted', 'declined')),
  decline_reason text check (decline_reason is null
                             or (char_length(decline_reason) between 1 and 500 and decline_reason = btrim(decline_reason))),
  work_order_id uuid,                       -- the work order that accepted it (FK added below the work_orders table)
  reported_by_person_id uuid not null,
  client_submission_id uuid not null,       -- the app's id for an offline retry; unique per reporter
  events_capped boolean not null default false,
  triaged_at timestamptz,
  triaged_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (reported_by_person_id, client_submission_id),
  unique (work_order_id),
  constraint maintenance_requests_declined check ((status = 'declined') = (decline_reason is not null)),
  constraint maintenance_requests_accepted check ((status = 'accepted') = (work_order_id is not null)),
  constraint maintenance_requests_triaged check ((status = 'new') = (triaged_at is null)),
  constraint maintenance_requests_triaged_by check (triaged_by_person_id is null or status <> 'new'),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (asset_id, organization_id, location_id) references public.assets (id, organization_id, location_id),
  foreign key (reported_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (triaged_by_person_id, organization_id) references public.people (id, organization_id)
);
create index maintenance_requests_location_idx on public.maintenance_requests (organization_id, location_id, created_at);
create index maintenance_requests_space_idx on public.maintenance_requests (space_id, organization_id, location_id)
  where space_id is not null;
create index maintenance_requests_asset_idx on public.maintenance_requests (asset_id, organization_id, location_id)
  where asset_id is not null;
create index maintenance_requests_reported_by_idx on public.maintenance_requests (reported_by_person_id, organization_id);
create index maintenance_requests_triaged_by_idx on public.maintenance_requests (triaged_by_person_id, organization_id)
  where triaged_by_person_id is not null;
create index maintenance_requests_open_idx on public.maintenance_requests (organization_id, location_id, urgency)
  where status = 'new';

-- maintenance_plans -------------------------------------------------------------------
create table public.maintenance_plans (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,                -- the asset's location
  asset_id uuid not null,
  title text not null check (char_length(title) between 1 and 200 and title = btrim(title)),
  interval_count integer not null check (interval_count between 1 and 365),
  interval_unit text not null check (interval_unit in ('day', 'week', 'month')),
  next_due_on date not null,
  priority text not null default 'normal' check (priority in ('low', 'normal', 'high', 'urgent')),
  default_assignee_person_id uuid,
  archived_at timestamptz,
  created_by_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (asset_id, organization_id, location_id) references public.assets (id, organization_id, location_id),
  foreign key (default_assignee_person_id, organization_id) references public.people (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create index maintenance_plans_location_idx on public.maintenance_plans (organization_id, location_id);
create index maintenance_plans_asset_idx on public.maintenance_plans (asset_id, organization_id, location_id);
create index maintenance_plans_default_assignee_idx on public.maintenance_plans (default_assignee_person_id, organization_id)
  where default_assignee_person_id is not null;
create index maintenance_plans_created_by_idx on public.maintenance_plans (created_by_person_id, organization_id)
  where created_by_person_id is not null;
create index maintenance_plans_due_idx on public.maintenance_plans (next_due_on) where archived_at is null;

-- checklist_runs (changed): a work order made from a failed item pairs the run's location.
alter table public.checklist_runs add constraint checklist_runs_id_organization_id_location_id_key
  unique (id, organization_id, location_id);

-- work_orders -------------------------------------------------------------------------
create table public.work_orders (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  asset_id uuid,
  space_id uuid,
  source text not null check (source in ('request', 'checklist', 'preventive', 'manual')),
  source_request_id uuid,
  source_checklist_run_id uuid,
  source_item_key text check (source_item_key is null or source_item_key ~ '^[a-z][a-z0-9_]{0,62}$'),
  maintenance_plan_id uuid,
  plan_due_on date,
  title text not null check (char_length(title) between 1 and 200 and title = btrim(title)),
  description text check (description is null
                          or (char_length(description) between 1 and 2000 and description = btrim(description))),
  priority text not null default 'normal' check (priority in ('low', 'normal', 'high', 'urgent')),
  due_on date,
  assigned_person_id uuid,                  -- one owner
  status text not null default 'open' check (status in ('open', 'in_progress', 'on_hold', 'done', 'cancelled')),
  completed_at timestamptz,
  completed_by_person_id uuid,
  cancelled_at timestamptz,
  cancelled_by_person_id uuid,
  completed_event_id uuid,                  -- the work_order.completed event (once per work order; not a reference)
  created_by_person_id uuid,                -- null: made by the system (checklist, preventive)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, organization_id),
  unique (id, organization_id, location_id),
  unique (source_request_id),
  unique (source_checklist_run_id, source_item_key),
  unique (maintenance_plan_id, plan_due_on),
  constraint work_orders_source_request check ((source = 'request') = (source_request_id is not null)),
  constraint work_orders_source_checklist check (
    (source = 'checklist') = (source_checklist_run_id is not null)
    and (source_checklist_run_id is null) = (source_item_key is null)),
  constraint work_orders_source_preventive check (
    (source = 'preventive') = (maintenance_plan_id is not null)
    and (maintenance_plan_id is null) = (plan_due_on is null)),
  constraint work_orders_done check ((status = 'done') = (completed_at is not null)),
  constraint work_orders_done_by check (completed_by_person_id is null or status = 'done'),
  constraint work_orders_cancelled check ((status = 'cancelled') = (cancelled_at is not null)),
  constraint work_orders_cancelled_by check (cancelled_by_person_id is null or status = 'cancelled'),
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (asset_id, organization_id, location_id) references public.assets (id, organization_id, location_id),
  foreign key (space_id, organization_id, location_id) references public.spaces (id, organization_id, location_id),
  foreign key (source_request_id, organization_id, location_id)
    references public.maintenance_requests (id, organization_id, location_id),
  foreign key (source_checklist_run_id, organization_id, location_id)
    references public.checklist_runs (id, organization_id, location_id),
  foreign key (maintenance_plan_id, organization_id, location_id)
    references public.maintenance_plans (id, organization_id, location_id),
  foreign key (assigned_person_id, organization_id) references public.people (id, organization_id),
  foreign key (completed_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (cancelled_by_person_id, organization_id) references public.people (id, organization_id),
  foreign key (created_by_person_id, organization_id) references public.people (id, organization_id)
);
create index work_orders_location_idx on public.work_orders (organization_id, location_id, status);
create index work_orders_asset_idx on public.work_orders (asset_id, organization_id, location_id) where asset_id is not null;
create index work_orders_space_idx on public.work_orders (space_id, organization_id, location_id) where space_id is not null;
create index work_orders_request_idx on public.work_orders (source_request_id, organization_id, location_id)
  where source_request_id is not null;
create index work_orders_run_idx on public.work_orders (source_checklist_run_id, organization_id, location_id)
  where source_checklist_run_id is not null;
create index work_orders_plan_idx on public.work_orders (maintenance_plan_id, organization_id, location_id)
  where maintenance_plan_id is not null;
create index work_orders_assigned_idx on public.work_orders (assigned_person_id, organization_id)
  where assigned_person_id is not null;
create index work_orders_completed_by_idx on public.work_orders (completed_by_person_id, organization_id)
  where completed_by_person_id is not null;
create index work_orders_cancelled_by_idx on public.work_orders (cancelled_by_person_id, organization_id)
  where cancelled_by_person_id is not null;
create index work_orders_created_by_idx on public.work_orders (created_by_person_id, organization_id)
  where created_by_person_id is not null;

-- maintenance_requests.work_order_id -> work_orders (the two tables point at each other).
alter table public.maintenance_requests add constraint maintenance_requests_work_order_fkey
  foreign key (work_order_id, organization_id, location_id) references public.work_orders (id, organization_id, location_id);
create index maintenance_requests_work_order_idx on public.maintenance_requests (work_order_id, organization_id, location_id)
  where work_order_id is not null;

-- work_order_updates ----------------------------------------------------------------
-- Append-only. kind 'created': the work order was made (to_status 'open'); 'assigned': its owner
-- changed (assigned_person_id = the new owner, null = nobody); 'update': a note, a status change
-- and / or parts used, by a person (author) or the system (author null).
create table public.work_order_updates (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  location_id uuid not null,
  work_order_id uuid not null,
  kind text not null check (kind in ('created', 'assigned', 'update')),
  author_person_id uuid,
  note text check (note is null or (char_length(note) between 1 and 2000 and note = btrim(note))),
  from_status text check (from_status is null or from_status in ('open', 'in_progress', 'on_hold', 'done', 'cancelled')),
  to_status text check (to_status is null or to_status in ('open', 'in_progress', 'on_hold', 'done', 'cancelled')),
  parts_used text check (parts_used is null or (char_length(parts_used) between 1 and 500 and parts_used = btrim(parts_used))),
  assigned_person_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint work_order_updates_created check (
    kind <> 'created' or (to_status = 'open' and from_status is null and note is null and parts_used is null)),
  constraint work_order_updates_assigned check (
    kind <> 'assigned' or (from_status is null and to_status is null and note is null and parts_used is null)),
  constraint work_order_updates_update check (
    kind <> 'update' or (assigned_person_id is null and (from_status is null) = (to_status is null)
                         and (note is not null or to_status is not null or parts_used is not null))),
  foreign key (work_order_id, organization_id, location_id)
    references public.work_orders (id, organization_id, location_id) on delete cascade,
  foreign key (location_id, organization_id) references public.locations (id, organization_id),
  foreign key (author_person_id, organization_id) references public.people (id, organization_id),
  foreign key (assigned_person_id, organization_id) references public.people (id, organization_id)
);
create index work_order_updates_work_order_idx on public.work_order_updates (work_order_id, organization_id, location_id, created_at);
create index work_order_updates_location_idx on public.work_order_updates (organization_id, location_id);
create index work_order_updates_author_idx on public.work_order_updates (author_person_id, organization_id)
  where author_person_id is not null;
create index work_order_updates_assigned_idx on public.work_order_updates (assigned_person_id, organization_id)
  where assigned_person_id is not null;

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
      and c.relname in ('asset_categories', 'assets', 'maintenance_requests', 'maintenance_plans', 'work_orders',
                        'work_order_updates')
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
-- Triggers: timestamps, immutable columns, append-only rows, audit
-- ===========================================================================
create trigger asset_categories_timestamps before insert or update on public.asset_categories
  for each row execute function private.tg_set_timestamps();
create trigger asset_categories_immutable before update on public.asset_categories
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'key');
create trigger assets_timestamps before insert or update on public.assets
  for each row execute function private.tg_set_timestamps();
create trigger assets_immutable before update on public.assets
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'created_by_person_id');
-- The reported facts never change; only the triage columns do.
create trigger maintenance_requests_timestamps before insert or update on public.maintenance_requests
  for each row execute function private.tg_set_timestamps();
create trigger maintenance_requests_immutable before update on public.maintenance_requests
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'space_id', 'asset_id', 'summary', 'urgency', 'reported_by_person_id',
    'client_submission_id', 'events_capped');
create trigger maintenance_plans_timestamps before insert or update on public.maintenance_plans
  for each row execute function private.tg_set_timestamps();
create trigger maintenance_plans_immutable before update on public.maintenance_plans
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'asset_id',
                                                            'created_by_person_id');
create trigger work_orders_timestamps before insert or update on public.work_orders
  for each row execute function private.tg_set_timestamps();
create trigger work_orders_immutable before update on public.work_orders
  for each row execute function private.tg_immutable_columns(
    'id', 'organization_id', 'location_id', 'asset_id', 'space_id', 'source', 'source_request_id',
    'source_checklist_run_id', 'source_item_key', 'maintenance_plan_id', 'plan_due_on', 'created_by_person_id');
create trigger work_order_updates_timestamps before insert on public.work_order_updates
  for each row execute function private.tg_set_timestamps();
-- immutable-organization_id trigger (catalog guard), on top of append-only below
create trigger work_order_updates_immutable before update on public.work_order_updates
  for each row execute function private.tg_immutable_columns('id', 'organization_id', 'location_id', 'work_order_id');
-- History is written once, inside the RPCs. UPDATE, DELETE and TRUNCATE raise for every role, the
-- owner included; a DELETE passes only as the cascade of deleting the work order (or its organization).
create trigger work_order_updates_append_only before update or delete on public.work_order_updates
  for each row execute function private.tg_append_only('public.work_orders', 'work_order_id');
create trigger work_order_updates_append_only_truncate before truncate on public.work_order_updates
  for each statement execute function private.tg_append_only();

-- Audit. Request summaries and decline reasons, work order descriptions, notes and parts used are
-- free text: redacted. Asset names and work order / plan titles are like task titles.
do $$
begin
  perform private.enable_audit('public.asset_categories');
  perform private.enable_audit('public.assets');
  perform private.enable_audit('public.maintenance_requests', 'id', array['summary', 'decline_reason']);
  perform private.enable_audit('public.maintenance_plans');
  perform private.enable_audit('public.work_orders', 'id', array['description']);
  perform private.enable_audit('public.work_order_updates', 'id', array['note', 'parts_used']);
end;
$$;

-- ===========================================================================
-- Default asset categories, for every organization now and every new one
-- ===========================================================================
create function private.seed_asset_categories(p_organization_id uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  insert into public.asset_categories (organization_id, key, label, sort_order)
  select p_organization_id, v.key, v.label, v.sort_order
  from (values
    ('hvac',              'HVAC',               10),
    ('pool_mechanical',   'Pool mechanical',    20),
    ('fitness_equipment', 'Fitness equipment',  30),
    ('scoreboards_av',    'Scoreboards and AV', 40),
    ('vehicles',          'Vehicles',           50),
    ('building',          'Building',           60),
    ('other',             'Other',              100)) v (key, label, sort_order)
  on conflict (organization_id, key) do nothing
$$;
revoke all on function private.seed_asset_categories(uuid) from public, anon, authenticated;

-- Same as 20261210000100, plus the default asset categories.
create or replace function private.tg_organization_bootstrap()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.organization_settings (organization_id) values (new.id);
  insert into public.space_kinds (organization_id, key, name, sort_order)
  values (new.id, 'pool', 'Pool', 10),
         (new.id, 'gym', 'Gym', 20),
         (new.id, 'court', 'Court', 30),
         (new.id, 'studio', 'Studio', 40),
         (new.id, 'rink', 'Rink', 50),
         (new.id, 'field', 'Field', 60),
         (new.id, 'room', 'Room', 70),
         (new.id, 'other', 'Other', 100);
  perform private.seed_incident_lookups(new.id);
  perform private.seed_daily_log_categories(new.id);
  perform private.seed_asset_categories(new.id);
  return null;
end;
$$;

-- Backfill every organization that exists now (the two mock ones included).
select private.seed_asset_categories(o.id) from public.organizations o;

-- ===========================================================================
-- Seeded module defaults (plan): equipment view / admin / admin; maintenance edit / admin / admin
-- (already so since 20261111000200; restated so the plan's levels hold whatever happened since)
-- ===========================================================================
update public.role_default_permissions d set level = v.level::public.permission_level
from public.roles r, (values ('staff', 'equipment', 'view'), ('manager', 'equipment', 'admin'), ('admin', 'equipment', 'admin'),
                             ('staff', 'maintenance', 'edit'), ('manager', 'maintenance', 'admin'),
                             ('admin', 'maintenance', 'admin'))
                     v (role_key, module_key, level)
where d.role_id = r.id and r.organization_id is null and r.key = v.role_key and d.module_key = v.module_key
  and d.level is distinct from v.level::public.permission_level;

-- ===========================================================================
-- RLS, policies, grants
-- ===========================================================================
alter table public.asset_categories enable row level security;
alter table public.assets enable row level security;
alter table public.maintenance_requests enable row level security;
alter table public.maintenance_plans enable row level security;
alter table public.work_orders enable row level security;
alter table public.work_order_updates enable row level security;

-- Categories are configuration (Public class): every member of the organization.
create policy asset_categories_select on public.asset_categories for select to authenticated
  using (organization_id in (select public.auth_org_ids()));
create policy assets_select on public.assets for select to authenticated
  using (public.has_permission(organization_id, location_id, 'equipment', 'view'));
-- Your own requests (maintenance >= edit at the location); a maintenance admin there reads all.
create policy maintenance_requests_select on public.maintenance_requests for select to authenticated
  using (public.has_permission(organization_id, location_id, 'maintenance', 'admin')
         or (reported_by_person_id in (select private.my_person_ids())
             and public.has_permission(organization_id, location_id, 'maintenance', 'edit')));
create policy maintenance_plans_select on public.maintenance_plans for select to authenticated
  using (public.has_permission(organization_id, location_id, 'maintenance', 'admin'));
-- The work orders assigned to you (maintenance >= edit at the location); a maintenance admin there reads all.
create policy work_orders_select on public.work_orders for select to authenticated
  using (public.has_permission(organization_id, location_id, 'maintenance', 'admin')
         or (assigned_person_id in (select private.my_person_ids())
             and public.has_permission(organization_id, location_id, 'maintenance', 'edit')));
-- The history of a work order, for whoever reads the work order.
create policy work_order_updates_select on public.work_order_updates for select to authenticated
  using (public.has_permission(organization_id, location_id, 'maintenance', 'admin')
         or (public.has_permission(organization_id, location_id, 'maintenance', 'edit')
             and exists (select 1 from public.work_orders w
                         where w.id = work_order_id and w.organization_id = work_order_updates.organization_id
                           and w.assigned_person_id in (select private.my_person_ids()))));

revoke all on table public.asset_categories, public.assets, public.maintenance_requests, public.maintenance_plans,
  public.work_orders, public.work_order_updates
from public, anon, authenticated, service_role;
-- Reads only, for signed-in people. service_role reads none of these tables; the worker calls the
-- SECURITY DEFINER functions below. Every write is an RPC.
grant select on table public.asset_categories, public.assets, public.maintenance_requests, public.maintenance_plans,
  public.work_orders, public.work_order_updates
to authenticated;

-- ===========================================================================
-- Helpers
-- ===========================================================================

-- May p_person own a work order at p_location: an active member of the organization (not archived,
-- an enabled account, a live role) with maintenance >= edit at the location.
create function private.valid_work_order_assignee(p_organization_id uuid, p_location_id uuid, p_person_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_person_id is not null
     and exists (select 1 from public.people p
                 where p.id = p_person_id and p.organization_id = p_organization_id and p.archived_at is null)
     and private.person_is_active_member(p_organization_id, p_person_id)
     and coalesce(private.person_effective_level(p_organization_id, p_person_id, p_location_id, 'maintenance') >= 'edit',
                  false)
$$;

-- Check the fields every work order shares. Raises 22023 with plain words.
create function private.check_work_order_fields(p_title text, p_description text, p_priority text, p_due_on date)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if p_title is null or char_length(btrim(p_title)) not between 1 and 200 then
    raise exception 'a title needs 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_description)) > 2000 then
    raise exception 'a description has at most 2000 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_priority is null or not (p_priority = any (private.work_order_priorities())) then
    raise exception 'choose a priority' using errcode = 'invalid_parameter_value';
  end if;
  if p_due_on is not null and not isfinite(p_due_on) then
    raise exception 'invalid date' using errcode = 'invalid_parameter_value';
  end if;
end;
$$;

-- Refuse an assignee who may not own a work order at the location (22023).
create function private.require_work_order_assignee(p_organization_id uuid, p_location_id uuid, p_person_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_person_id is not null and not private.valid_work_order_assignee(p_organization_id, p_location_id, p_person_id) then
    raise exception 'that person cannot take work orders at this location' using errcode = 'invalid_parameter_value',
      detail = 'invalid_assignee';
  end if;
end;
$$;

-- An asset and a space for a work order or a request at a location: the asset must be an asset of
-- the location that is not archived or retired; the space an active space of the location. Without
-- a space, the asset's space. Raises 22023.
create function private.maintenance_target(p_organization_id uuid, p_location_id uuid, p_asset_id uuid, p_space_id uuid,
                                           out asset_id uuid, out space_id uuid)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_a public.assets%rowtype;
begin
  if p_asset_id is not null then
    select * into v_a from public.assets a
    where a.id = p_asset_id and a.organization_id = p_organization_id and a.location_id = p_location_id
      and a.archived_at is null and a.status <> 'retired';
    if not found then
      raise exception 'unknown asset at this location' using errcode = 'invalid_parameter_value';
    end if;
  end if;
  if p_space_id is not null and not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = p_organization_id and s.location_id = p_location_id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  asset_id := v_a.id;
  space_id := coalesce(p_space_id, v_a.space_id);
end;
$$;

-- Append a history row.
create function private.record_work_order_update(
  p_w public.work_orders, p_kind text, p_author uuid, p_note text, p_from text, p_to text, p_parts text, p_assigned uuid)
returns uuid
language sql
volatile
security definer
set search_path = ''
as $$
  insert into public.work_order_updates (organization_id, location_id, work_order_id, kind, author_person_id, note,
                                         from_status, to_status, parts_used, assigned_person_id)
  values (p_w.organization_id, p_w.location_id, p_w.id, p_kind, p_author, p_note, p_from, p_to, p_parts, p_assigned)
  returning id
$$;

-- work_order.assigned for the work order's current owner: ids, kind and dates only.
create function private.emit_work_order_assigned(p_w public.work_orders)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if p_w.assigned_person_id is null then
    return null;
  end if;
  return private.emit_event(
    p_w.organization_id, p_w.location_id, 'work_order.assigned', 'work_orders', p_w.id,
    jsonb_build_object('work_order_id', p_w.id, 'location_id', p_w.location_id,
                       'assigned_person_id', p_w.assigned_person_id, 'source', p_w.source,
                       'due_on', to_char(p_w.due_on, 'YYYY-MM-DD'), 'anchor_at', now()));
end;
$$;

-- Insert a work order (status open) with its 'created' history row, and work_order.assigned when it
-- has an owner. p_author: the person who made it (null for the system).
create function private.write_work_order(p_w public.work_orders, p_author uuid)
returns public.work_orders
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_w public.work_orders%rowtype;
begin
  insert into public.work_orders (organization_id, location_id, asset_id, space_id, source, source_request_id,
                                  source_checklist_run_id, source_item_key, maintenance_plan_id, plan_due_on, title,
                                  description, priority, due_on, assigned_person_id, created_by_person_id)
  values (p_w.organization_id, p_w.location_id, p_w.asset_id, p_w.space_id, p_w.source, p_w.source_request_id,
          p_w.source_checklist_run_id, p_w.source_item_key, p_w.maintenance_plan_id, p_w.plan_due_on, p_w.title,
          p_w.description, p_w.priority, p_w.due_on, p_w.assigned_person_id, p_author)
  returning * into v_w;
  perform private.record_work_order_update(v_w, 'created', p_author, null, null, 'open', null, null);
  if v_w.assigned_person_id is not null then
    perform private.record_work_order_update(v_w, 'assigned', p_author, null, null, null, null, v_w.assigned_person_id);
    perform private.emit_work_order_assigned(v_w);
  end if;
  return v_w;
end;
$$;

-- Move a (locked, not cancelled) work order to p_to (open / in_progress / on_hold / done) with its
-- history row (a note and parts used may go with it). done sets completed_at / completed_by and, the
-- first time only, emits work_order.completed; leaving done clears them. A row with nothing in it
-- (same status, no note, no parts) is refused (22023). Returns the history row's id.
create function private.change_work_order(p_w public.work_orders, p_to text, p_note text, p_parts text, p_me uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_w public.work_orders%rowtype;
  v_from text;
  v_to text;
  v_ev uuid;
  v_id uuid;
begin
  if p_to is not null and not (p_to = any (private.work_order_working_statuses())) then
    raise exception 'choose open, in progress, on hold or done' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_note)) > 2000 then
    raise exception 'a note has at most 2000 characters' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_parts)) > 500 then
    raise exception 'parts used has at most 500 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_to is not null and p_to <> p_w.status then
    v_from := p_w.status;
    v_to := p_to;
  end if;
  if v_to is null and nullif(btrim(p_note), '') is null and nullif(btrim(p_parts), '') is null then
    raise exception 'add a note, a status or the parts used' using errcode = 'invalid_parameter_value';
  end if;
  v_w := p_w;
  if v_to is not null then
    update public.work_orders w
    set status = v_to,
        completed_at = case when v_to = 'done' then now() end,
        completed_by_person_id = case when v_to = 'done' then p_me end
    where w.id = p_w.id
    returning * into v_w;
  end if;
  v_id := private.record_work_order_update(v_w, 'update', p_me, nullif(btrim(p_note), ''), v_from, v_to,
                                           nullif(btrim(p_parts), ''), null);
  if v_to = 'done' and v_w.completed_event_id is null then
    v_ev := private.emit_event(
      v_w.organization_id, v_w.location_id, 'work_order.completed', 'work_orders', v_w.id,
      jsonb_build_object('work_order_id', v_w.id, 'location_id', v_w.location_id, 'source', v_w.source,
                         'source_request_id', v_w.source_request_id, 'completed_at', v_w.completed_at,
                         'anchor_at', v_w.completed_at));
    update public.work_orders w set completed_event_id = v_ev where w.id = v_w.id;
  end if;
  return v_id;
end;
$$;

-- The request an earlier report by p_person with p_client_submission_id made, when it was for the
-- same location. Null when there is none. Raises when the id was used for another location.
create function private.maintenance_submission_replay(p_person_id uuid, p_client_submission_id uuid, p_location_id uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_prev public.maintenance_requests%rowtype;
begin
  if p_person_id is null or p_client_submission_id is null then
    return null;
  end if;
  select * into v_prev from public.maintenance_requests r
  where r.reported_by_person_id = p_person_id and r.client_submission_id = p_client_submission_id;
  if not found then
    return null;
  end if;
  if v_prev.location_id = p_location_id then
    return v_prev.id;
  end if;
  raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
end;
$$;

-- The first date of a plan's series after p_after, stepping from p_from by its interval. Bounded:
-- a day-based plan jumps in one step; a month-based one loops at most 12 * 100 times.
create function private.next_plan_due(p_from date, p_count integer, p_unit text, p_after date)
returns date
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_d date := p_from;
  v_days integer;
  i integer := 0;
begin
  if p_unit in ('day', 'week') then
    v_days := p_count * case p_unit when 'week' then 7 else 1 end;
    if v_d <= p_after then
      v_d := v_d + ((p_after - v_d) / v_days + 1) * v_days;
    end if;
    return v_d;
  end if;
  while v_d <= p_after and i < 1200 loop
    v_d := (p_from + make_interval(months => p_count * (i + 1)))::date;
    i := i + 1;
  end loop;
  return v_d;
end;
$$;

revoke all on function
  private.valid_work_order_assignee(uuid, uuid, uuid),
  private.check_work_order_fields(text, text, text, date),
  private.require_work_order_assignee(uuid, uuid, uuid),
  private.maintenance_target(uuid, uuid, uuid, uuid),
  private.record_work_order_update(public.work_orders, text, uuid, text, text, text, text, uuid),
  private.emit_work_order_assigned(public.work_orders),
  private.write_work_order(public.work_orders, uuid),
  private.change_work_order(public.work_orders, text, text, text, uuid),
  private.maintenance_submission_replay(uuid, uuid, uuid),
  private.next_plan_due(date, integer, text, date)
from public, anon, authenticated;

-- ===========================================================================
-- Asset categories: equipment admin at organization scope
-- ===========================================================================

-- Create (p_category_id null) or rename / move a category. A new category gets a key made from its
-- label (unique per organization) and, without p_sort_order, goes last. At most 50 per organization
-- (archived ones count). The key never changes.
create function public.save_asset_category(
  p_organization_id uuid, p_label text, p_sort_order integer default null, p_category_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_c public.asset_categories%rowtype;
  v_base text;
  v_key text;
  v_n integer;
  v_sort integer;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if p_category_id is not null then
    select * into v_c from public.asset_categories c where c.id = p_category_id;
    if not found or v_c.organization_id is distinct from p_organization_id
       or public.has_permission(v_c.organization_id, null, 'equipment', 'admin') is not true then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  elsif p_organization_id is null
        or public.has_permission(p_organization_id, null, 'equipment', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('equipment_config');
  if p_label is null or char_length(btrim(p_label)) not between 1 and 100 then
    raise exception 'a label needs 1 to 100 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_sort_order is not null and p_sort_order not between 0 and 100000 then
    raise exception 'invalid order' using errcode = 'invalid_parameter_value';
  end if;
  if p_category_id is not null then
    select * into v_c from public.asset_categories c where c.id = p_category_id for update;
    if v_c.archived_at is not null then
      raise exception 'this category is archived' using errcode = 'invalid_parameter_value';
    end if;
    begin
      update public.asset_categories c
      set label = btrim(p_label), sort_order = coalesce(p_sort_order, c.sort_order)
      where c.id = v_c.id and (c.label, c.sort_order) is distinct from (btrim(p_label), coalesce(p_sort_order, c.sort_order));
    exception when unique_violation then
      raise exception 'a category with that label already exists' using errcode = 'invalid_parameter_value';
    end;
    return v_c.id;
  end if;
  -- One writer per organization at a time: the count and the key stay right.
  perform pg_advisory_xact_lock(hashtextextended('equipment:categories:' || p_organization_id::text, 0));
  select count(*), coalesce(max(c.sort_order), 0) into v_n, v_sort from public.asset_categories c
  where c.organization_id = p_organization_id;
  if v_n >= private.max_asset_categories() then
    raise exception 'at most 50 categories' using errcode = 'check_violation', detail = 'too_many_categories';
  end if;
  v_base := left(btrim(regexp_replace(lower(btrim(p_label)), '[^a-z0-9]+', '_', 'g'), '_'), 50);
  if v_base !~ '^[a-z]' then
    v_base := left('c_' || v_base, 50);
  end if;
  v_base := rtrim(v_base, '_');
  v_key := v_base;
  -- At most 50 rows exist, so one of the first 51 keys is free.
  for i in 2 .. 52 loop
    exit when not exists (select 1 from public.asset_categories c
                          where c.organization_id = p_organization_id and c.key = v_key);
    v_key := v_base || '_' || i;
  end loop;
  begin
    insert into public.asset_categories (organization_id, key, label, sort_order)
    values (p_organization_id, v_key, btrim(p_label), coalesce(p_sort_order, least(v_sort + 10, 100000)))
    returning * into v_c;
  exception when unique_violation then
    raise exception 'a category with that label already exists' using errcode = 'invalid_parameter_value';
  end;
  return v_c.id;
end;
$$;

-- Archive (or restore) a category. Assets keep the category they have. The last active category
-- cannot be archived (a new asset needs one).
create function public.archive_asset_category(p_category_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_c public.asset_categories%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_c from public.asset_categories c where c.id = p_category_id;
  if not found or public.has_permission(v_c.organization_id, null, 'equipment', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('equipment_config');
  perform pg_advisory_xact_lock(hashtextextended('equipment:categories:' || v_c.organization_id::text, 0));
  select * into v_c from public.asset_categories c where c.id = p_category_id for update;
  if coalesce(p_archived, true) and v_c.archived_at is null
     and not exists (select 1 from public.asset_categories c
                     where c.organization_id = v_c.organization_id and c.archived_at is null and c.id <> v_c.id) then
    raise exception 'keep at least one category' using errcode = 'invalid_parameter_value';
  end if;
  begin
    update public.asset_categories c
    set archived_at = case when coalesce(p_archived, true) then coalesce(c.archived_at, now()) end
    where c.id = v_c.id;
  exception when unique_violation then
    raise exception 'a category with that label already exists' using errcode = 'invalid_parameter_value';
  end;
end;
$$;

-- ===========================================================================
-- Assets: equipment admin at the asset's location
-- ===========================================================================

-- Create (p_asset_id null) or change an asset. Every field is replaced (send them all; a null clears
-- an optional one). The location never changes. The category must be an active category of the
-- organization (a changed asset may keep an archived one it already has); the space an active space
-- of the location. A tag is unique among the organization's active assets, case-insensitive
-- ("an asset with that tag already exists", 22023). At most 5,000 assets per location.
create function public.save_asset(
  p_location_id uuid, p_category_id uuid, p_name text, p_space_id uuid default null, p_tag text default null,
  p_make text default null, p_model text default null, p_serial text default null, p_installed_on date default null,
  p_asset_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_a public.assets%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'equipment', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_asset_id is not null then
    select * into v_a from public.assets a where a.id = p_asset_id;
    -- An asset of another location (or organization) is refused like an unknown id.
    if not found or v_a.organization_id <> v_l.organization_id or v_a.location_id <> v_l.id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
  end if;
  perform private.enforce_write_limit('equipment_config');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_name is null or char_length(btrim(p_name)) not between 1 and 200 then
    raise exception 'a name needs 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_tag)) > 50 then
    raise exception 'a tag has at most 50 characters' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(p_make)) > 100 or char_length(btrim(p_model)) > 100 or char_length(btrim(p_serial)) > 100 then
    raise exception 'make, model and serial have at most 100 characters each' using errcode = 'invalid_parameter_value';
  end if;
  if p_installed_on is not null and (not isfinite(p_installed_on) or p_installed_on > current_date + 366) then
    raise exception 'invalid install date' using errcode = 'invalid_parameter_value';
  end if;
  if p_category_id is null or not exists (
       select 1 from public.asset_categories c
       where c.id = p_category_id and c.organization_id = v_l.organization_id
         and (c.archived_at is null or c.id = v_a.category_id)) then
    raise exception 'unknown category' using errcode = 'invalid_parameter_value';
  end if;
  if p_space_id is not null and p_space_id is distinct from v_a.space_id and not exists (
       select 1 from public.spaces s
       where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id
         and s.archived_at is null) then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  begin
    if p_asset_id is not null then
      select * into v_a from public.assets a where a.id = p_asset_id for update;
      if v_a.archived_at is not null then
        raise exception 'this asset is archived' using errcode = 'invalid_parameter_value';
      end if;
      update public.assets a
      set category_id = p_category_id, name = btrim(p_name), space_id = p_space_id,
          tag = nullif(btrim(p_tag), ''), make = nullif(btrim(p_make), ''), model = nullif(btrim(p_model), ''),
          serial = nullif(btrim(p_serial), ''), installed_on = p_installed_on
      where a.id = v_a.id
        and (a.category_id, a.name, a.space_id, a.tag, a.make, a.model, a.serial, a.installed_on)
            is distinct from (p_category_id, btrim(p_name), p_space_id, nullif(btrim(p_tag), ''), nullif(btrim(p_make), ''),
                              nullif(btrim(p_model), ''), nullif(btrim(p_serial), ''), p_installed_on);
      return v_a.id;
    end if;
    perform pg_advisory_xact_lock(hashtextextended('equipment:assets:' || v_l.id::text, 0));
    if (select count(*) from public.assets a where a.location_id = v_l.id) >= private.max_assets_per_location() then
      raise exception 'a location holds at most 5000 assets' using errcode = 'check_violation', detail = 'too_many_assets';
    end if;
    insert into public.assets (organization_id, location_id, space_id, category_id, name, tag, make, model, serial,
                               installed_on, created_by_person_id)
    values (v_l.organization_id, v_l.id, p_space_id, p_category_id, btrim(p_name), nullif(btrim(p_tag), ''),
            nullif(btrim(p_make), ''), nullif(btrim(p_model), ''), nullif(btrim(p_serial), ''), p_installed_on,
            public.current_person_id(v_l.organization_id))
    returning * into v_a;
  exception when unique_violation then
    raise exception 'an asset with that tag already exists' using errcode = 'invalid_parameter_value';
  end;
  return v_a.id;
end;
$$;

-- Put an asset in service, out of service (p_reason required, 1 to 500 characters) or retire it.
-- Emits asset.out_of_service when it goes out of service and asset.back_in_service when it comes
-- back from out of service. An archived asset is refused; a retired one can be put back in service.
create function public.set_asset_status(p_asset_id uuid, p_status text, p_reason text default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_a public.assets%rowtype;
  v_reason text := nullif(btrim(p_reason), '');
  v_from text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_a from public.assets a where a.id = p_asset_id;
  if not found or public.has_permission(v_a.organization_id, v_a.location_id, 'equipment', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('equipment_config');
  if p_status is null or p_status not in ('in_service', 'out_of_service', 'retired') then
    raise exception 'choose in service, out of service or retired' using errcode = 'invalid_parameter_value';
  end if;
  if p_status = 'out_of_service' and (v_reason is null or char_length(v_reason) > 500) then
    raise exception 'say why it is out of service (1 to 500 characters)' using errcode = 'invalid_parameter_value';
  end if;
  if p_status <> 'out_of_service' and v_reason is not null then
    raise exception 'a reason is only for out of service' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_a from public.assets a where a.id = p_asset_id for update;
  if v_a.archived_at is not null then
    raise exception 'this asset is archived' using errcode = 'invalid_parameter_value';
  end if;
  v_from := v_a.status;
  update public.assets a
  set status = p_status, out_of_service_reason = v_reason,
      status_changed_at = case when a.status <> p_status then now() else a.status_changed_at end
  where a.id = v_a.id and (a.status, a.out_of_service_reason) is distinct from (p_status, v_reason)
  returning * into v_a;
  if not found or v_from = p_status then
    return;
  end if;
  if p_status = 'out_of_service' or (v_from = 'out_of_service' and p_status = 'in_service') then
    perform private.emit_event(
      v_a.organization_id, v_a.location_id,
      case when p_status = 'out_of_service' then 'asset.out_of_service' else 'asset.back_in_service' end,
      'assets', v_a.id,
      jsonb_build_object('asset_id', v_a.id, 'location_id', v_a.location_id, 'space_id', v_a.space_id,
                         'anchor_at', v_a.status_changed_at));
  end if;
end;
$$;

-- Archive (or restore) an asset. Its work orders, requests and plans stay; the preventive sweep
-- skips the plans of an archived asset. A restore needs its tag still free.
create function public.archive_asset(p_asset_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_a public.assets%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_a from public.assets a where a.id = p_asset_id;
  if not found or public.has_permission(v_a.organization_id, v_a.location_id, 'equipment', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('equipment_config');
  begin
    update public.assets a
    set archived_at = case when coalesce(p_archived, true) then coalesce(a.archived_at, now()) end
    where a.id = v_a.id;
  exception when unique_violation then
    raise exception 'an asset with that tag already exists' using errcode = 'invalid_parameter_value';
  end;
end;
$$;

-- ===========================================================================
-- Maintenance requests
-- ===========================================================================

-- Report a problem at a location. maintenance >= edit there, with a person there. p_summary 1 to
-- 2000 characters; p_urgency low / normal / urgent; an optional active space of the location and an
-- optional asset of the location (not archived or retired; without a space, the asset's space).
-- p_client_submission_id: required; the same person sending it again for the same location gets the
-- first request's id back (no second request, no second event). Emits maintenance.requested, at most
-- 30 per location per clock hour (over that the request saves with events_capped).
create function public.report_maintenance_problem(
  p_location_id uuid, p_summary text, p_client_submission_id uuid, p_urgency text default 'normal',
  p_space_id uuid default null, p_asset_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_me uuid;
  v_prev uuid;
  v_summary text := btrim(p_summary);
  v_t record;
  v_emit boolean;
  v_r public.maintenance_requests%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'maintenance', 'edit') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_l.organization_id);
  if v_me is null or v_me not in (select private.my_person_ids()) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_client_submission_id is null then
    raise exception 'a report needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  v_prev := private.maintenance_submission_replay(v_me, p_client_submission_id, v_l.id);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('maintenance_report');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  if v_summary is null or char_length(v_summary) not between 1 and 2000 then
    raise exception 'describe the problem in 1 to 2000 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_urgency is null or p_urgency not in ('low', 'normal', 'urgent') then
    raise exception 'choose low, normal or urgent' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_t from private.maintenance_target(v_l.organization_id, v_l.id, p_asset_id, p_space_id);

  begin
    -- The location's hourly cap, counted in the same block as the write so a failed write rolls it
    -- back. Over the cap the request still saves, without the event.
    v_emit := public.consume_rate_limit('maintenance.requested', v_l.organization_id::text || ':' || v_l.id::text,
                                        private.max_maintenance_requested_per_hour(), 3600);
    insert into public.maintenance_requests (organization_id, location_id, space_id, asset_id, summary, urgency,
                                             reported_by_person_id, client_submission_id, events_capped)
    values (v_l.organization_id, v_l.id, v_t.space_id, v_t.asset_id, v_summary, p_urgency, v_me,
            p_client_submission_id, not v_emit)
    returning * into v_r;
  exception when unique_violation then
    -- A concurrent retry with the same submission id won.
    v_prev := private.maintenance_submission_replay(v_me, p_client_submission_id, v_l.id);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  if v_emit then
    perform private.emit_event(
      v_r.organization_id, v_r.location_id, 'maintenance.requested', 'maintenance_requests', v_r.id,
      jsonb_build_object('request_id', v_r.id, 'location_id', v_r.location_id, 'space_id', v_r.space_id,
                         'asset_id', v_r.asset_id, 'urgency', v_r.urgency, 'anchor_at', v_r.created_at));
  end if;
  return v_r.id;
end;
$$;

-- Lock a request for a maintenance admin at its location; it must still be new.
create function private.lock_request_for_triage(p_request_id uuid)
returns public.maintenance_requests
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.maintenance_requests%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_r from public.maintenance_requests r where r.id = p_request_id;
  if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'maintenance', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('maintenance_triage');
  select * into v_r from public.maintenance_requests r where r.id = p_request_id for update;
  if v_r.status <> 'new' then
    raise exception 'this request was already handled' using errcode = 'invalid_parameter_value';
  end if;
  return v_r;
end;
$$;
revoke all on function private.lock_request_for_triage(uuid) from public, anon, authenticated;

-- Decline a new request with a reason (1 to 500 characters), which its reporter reads.
-- maintenance admin at its location.
create function public.decline_maintenance_request(p_request_id uuid, p_reason text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.maintenance_requests%rowtype;
  v_reason text := btrim(p_reason);
begin
  v_r := private.lock_request_for_triage(p_request_id);
  if v_reason is null or char_length(v_reason) not between 1 and 500 then
    raise exception 'say why (1 to 500 characters)' using errcode = 'invalid_parameter_value';
  end if;
  update public.maintenance_requests r
  set status = 'declined', decline_reason = v_reason, triaged_at = now(),
      triaged_by_person_id = public.current_person_id(v_r.organization_id)
  where r.id = v_r.id;
end;
$$;

-- Accept a new request by opening its work order (source 'request', the request's location, space
-- and asset). maintenance admin at its location. p_title is the admin's (the request's summary is
-- never copied); p_priority defaults to the request's urgency (low / normal / urgent). p_assigned:
-- an active member with maintenance >= edit at the location (work_order.assigned tells them).
-- Returns the work order's id.
create function public.create_work_order_from_request(
  p_request_id uuid, p_title text, p_priority text default null, p_due_on date default null,
  p_assigned_person_id uuid default null, p_description text default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.maintenance_requests%rowtype;
  v_w public.work_orders%rowtype;
  v_me uuid;
begin
  v_r := private.lock_request_for_triage(p_request_id);
  v_w.priority := coalesce(p_priority, v_r.urgency);
  perform private.check_work_order_fields(p_title, p_description, v_w.priority, p_due_on);
  perform private.require_work_order_assignee(v_r.organization_id, v_r.location_id, p_assigned_person_id);
  v_me := public.current_person_id(v_r.organization_id);
  v_w.organization_id := v_r.organization_id;
  v_w.location_id := v_r.location_id;
  -- The asset and space of the report, unless the asset was archived or retired since.
  v_w.asset_id := (select a.id from public.assets a
                   where a.id = v_r.asset_id and a.archived_at is null and a.status <> 'retired');
  v_w.space_id := v_r.space_id;
  v_w.source := 'request';
  v_w.source_request_id := v_r.id;
  v_w.title := btrim(p_title);
  v_w.description := nullif(btrim(p_description), '');
  v_w.due_on := p_due_on;
  v_w.assigned_person_id := p_assigned_person_id;
  v_w := private.write_work_order(v_w, v_me);
  update public.maintenance_requests r
  set status = 'accepted', work_order_id = v_w.id, triaged_at = now(), triaged_by_person_id = v_me
  where r.id = v_r.id;
  return v_w.id;
end;
$$;

-- ===========================================================================
-- Work orders
-- ===========================================================================

-- Make a work order by hand (source 'manual'). maintenance admin at the location. An optional asset
-- of the location (not archived or retired) and active space (without one, the asset's space).
create function public.create_work_order(
  p_location_id uuid, p_title text, p_priority text default 'normal', p_description text default null,
  p_asset_id uuid default null, p_space_id uuid default null, p_due_on date default null,
  p_assigned_person_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_t record;
  v_w public.work_orders%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'maintenance', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('maintenance_triage');
  if v_l.archived_at is not null then
    raise exception 'this location is archived' using errcode = 'invalid_parameter_value';
  end if;
  perform private.check_work_order_fields(p_title, p_description, p_priority, p_due_on);
  select * into v_t from private.maintenance_target(v_l.organization_id, v_l.id, p_asset_id, p_space_id);
  perform private.require_work_order_assignee(v_l.organization_id, v_l.id, p_assigned_person_id);
  v_w.organization_id := v_l.organization_id;
  v_w.location_id := v_l.id;
  v_w.asset_id := v_t.asset_id;
  v_w.space_id := v_t.space_id;
  v_w.source := 'manual';
  v_w.title := btrim(p_title);
  v_w.description := nullif(btrim(p_description), '');
  v_w.priority := p_priority;
  v_w.due_on := p_due_on;
  v_w.assigned_person_id := p_assigned_person_id;
  v_w := private.write_work_order(v_w, public.current_person_id(v_l.organization_id));
  return v_w.id;
end;
$$;

-- Change a work order. maintenance admin at its location. Every field is replaced (send them all; a
-- null description, due date or owner clears it). p_status: open / in_progress / on_hold / done
-- (cancel with cancel_work_order); a cancelled work order cannot change. A new owner must be an
-- active member with maintenance >= edit at the location; they get work_order.assigned. Status and
-- owner changes are written to the history.
create function public.update_work_order(
  p_work_order_id uuid, p_title text, p_description text, p_priority text, p_due_on date,
  p_assigned_person_id uuid, p_status text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_w public.work_orders%rowtype;
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_w from public.work_orders w where w.id = p_work_order_id;
  if not found or public.has_permission(v_w.organization_id, v_w.location_id, 'maintenance', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('maintenance_triage');
  perform private.check_work_order_fields(p_title, p_description, p_priority, p_due_on);
  if p_status is null or not (p_status = any (private.work_order_working_statuses())) then
    raise exception 'choose open, in progress, on hold or done' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_w from public.work_orders w where w.id = p_work_order_id for update;
  if v_w.status = 'cancelled' then
    raise exception 'this work order is cancelled' using errcode = 'invalid_parameter_value';
  end if;
  if p_assigned_person_id is distinct from v_w.assigned_person_id then
    perform private.require_work_order_assignee(v_w.organization_id, v_w.location_id, p_assigned_person_id);
  end if;
  v_me := public.current_person_id(v_w.organization_id);
  update public.work_orders w
  set title = btrim(p_title), description = nullif(btrim(p_description), ''), priority = p_priority, due_on = p_due_on,
      assigned_person_id = p_assigned_person_id
  where w.id = v_w.id
    and (w.title, w.description, w.priority, w.due_on, w.assigned_person_id)
        is distinct from (btrim(p_title), nullif(btrim(p_description), ''), p_priority, p_due_on, p_assigned_person_id);
  if p_assigned_person_id is distinct from v_w.assigned_person_id then
    select * into v_w from public.work_orders w where w.id = v_w.id;
    perform private.record_work_order_update(v_w, 'assigned', v_me, null, null, null, null, v_w.assigned_person_id);
    perform private.emit_work_order_assigned(v_w);
  end if;
  if p_status <> v_w.status then
    select * into v_w from public.work_orders w where w.id = v_w.id;
    perform private.change_work_order(v_w, p_status, null, null, v_me);
  end if;
end;
$$;

-- Add to a work order's history: a note (up to 2000 characters), a status (open / in_progress /
-- on_hold / done) and / or the parts used (up to 500 characters). Its owner (with maintenance >= edit
-- at the location) or a maintenance admin there. Not on a cancelled work order. done (the first time)
-- emits work_order.completed. Returns the history row's id.
create function public.add_work_order_update(
  p_work_order_id uuid, p_note text default null, p_status text default null, p_parts_used text default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_w public.work_orders%rowtype;
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_w from public.work_orders w where w.id = p_work_order_id;
  if not found then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_me := public.current_person_id(v_w.organization_id);
  if public.has_permission(v_w.organization_id, v_w.location_id, 'maintenance', 'admin') is not true
     and (v_me is null or v_me not in (select private.my_person_ids())
          or v_w.assigned_person_id is distinct from v_me
          or public.has_permission(v_w.organization_id, v_w.location_id, 'maintenance', 'edit') is not true) then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('work_order_update');
  select * into v_w from public.work_orders w where w.id = p_work_order_id for update;
  if v_w.status = 'cancelled' then
    raise exception 'this work order is cancelled' using errcode = 'invalid_parameter_value';
  end if;
  -- The owner may have changed while waiting for the lock.
  if public.has_permission(v_w.organization_id, v_w.location_id, 'maintenance', 'admin') is not true
     and v_w.assigned_person_id is distinct from v_me then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  return private.change_work_order(v_w, p_status, p_note, p_parts_used, v_me);
end;
$$;

-- Cancel a work order that is not done. maintenance admin at its location. An optional note goes
-- into the history with the status change. A request it came from stays accepted.
create function public.cancel_work_order(p_work_order_id uuid, p_note text default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_w public.work_orders%rowtype;
  v_from text;
  v_me uuid;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_w from public.work_orders w where w.id = p_work_order_id;
  if not found or public.has_permission(v_w.organization_id, v_w.location_id, 'maintenance', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('maintenance_triage');
  if char_length(btrim(p_note)) > 2000 then
    raise exception 'a note has at most 2000 characters' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_w from public.work_orders w where w.id = p_work_order_id for update;
  if v_w.status = 'cancelled' then
    raise exception 'this work order is already cancelled' using errcode = 'invalid_parameter_value';
  end if;
  if v_w.status = 'done' then
    raise exception 'this work order is done' using errcode = 'invalid_parameter_value';
  end if;
  v_from := v_w.status;
  v_me := public.current_person_id(v_w.organization_id);
  update public.work_orders w set status = 'cancelled', cancelled_at = now(), cancelled_by_person_id = v_me
  where w.id = v_w.id
  returning * into v_w;
  perform private.record_work_order_update(v_w, 'update', v_me, nullif(btrim(p_note), ''), v_from, 'cancelled', null, null);
end;
$$;

-- ===========================================================================
-- Preventive maintenance plans: maintenance admin at the asset's location
-- ===========================================================================

-- Create (p_plan_id null) or change a plan for an asset: every p_interval_count (1 to 365)
-- p_interval_unit (day / week / month), next due on p_next_due_on (at most a year back, at most 5
-- years ahead). The asset (not archived or retired) never changes. A default owner must be an active
-- member with maintenance >= edit at the location. At most 500 active plans per location.
create function public.save_maintenance_plan(
  p_asset_id uuid, p_title text, p_interval_count integer, p_interval_unit text, p_next_due_on date,
  p_default_assignee_person_id uuid default null, p_priority text default 'normal', p_plan_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_a public.assets%rowtype;
  v_p public.maintenance_plans%rowtype;
  v_today date;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_a from public.assets a where a.id = p_asset_id;
  if not found or public.has_permission(v_a.organization_id, v_a.location_id, 'maintenance', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_plan_id is not null then
    select * into v_p from public.maintenance_plans p where p.id = p_plan_id;
    if not found or v_p.organization_id <> v_a.organization_id or v_p.location_id <> v_a.location_id then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    if v_p.asset_id <> v_a.id then
      raise exception 'the asset of a plan cannot change' using errcode = 'invalid_parameter_value';
    end if;
  end if;
  perform private.enforce_write_limit('maintenance_config');
  if v_a.archived_at is not null or v_a.status = 'retired' then
    raise exception 'this asset is archived or retired' using errcode = 'invalid_parameter_value';
  end if;
  if p_title is null or char_length(btrim(p_title)) not between 1 and 200 then
    raise exception 'a title needs 1 to 200 characters' using errcode = 'invalid_parameter_value';
  end if;
  if p_interval_count is null or p_interval_count not between 1 and 365 then
    raise exception 'repeat every 1 to 365' using errcode = 'invalid_parameter_value';
  end if;
  if p_interval_unit is null or p_interval_unit not in ('day', 'week', 'month') then
    raise exception 'choose days, weeks or months' using errcode = 'invalid_parameter_value';
  end if;
  if p_priority is null or not (p_priority = any (private.work_order_priorities())) then
    raise exception 'choose a priority' using errcode = 'invalid_parameter_value';
  end if;
  select (now() at time zone l.timezone)::date into v_today from public.locations l where l.id = v_a.location_id;
  if p_next_due_on is null or not isfinite(p_next_due_on) or p_next_due_on < v_today - 366
     or p_next_due_on > v_today + 5 * 366 then
    raise exception 'the next due date is at most a year back and 5 years ahead' using errcode = 'invalid_parameter_value';
  end if;
  if p_default_assignee_person_id is distinct from v_p.default_assignee_person_id then
    perform private.require_work_order_assignee(v_a.organization_id, v_a.location_id, p_default_assignee_person_id);
  end if;
  if p_plan_id is not null then
    select * into v_p from public.maintenance_plans p where p.id = p_plan_id for update;
    if v_p.archived_at is not null then
      raise exception 'this plan is archived' using errcode = 'invalid_parameter_value';
    end if;
    update public.maintenance_plans p
    set title = btrim(p_title), interval_count = p_interval_count, interval_unit = p_interval_unit,
        next_due_on = p_next_due_on, default_assignee_person_id = p_default_assignee_person_id, priority = p_priority
    where p.id = v_p.id
      and (p.title, p.interval_count, p.interval_unit, p.next_due_on, p.default_assignee_person_id, p.priority)
          is distinct from (btrim(p_title), p_interval_count, p_interval_unit, p_next_due_on,
                            p_default_assignee_person_id, p_priority);
    return v_p.id;
  end if;
  perform pg_advisory_xact_lock(hashtextextended('maintenance:plans:' || v_a.location_id::text, 0));
  if (select count(*) from public.maintenance_plans p where p.location_id = v_a.location_id and p.archived_at is null)
     >= private.max_maintenance_plans_per_location() then
    raise exception 'a location holds at most 500 maintenance plans' using errcode = 'check_violation',
      detail = 'too_many_plans';
  end if;
  insert into public.maintenance_plans (organization_id, location_id, asset_id, title, interval_count, interval_unit,
                                        next_due_on, priority, default_assignee_person_id, created_by_person_id)
  values (v_a.organization_id, v_a.location_id, v_a.id, btrim(p_title), p_interval_count, p_interval_unit,
          p_next_due_on, p_priority, p_default_assignee_person_id, public.current_person_id(v_a.organization_id))
  returning * into v_p;
  return v_p.id;
end;
$$;

-- Archive (or restore) a plan. A restore counts against the 500 and needs its asset active.
create function public.archive_maintenance_plan(p_plan_id uuid, p_archived boolean default true)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p public.maintenance_plans%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_p from public.maintenance_plans p where p.id = p_plan_id;
  if not found or public.has_permission(v_p.organization_id, v_p.location_id, 'maintenance', 'admin') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  perform private.enforce_write_limit('maintenance_config');
  perform pg_advisory_xact_lock(hashtextextended('maintenance:plans:' || v_p.location_id::text, 0));
  select * into v_p from public.maintenance_plans p where p.id = p_plan_id for update;
  if not coalesce(p_archived, true) and v_p.archived_at is not null then
    if (select count(*) from public.maintenance_plans p where p.location_id = v_p.location_id and p.archived_at is null)
       >= private.max_maintenance_plans_per_location() then
      raise exception 'a location holds at most 500 maintenance plans' using errcode = 'check_violation',
        detail = 'too_many_plans';
    end if;
    if exists (select 1 from public.assets a
               where a.id = v_p.asset_id and (a.archived_at is not null or a.status = 'retired')) then
      raise exception 'this asset is archived or retired' using errcode = 'invalid_parameter_value';
    end if;
  end if;
  update public.maintenance_plans p
  set archived_at = case when coalesce(p_archived, true) then coalesce(p.archived_at, now()) end
  where p.id = v_p.id;
end;
$$;

-- ===========================================================================
-- Forms: fail_creates_work_order and asset_id on pass_fail fields
-- ===========================================================================

-- Same as 20261208000100, plus two optional properties of a pass_fail field:
--   fail_creates_work_order  boolean: a failed answer opens a work order
--                            (checklist.item_failed_maintenance; beside fail_creates_task, a field
--                            may carry both)
--   asset_id                 only with fail_creates_work_order: the id of the asset the work order
--                            is for (checked against the database by private.form_work_order_problem
--                            when the draft is saved and published)
create or replace function private.form_fields_problem(p_fields jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  f jsonb;
  i integer := 0;
  v_type text;
  v_keys text[] := '{}';
  v_opts text[];
begin
  if p_fields is null or jsonb_typeof(p_fields) <> 'array' then
    return 'fields must be a list';
  end if;
  if jsonb_array_length(p_fields) not between 1 and 200 then
    return 'a form has 1 to 200 fields';
  end if;
  if octet_length(p_fields::text) > 262144 then
    return 'the form is too large';
  end if;
  for f in select e.value from jsonb_array_elements(p_fields) e loop
    i := i + 1;
    if jsonb_typeof(f) <> 'object' then
      return format('field %s: not an object', i);
    end if;
    if exists (select 1 from jsonb_object_keys(f) k
               where k not in ('key', 'label', 'type', 'required', 'options', 'min', 'max', 'help', 'fail_creates_task',
                               'fail_creates_work_order', 'asset_id')) then
      return format('field %s: unknown property', i);
    end if;
    if jsonb_typeof(f -> 'key') is distinct from 'string' or (f ->> 'key') !~ '^[a-z][a-z0-9_]{0,62}$' then
      return format('field %s: invalid key', i);
    end if;
    if (f ->> 'key') = any (v_keys) then
      return format('field %s: duplicate key', i);
    end if;
    v_keys := v_keys || (f ->> 'key');
    if jsonb_typeof(f -> 'label') is distinct from 'string' or char_length(btrim(f ->> 'label')) not between 1 and 200 then
      return format('field %s: a label needs 1 to 200 characters', i);
    end if;
    v_type := case when jsonb_typeof(f -> 'type') = 'string' then f ->> 'type' end;
    if v_type is null or v_type not in ('text', 'long_text', 'number', 'yes_no', 'pass_fail', 'choice',
                                        'multi_choice', 'date', 'time') then
      return format('field %s: unknown type', i);
    end if;
    if f ? 'required' and jsonb_typeof(f -> 'required') <> 'boolean' then
      return format('field %s: required must be true or false', i);
    end if;
    if f ? 'help' and (jsonb_typeof(f -> 'help') <> 'string' or char_length(f ->> 'help') > 500) then
      return format('field %s: help is at most 500 characters', i);
    end if;
    if v_type in ('choice', 'multi_choice') then
      if jsonb_typeof(f -> 'options') is distinct from 'array' or jsonb_array_length(f -> 'options') not between 1 and 50 then
        return format('field %s: a choice needs 1 to 50 options', i);
      end if;
      if exists (select 1 from jsonb_array_elements(f -> 'options') o
                 where jsonb_typeof(o) <> 'string' or char_length(btrim(o #>> '{}')) not between 1 and 200) then
        return format('field %s: an option needs 1 to 200 characters', i);
      end if;
      select array_agg(o #>> '{}') into v_opts from jsonb_array_elements(f -> 'options') o;
      if cardinality(v_opts) <> (select count(distinct x) from unnest(v_opts) x) then
        return format('field %s: options must differ', i);
      end if;
    elsif f ? 'options' then
      return format('field %s: options are only for choice fields', i);
    end if;
    if v_type = 'number' then
      if (f ? 'min' and jsonb_typeof(f -> 'min') not in ('number', 'null'))
         or (f ? 'max' and jsonb_typeof(f -> 'max') not in ('number', 'null')) then
        return format('field %s: min and max must be numbers', i);
      end if;
      if jsonb_typeof(f -> 'min') = 'number' and jsonb_typeof(f -> 'max') = 'number'
         and (f ->> 'min')::numeric > (f ->> 'max')::numeric then
        return format('field %s: min is above max', i);
      end if;
    elsif f ? 'min' or f ? 'max' then
      return format('field %s: min and max are only for number fields', i);
    end if;
    if f ? 'fail_creates_task' and (v_type <> 'pass_fail' or jsonb_typeof(f -> 'fail_creates_task') <> 'boolean') then
      return format('field %s: fail_creates_task is only for pass_fail fields (true or false)', i);
    end if;
    if f ? 'fail_creates_work_order'
       and (v_type <> 'pass_fail' or jsonb_typeof(f -> 'fail_creates_work_order') <> 'boolean') then
      return format('field %s: fail_creates_work_order is only for pass_fail fields (true or false)', i);
    end if;
    if f ? 'asset_id'
       and (jsonb_typeof(f -> 'fail_creates_work_order') is distinct from 'boolean'
            or not (f ->> 'fail_creates_work_order')::boolean
            or jsonb_typeof(f -> 'asset_id') <> 'string'
            or (f ->> 'asset_id') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') then
      return format('field %s: asset_id goes with fail_creates_work_order and is an asset id', i);
    end if;
  end loop;
  return null;
end;
$$;

-- The first problem with the work order properties of a form's (valid) fields, or null: only a
-- checklist opens work orders, and an asset_id must name an asset of the form's organization that is
-- not archived or retired (at the form's location when the form has one). Messages name the field by
-- position, never echo text.
create function private.form_work_order_problem(p_t public.form_templates, p_fields jsonb)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  f jsonb;
  i integer := 0;
begin
  if p_fields is null or jsonb_typeof(p_fields) <> 'array' then
    return null;
  end if;
  for f in select e.value from jsonb_array_elements(p_fields) e loop
    i := i + 1;
    continue when coalesce((f ->> 'fail_creates_work_order')::boolean, false) is not true;
    if p_t.kind <> 'checklist' then
      return format('field %s: only a checklist can open work orders', i);
    end if;
    if f ? 'asset_id' and not exists (
         select 1 from public.assets a
         where a.id = (f ->> 'asset_id')::uuid and a.organization_id = p_t.organization_id
           and (p_t.location_id is null or a.location_id = p_t.location_id)
           and a.archived_at is null and a.status <> 'retired') then
      return format('field %s: unknown asset', i);
    end if;
  end loop;
  return null;
end;
$$;
revoke all on function private.form_work_order_problem(public.form_templates, jsonb) from public, anon, authenticated;

-- Same signature as 20261208000100, plus private.form_work_order_problem.
create or replace function public.save_form_draft(p_template_id uuid, p_fields jsonb)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t public.form_templates%rowtype;
  v_v public.form_template_versions%rowtype;
  v_problem text;
begin
  v_t := private.lock_form_for_admin(p_template_id);
  perform private.enforce_write_limit('form_edit');
  if v_t.archived_at is not null then
    raise exception 'this form is archived' using errcode = 'invalid_parameter_value';
  end if;
  if p_fields is null then
    raise exception 'invalid form fields' using errcode = 'invalid_parameter_value', detail = 'fields must be a list';
  end if;
  if p_fields <> '[]'::jsonb then
    v_problem := coalesce(private.form_fields_problem(p_fields), private.form_work_order_problem(v_t, p_fields));
    if v_problem is not null then
      raise exception 'invalid form fields' using errcode = 'invalid_parameter_value', detail = v_problem;
    end if;
  end if;
  select * into v_v from public.form_template_versions v
  where v.template_id = v_t.id and v.organization_id = v_t.organization_id and v.status = 'draft'
  for update;
  if found then
    if v_v.fields is distinct from p_fields then
      update public.form_template_versions v set fields = p_fields where v.id = v_v.id;
    end if;
    return v_v.id;
  end if;
  insert into public.form_template_versions (organization_id, template_id, version, fields, created_by_person_id)
  values (v_t.organization_id, v_t.id,
          coalesce((select max(v.version) from public.form_template_versions v where v.template_id = v_t.id), 0) + 1,
          p_fields, public.current_person_id(v_t.organization_id))
  returning * into v_v;
  return v_v.id;
end;
$$;

-- Same signature and behaviour as 20261208000200, plus private.form_work_order_problem (an asset
-- archived or retired since the draft was saved is refused here).
create or replace function public.publish_form_draft(p_template_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_t public.form_templates%rowtype;
  v_v public.form_template_versions%rowtype;
  v_problem text;
begin
  v_t := private.lock_form_for_admin(p_template_id);
  perform private.enforce_write_limit('form_publish');
  if v_t.archived_at is not null then
    raise exception 'this form is archived' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_v from public.form_template_versions v
  where v.template_id = v_t.id and v.organization_id = v_t.organization_id and v.status = 'draft'
  for update;
  if not found then
    raise exception 'there is no draft to publish' using errcode = 'invalid_parameter_value';
  end if;
  if v_v.fields = '[]'::jsonb then
    raise exception 'a form needs at least one field' using errcode = 'invalid_parameter_value';
  end if;
  v_problem := private.form_work_order_problem(v_t, v_v.fields);
  if v_problem is not null then
    raise exception 'invalid form fields' using errcode = 'invalid_parameter_value', detail = v_problem;
  end if;
  update public.form_template_versions v
  set status = 'published', published_at = now(), published_by_person_id = public.current_person_id(v_t.organization_id)
  where v.id = v_v.id;
  if v_t.kind = 'checklist' then
    delete from public.checklist_runs r
    where r.organization_id = v_t.organization_id
      and r.assignment_id is not null and r.status = 'open' and r.opens_at > now()
      and r.template_version_id in (select v.id from public.form_template_versions v
                                    where v.template_id = v_t.id and v.organization_id = v_t.organization_id);
  end if;
  return v_v.id;
end;
$$;

-- ===========================================================================
-- submit_checklist_run: checklist.item_failed_maintenance
-- ===========================================================================

-- Same signature and behaviour as 20261208000200. Added: one checklist.item_failed_maintenance per
-- failed pass_fail field marked fail_creates_work_order (at most 20 per run, and 60 per location per
-- clock hour; over the cap the event is not emitted and the run gets events_capped = true), payload
-- run_id, location_id, space_id, item_key, asset_id (the field's asset_id or null), anchor_at. A
-- field marked both fail_creates_task and fail_creates_work_order emits both events.
create or replace function public.submit_checklist_run(
  p_answers jsonb, p_run_id uuid default null, p_template_id uuid default null, p_location_id uuid default null,
  p_space_id uuid default null, p_client_submission_id uuid default null)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r public.checklist_runs%rowtype;
  v_t public.form_templates%rowtype;
  v_v public.form_template_versions%rowtype;
  v_org uuid;
  v_loc uuid;
  v_me uuid;
  v_prev uuid;
  v_problem text;
  v_failed text[];
  v_task_keys text[];
  v_wo_keys text[];
  v_emit_keys text[] := '{}';
  v_emit_wo_keys text[] := '{}';
  v_emit_completed boolean := false;
  v_capped boolean := false;
  v_late boolean := false;
  v_cap_key text;
  v_k text;
  v_asset text;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  if (p_run_id is null) = (p_template_id is null) then
    raise exception 'choose a scheduled checklist or a checklist form' using errcode = 'invalid_parameter_value';
  end if;
  if p_run_id is not null then
    select * into v_r from public.checklist_runs r where r.id = p_run_id;
    if not found or public.has_permission(v_r.organization_id, v_r.location_id, 'checklists', 'edit') is not true then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    v_org := v_r.organization_id;
    v_loc := v_r.location_id;
  else
    select * into v_t from public.form_templates t where t.id = p_template_id;
    if not found or p_location_id is null
       or (v_t.location_id is not null and v_t.location_id <> p_location_id)
       or public.has_permission(v_t.organization_id, p_location_id, 'checklists', 'edit') is not true
       or (v_t.kind <> 'checklist'
           and public.has_permission(v_t.organization_id, p_location_id, 'forms', 'view') is not true) then
      raise exception 'not allowed' using errcode = 'insufficient_privilege';
    end if;
    v_org := v_t.organization_id;
    v_loc := p_location_id;
  end if;
  v_me := public.current_person_id(v_org);
  if v_me is null then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  if p_run_id is null and p_client_submission_id is null then
    raise exception 'a checklist filled in on the spot needs a submission id' using errcode = 'invalid_parameter_value';
  end if;

  -- An offline retry: the same person and the same submission id.
  v_prev := private.checklist_submission_replay(v_me, p_client_submission_id, p_run_id, p_template_id, v_loc);
  if v_prev is not null then
    return v_prev;
  end if;

  perform private.enforce_write_limit('checklist_submit');
  if p_run_id is null then
    perform private.enforce_write_limit('checklist_adhoc');
  end if;
  if p_run_id is not null then
    select * into v_r from public.checklist_runs r where r.id = p_run_id for update;
    if v_r.status = 'completed' then
      -- A concurrent retry that waited for the lock: the first one is the answer (L3).
      if p_client_submission_id is not null and v_r.completed_by_person_id = v_me
         and v_r.client_submission_id = p_client_submission_id then
        return v_r.id;
      end if;
      raise exception 'this checklist is already done' using errcode = 'invalid_parameter_value';
    elsif v_r.status = 'missed' then
      raise exception 'this checklist was missed' using errcode = 'invalid_parameter_value';
    end if;
    if now() < v_r.opens_at then
      raise exception 'this checklist is not open yet' using errcode = 'invalid_parameter_value';
    end if;
    if now() > v_r.due_at + make_interval(mins => private.checklist_late_minutes()) then
      raise exception 'this checklist is closed' using errcode = 'invalid_parameter_value';
    end if;
    v_late := now() > v_r.due_at;
    select * into v_v from public.form_template_versions v where v.id = v_r.template_version_id;
  else
    if v_t.kind <> 'checklist' then
      raise exception 'that form is not a checklist' using errcode = 'invalid_parameter_value';
    end if;
    if v_t.archived_at is not null then
      raise exception 'this form is archived' using errcode = 'invalid_parameter_value';
    end if;
    v_v := private.current_checklist_version(v_org, v_t.id);
    if v_v.id is null then
      raise exception 'this checklist is not published yet' using errcode = 'invalid_parameter_value';
    end if;
    if p_space_id is not null and not exists (
         select 1 from public.spaces s
         where s.id = p_space_id and s.organization_id = v_org and s.location_id = v_loc and s.archived_at is null) then
      raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
    end if;
  end if;

  v_problem := private.form_answers_problem(v_v.fields, p_answers);
  if v_problem is not null then
    raise exception 'some answers are not valid' using errcode = 'invalid_parameter_value', detail = v_problem;
  end if;
  select coalesce(array_agg(e.f ->> 'key' order by e.ord), '{}'),
         coalesce(array_agg(e.f ->> 'key' order by e.ord)
                    filter (where coalesce((e.f ->> 'fail_creates_task')::boolean, false)), '{}'),
         coalesce(array_agg(e.f ->> 'key' order by e.ord)
                    filter (where coalesce((e.f ->> 'fail_creates_work_order')::boolean, false)), '{}')
    into v_failed, v_task_keys, v_wo_keys
  from jsonb_array_elements(v_v.fields) with ordinality e (f, ord)
  where e.f ->> 'type' = 'pass_fail' and p_answers ->> (e.f ->> 'key') = 'fail';

  v_cap_key := v_org::text || ':' || v_loc::text;
  begin
    -- M1: the hourly caps of the location. Counted here so that a write that fails below
    -- rolls the counters back with it.
    v_emit_completed := public.consume_rate_limit('checklists.completed', v_cap_key,
                                                  private.max_checklist_completed_per_hour(), 3600);
    foreach v_k in array v_task_keys[1:private.max_failed_item_events()] loop
      if public.consume_rate_limit('checklists.item_failed', v_cap_key,
                                   private.max_checklist_item_failed_per_hour(), 3600) then
        v_emit_keys := v_emit_keys || v_k;
      else
        v_capped := true;
        exit;
      end if;
    end loop;
    -- 20261212000100: the work order events have their own per-run and per-location caps.
    foreach v_k in array v_wo_keys[1:private.max_failed_item_events()] loop
      if public.consume_rate_limit('checklists.item_failed_maintenance', v_cap_key,
                                   private.max_checklist_work_orders_per_hour(), 3600) then
        v_emit_wo_keys := v_emit_wo_keys || v_k;
      else
        v_capped := true;
        exit;
      end if;
    end loop;
    v_capped := v_capped or not v_emit_completed or cardinality(v_wo_keys) > private.max_failed_item_events();

    if p_run_id is not null then
      update public.checklist_runs r
      set status = 'completed', answers = p_answers, failed_keys = v_failed, completed_by_person_id = v_me,
          completed_at = now(), client_submission_id = p_client_submission_id, completed_late = v_late,
          events_capped = v_capped
      where r.id = v_r.id
      returning * into v_r;
    else
      insert into public.checklist_runs (organization_id, location_id, template_version_id, space_id, status, answers,
                                         failed_keys, completed_by_person_id, completed_at, client_submission_id,
                                         events_capped)
      values (v_org, v_loc, v_v.id, p_space_id, 'completed', p_answers, v_failed, v_me, now(), p_client_submission_id,
              v_capped)
      returning * into v_r;
    end if;
  exception when unique_violation then
    -- A concurrent retry with the same submission id won: answer with its run when it was
    -- for the same target (L3); otherwise the id was used for something else.
    v_prev := private.checklist_submission_replay(v_me, p_client_submission_id, p_run_id, p_template_id, v_loc);
    if v_prev is not null then
      return v_prev;
    end if;
    raise exception 'that submission id was already used' using errcode = 'invalid_parameter_value';
  end;

  if v_emit_completed then
    perform private.emit_event(
      v_r.organization_id, v_r.location_id, 'checklist.completed', 'checklist_runs', v_r.id,
      jsonb_build_object(
        'run_id', v_r.id, 'template_id', v_v.template_id, 'template_version_id', v_v.id,
        'assignment_id', v_r.assignment_id, 'location_id', v_r.location_id, 'space_id', v_r.space_id,
        'due_at', v_r.due_at, 'anchor_at', v_r.completed_at, 'failed_count', cardinality(v_failed),
        'completed_by_person_id', v_me));
  end if;
  foreach v_k in array v_emit_keys loop
    perform private.emit_event(
      v_r.organization_id, v_r.location_id, 'checklist.item_failed', 'checklist_runs', v_r.id,
      jsonb_build_object(
        'run_id', v_r.id, 'template_id', v_v.template_id, 'location_id', v_r.location_id,
        'space_id', v_r.space_id, 'item_key', v_k, 'anchor_at', v_r.completed_at));
  end loop;
  foreach v_k in array v_emit_wo_keys loop
    select e.value ->> 'asset_id' into v_asset
    from jsonb_array_elements(v_v.fields) e where e.value ->> 'key' = v_k;
    perform private.emit_event(
      v_r.organization_id, v_r.location_id, 'checklist.item_failed_maintenance', 'checklist_runs', v_r.id,
      jsonb_build_object(
        'run_id', v_r.id, 'location_id', v_r.location_id, 'space_id', v_r.space_id, 'item_key', v_k,
        'asset_id', v_asset, 'anchor_at', v_r.completed_at));
  end loop;
  return v_r.id;
end;
$$;

-- ===========================================================================
-- Bookings: out-of-service assets are a warning only
-- ===========================================================================

-- The assets that are out of service (and not archived) in a space, its parent or its active
-- children, for the booking form's warning. facility_schedule >= view at the location (equipment view
-- is not needed: only the asset's name, space and reason are shown). p_start / p_end are the
-- booking's time (checked, kept for a later "out of service until"); the status is the asset's now.
-- Booking holds and booking.confirmed are unchanged.
create function public.booking_space_warnings(
  p_location_id uuid, p_space_id uuid, p_start timestamptz, p_end timestamptz)
returns table (asset_id uuid, asset_name text, space_id uuid, space_name text, out_of_service_reason text,
               out_of_service_since timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_l public.locations%rowtype;
  v_s public.spaces%rowtype;
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'facility_schedule', 'view') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  select * into v_s from public.spaces s
  where s.id = p_space_id and s.organization_id = v_l.organization_id and s.location_id = v_l.id;
  if not found then
    raise exception 'unknown space at this location' using errcode = 'invalid_parameter_value';
  end if;
  if p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end) or p_end <= p_start then
    raise exception 'invalid time' using errcode = 'invalid_parameter_value';
  end if;
  return query
  select a.id, a.name, s.id, s.name, a.out_of_service_reason, a.status_changed_at
  from public.assets a
  join public.spaces s on s.id = a.space_id and s.organization_id = a.organization_id
  where a.organization_id = v_l.organization_id and a.location_id = v_l.id
    and a.status = 'out_of_service' and a.archived_at is null
    and (a.space_id = v_s.id or a.space_id = v_s.parent_space_id
         or a.space_id in (select k.id from public.spaces k
                           where k.parent_space_id = v_s.id and k.organization_id = v_s.organization_id
                             and k.archived_at is null))
  order by s.name, a.name, a.id
  limit 200;
end;
$$;

-- ===========================================================================
-- Admin home: admin_attention gains two maintenance counts (new columns, so drop and create)
-- ===========================================================================
-- Same as 20261211000100 (every count, null rule, refusal and column order unchanged), plus, at the end:
--   open_urgent_requests  maintenance = admin: new (untriaged) urgent maintenance requests
--   overdue_work_orders   maintenance = admin: open, in progress or on hold work orders due before
--                         today (the location's date)
drop function public.admin_attention(uuid);
create function public.admin_attention(p_location_id uuid)
returns table (
  overdue_tasks bigint, uncovered_shifts_48h bigint, missed_checklists_today bigint, open_checklists_now bigint,
  incidents_waiting bigint, accidents_waiting bigint, pending_time_off bigint, pending_swaps_and_claims bigint,
  handoffs_unread_by_me bigint, over_capacity_today bigint, coverage_gaps_48h bigint, open_urgent_requests bigint,
  overdue_work_orders bigint)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_l public.locations%rowtype;
  v_org uuid;
  v_me uuid;
  v_day_start timestamptz;
  v_day_end timestamptz;
  v_now timestamptz := now();
begin
  if (select auth.uid()) is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;
  select * into v_l from public.locations l where l.id = p_location_id;
  if not found or public.has_permission(v_l.organization_id, v_l.id, 'locations_spaces', 'none') is not true then
    raise exception 'not allowed' using errcode = 'insufficient_privilege';
  end if;
  v_org := v_l.organization_id;
  v_me := public.current_person_id(v_org);
  if v_me is not null and v_me not in (select private.my_person_ids()) then
    v_me := null;
  end if;
  v_day_start := date_trunc('day', v_now at time zone v_l.timezone) at time zone v_l.timezone;
  v_day_end := (date_trunc('day', v_now at time zone v_l.timezone) + interval '1 day') at time zone v_l.timezone;

  return query select
    case when public.has_permission(v_org, v_l.id, 'tasks', 'admin') then
      (select count(*) from public.tasks t
       where t.organization_id = v_org and t.location_id = v_l.id and t.status in ('open', 'in_progress')
         and t.due_at < v_now) end,
    case when public.has_permission(v_org, v_l.id, 'staff_schedule', 'edit') then
      (select count(*) from public.shifts s
       join public.schedules sc on sc.id = s.schedule_id and sc.organization_id = s.organization_id
       where s.organization_id = v_org and s.location_id = v_l.id and s.starts_at > v_now
         and s.starts_at <= v_now + interval '48 hours' and s.assigned_person_id is null
         and s.status = 'scheduled' and sc.status = 'published') end,
    case when public.has_permission(v_org, v_l.id, 'checklists', 'admin') then
      (select count(*) from public.checklist_runs r
       where r.organization_id = v_org and r.location_id = v_l.id and r.due_at >= v_day_start and r.due_at < v_day_end
         and r.status = 'missed') end,
    case when public.has_permission(v_org, v_l.id, 'checklists', 'admin') then
      (select count(*) from public.checklist_runs r
       where r.organization_id = v_org and r.location_id = v_l.id
         and r.due_at >= v_now - make_interval(mins => private.checklist_late_minutes())
         and r.due_at <= v_now + interval '1440 minutes'
         and r.opens_at <= v_now and r.status = 'open') end,
    case when public.has_permission(v_org, v_l.id, 'incidents', 'admin') then
      (select count(*) from public.incidents i
       where i.organization_id = v_org and i.location_id = v_l.id and i.kind = 'incident' and i.status = 'submitted') end,
    case when public.has_permission(v_org, v_l.id, 'accidents', 'admin') then
      (select count(*) from public.incidents i
       where i.organization_id = v_org and i.location_id = v_l.id and i.kind = 'accident' and i.status = 'submitted') end,
    case when public.has_permission(v_org, v_l.id, 'availability_time_off', 'admin') then
      (select count(*) from public.time_off_requests r
       where r.organization_id = v_org and r.status = 'pending' and r.person_id is distinct from v_me
         and exists (select 1 from public.role_assignments ra
                     where ra.organization_id = v_org and ra.person_id = r.person_id and ra.location_id = v_l.id)) end,
    case when public.has_permission(v_org, v_l.id, 'shift_swaps', 'admin') then
      (select count(*) from public.shift_swaps w
       where w.location_id = v_l.id and w.organization_id = v_org and w.status in ('requested', 'accepted')
         and ((w.kind = 'drop' and w.status = 'requested') or (w.kind = 'swap' and w.status = 'accepted')))
      + (select count(*) from public.shift_claims c
         where c.location_id = v_l.id and c.organization_id = v_org and c.status = 'requested') end,
    case when v_me is not null and public.has_permission(v_org, v_l.id, 'daily_log', 'view') then
      (select count(*) from public.daily_log_entries e
       where e.organization_id = v_org and e.location_id = v_l.id and e.is_handoff
         and e.created_at > v_now - interval '24 hours' and e.author_person_id <> v_me
         and not exists (select 1 from public.daily_log_reads r where r.entry_id = e.id and r.person_id = v_me)) end,
    case when public.has_permission(v_org, v_l.id, 'headcounts', 'view') then
      (select count(*) from public.headcounts h
       where h.organization_id = v_org and h.location_id = v_l.id and h.counted_at >= v_day_start
         and h.counted_at < v_day_end and h.over_capacity) end,
    case when public.has_permission(v_org, v_l.id, 'facility_schedule', 'admin') then
      (select count(*) from private.location_coverage_gaps(v_org, v_l.id, v_now, v_now + interval '48 hours') g
       where g.start_at > v_now and g.start_at <= v_now + interval '48 hours') end,
    case when public.has_permission(v_org, v_l.id, 'maintenance', 'admin') then
      (select count(*) from public.maintenance_requests r
       where r.organization_id = v_org and r.location_id = v_l.id and r.status = 'new' and r.urgency = 'urgent') end,
    case when public.has_permission(v_org, v_l.id, 'maintenance', 'admin') then
      (select count(*) from public.work_orders w
       where w.organization_id = v_org and w.location_id = v_l.id and w.status in ('open', 'in_progress', 'on_hold')
         and w.due_on < (v_now at time zone v_l.timezone)::date) end;
end;
$$;

revoke all on function
  public.save_asset_category(uuid, text, integer, uuid),
  public.archive_asset_category(uuid, boolean),
  public.save_asset(uuid, uuid, text, uuid, text, text, text, text, date, uuid),
  public.set_asset_status(uuid, text, text),
  public.archive_asset(uuid, boolean),
  public.report_maintenance_problem(uuid, text, uuid, text, uuid, uuid),
  public.decline_maintenance_request(uuid, text),
  public.create_work_order_from_request(uuid, text, text, date, uuid, text),
  public.create_work_order(uuid, text, text, text, uuid, uuid, date, uuid),
  public.update_work_order(uuid, text, text, text, date, uuid, text),
  public.add_work_order_update(uuid, text, text, text),
  public.cancel_work_order(uuid, text),
  public.save_maintenance_plan(uuid, text, integer, text, date, uuid, text, uuid),
  public.archive_maintenance_plan(uuid, boolean),
  public.booking_space_warnings(uuid, uuid, timestamptz, timestamptz),
  public.admin_attention(uuid)
from public, anon, authenticated;
grant execute on function
  public.save_asset_category(uuid, text, integer, uuid),
  public.archive_asset_category(uuid, boolean),
  public.save_asset(uuid, uuid, text, uuid, text, text, text, text, date, uuid),
  public.set_asset_status(uuid, text, text),
  public.archive_asset(uuid, boolean),
  public.report_maintenance_problem(uuid, text, uuid, text, uuid, uuid),
  public.decline_maintenance_request(uuid, text),
  public.create_work_order_from_request(uuid, text, text, date, uuid, text),
  public.create_work_order(uuid, text, text, text, uuid, uuid, date, uuid),
  public.update_work_order(uuid, text, text, text, date, uuid, text),
  public.add_work_order_update(uuid, text, text, text),
  public.cancel_work_order(uuid, text),
  public.save_maintenance_plan(uuid, text, integer, text, date, uuid, text, uuid),
  public.archive_maintenance_plan(uuid, boolean),
  public.booking_space_warnings(uuid, uuid, timestamptz, timestamptz),
  public.admin_attention(uuid)
to authenticated, service_role;

-- ===========================================================================
-- Worker functions (service_role only; each refuses a JWT with a sub)
-- ===========================================================================

-- checklist.item_failed_maintenance -> exactly one work order per (run, item): source 'checklist', at
-- the run's location and space (or the asset's space), titled with the field's label (admin-written
-- form text; never an answer), the field's asset when it is still an active asset of the run's
-- location. Only for a completed run whose failed_keys hold the item and whose version marks it
-- fail_creates_work_order, and while maintenance is on at the location. Unassigned. Run again, it
-- creates nothing new. Returns the work order's id (new or existing), or null.
create function public.create_work_order_from_checklist_event(p_event_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_e public.outbox_events%rowtype;
  v_r public.checklist_runs%rowtype;
  v_f jsonb;
  v_key text;
  v_asset public.assets%rowtype;
  v_w public.work_orders%rowtype;
  v_id uuid;
begin
  perform private.assert_service_caller();
  select * into v_e from public.outbox_events e where e.id = p_event_id;
  if not found or v_e.type <> 'checklist.item_failed_maintenance' or v_e.entity_table <> 'checklist_runs' then
    return null;
  end if;
  v_key := v_e.payload ->> 'item_key';
  select * into v_r from public.checklist_runs r
  where r.id = v_e.entity_id and r.organization_id = v_e.organization_id;
  if not found or v_r.status <> 'completed' or v_key is null or not (v_key = any (v_r.failed_keys)) then
    return null;
  end if;
  select w.id into v_id from public.work_orders w
  where w.source_checklist_run_id = v_r.id and w.source_item_key = v_key;
  if v_id is not null then
    return v_id;
  end if;
  select e.value into v_f
  from public.form_template_versions v cross join lateral jsonb_array_elements(v.fields) e
  where v.id = v_r.template_version_id and e.value ->> 'key' = v_key and e.value ->> 'type' = 'pass_fail'
    and coalesce((e.value ->> 'fail_creates_work_order')::boolean, false);
  if v_f is null or not private.module_enabled_at(v_r.location_id, 'maintenance') then
    return null;
  end if;
  if (v_f ->> 'asset_id') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    select * into v_asset from public.assets a
    where a.id = (v_f ->> 'asset_id')::uuid and a.organization_id = v_r.organization_id
      and a.location_id = v_r.location_id and a.archived_at is null and a.status <> 'retired';
  end if;
  insert into public.work_orders (organization_id, location_id, asset_id, space_id, source, source_checklist_run_id,
                                  source_item_key, title, priority)
  values (v_r.organization_id, v_r.location_id, v_asset.id, coalesce(v_r.space_id, v_asset.space_id), 'checklist', v_r.id,
          v_key, left(btrim(v_f ->> 'label'), 200), 'normal')
  on conflict (source_checklist_run_id, source_item_key) do nothing
  returning * into v_w;
  if v_w.id is null then
    -- A concurrent run of this handler made it first.
    select w.id into v_id from public.work_orders w
    where w.source_checklist_run_id = v_r.id and w.source_item_key = v_key;
    return v_id;
  end if;
  perform private.record_work_order_update(v_w, 'created', null, null, null, 'open', null, null);
  return v_w.id;
end;
$$;

-- The preventive sweep (/api/cron/maintenance, hourly). For every active plan whose next due date
-- has come (the location's date), with its asset active (not archived or retired), its location
-- active and maintenance on there: one work order for that due date (source 'preventive', the
-- plan's title and priority, the asset and its space, due on that date; owned by the plan's default
-- owner when they may still take work orders there, and then work_order.assigned), and next_due_on
-- moves to the first date of the series after today (missed dates are not opened one by one). At
-- most p_limit (1 to 5000) plans per run, oldest due first; SKIP LOCKED, so concurrent runs share the
-- work. Idempotent: unique (plan, due date), and a plan already moved on is no longer due. Returns
-- the number of work orders opened.
create function public.open_preventive_work_orders(p_limit integer default 500)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p record;
  v_w public.work_orders%rowtype;
  v_n integer := 0;
begin
  perform private.assert_service_caller();
  if p_limit is null or p_limit not between 1 and 5000 then
    raise exception 'invalid limit' using errcode = 'invalid_parameter_value';
  end if;
  for v_p in
    select p.id, p.organization_id, p.location_id, p.asset_id, p.title, p.priority, p.next_due_on, p.interval_count,
           p.interval_unit, p.default_assignee_person_id, a.space_id, (now() at time zone l.timezone)::date as today
    from public.maintenance_plans p
    join public.assets a on a.id = p.asset_id and a.organization_id = p.organization_id
    join public.locations l on l.id = p.location_id and l.organization_id = p.organization_id
    where p.archived_at is null and a.archived_at is null and a.status <> 'retired' and l.archived_at is null
      and p.next_due_on <= (now() at time zone l.timezone)::date
      and private.module_enabled_at(p.location_id, 'maintenance')
    order by p.next_due_on, p.id
    limit p_limit
    for update of p skip locked
  loop
    v_w := null;
    insert into public.work_orders (organization_id, location_id, asset_id, space_id, source, maintenance_plan_id,
                                    plan_due_on, title, priority, due_on, assigned_person_id)
    values (v_p.organization_id, v_p.location_id, v_p.asset_id, v_p.space_id, 'preventive', v_p.id, v_p.next_due_on,
            v_p.title, v_p.priority, v_p.next_due_on,
            case when private.valid_work_order_assignee(v_p.organization_id, v_p.location_id,
                                                        v_p.default_assignee_person_id)
                 then v_p.default_assignee_person_id end)
    on conflict (maintenance_plan_id, plan_due_on) do nothing
    returning * into v_w;
    if v_w.id is not null then
      perform private.record_work_order_update(v_w, 'created', null, null, null, 'open', null, null);
      if v_w.assigned_person_id is not null then
        perform private.record_work_order_update(v_w, 'assigned', null, null, null, null, null, v_w.assigned_person_id);
        perform private.emit_work_order_assigned(v_w);
      end if;
      v_n := v_n + 1;
    end if;
    update public.maintenance_plans p
    set next_due_on = private.next_plan_due(v_p.next_due_on, v_p.interval_count, v_p.interval_unit, v_p.today)
    where p.id = v_p.id;
  end loop;
  return v_n;
end;
$$;

-- The request a maintenance.requested event is about (same organization as the event): location,
-- space and asset names for a notification title. Never the summary or the reporter.
create function public.worker_maintenance_request_for_event(p_event_id uuid)
returns table (request_id uuid, organization_id uuid, location_id uuid, location_name text, location_timezone text,
               space_name text, asset_name text, urgency text, status text, created_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select r.id, r.organization_id, r.location_id, l.name, l.timezone, s.name, a.name, r.urgency, r.status, r.created_at
  from public.outbox_events e
  join public.maintenance_requests r on r.id = e.entity_id and r.organization_id = e.organization_id
  join public.locations l on l.id = r.location_id and l.organization_id = r.organization_id
  left join public.spaces s on s.id = r.space_id and s.organization_id = r.organization_id
  left join public.assets a on a.id = r.asset_id and a.organization_id = r.organization_id
  where e.id = p_event_id and e.entity_table = 'maintenance_requests' and e.type = 'maintenance.requested';
end;
$$;

-- Who to tell about a maintenance.requested event (one row per person): the maintenance admins at the
-- location ('maintenance_admin'; active, non-archived members), the reporter excluded. Only for an
-- urgent request that is still new.
create function public.worker_maintenance_request_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_r public.maintenance_requests%rowtype;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.type <> 'maintenance.requested' or v_ev.entity_table <> 'maintenance_requests' then
    return;
  end if;
  select * into v_r from public.maintenance_requests r
  where r.id = v_ev.entity_id and r.organization_id = v_ev.organization_id;
  if not found or v_r.urgency <> 'urgent' or v_r.status <> 'new' then
    return;
  end if;
  return query
  select x, 'maintenance_admin'::text
  from private.staffing_location_people(v_r.organization_id, v_r.location_id, 'maintenance', 'admin') x
  where x <> v_r.reported_by_person_id
  order by x;
end;
$$;

-- The work order a work_order.* event is about (same organization as the event): its title (written
-- by an admin or taken from a plan or a checklist label; never a request summary), location, space
-- and asset names for a notification title. Never a description, a note or a name of a person.
create function public.worker_work_order_for_event(p_event_id uuid)
returns table (work_order_id uuid, organization_id uuid, location_id uuid, location_name text, location_timezone text,
               title text, priority text, status text, due_on date, source text, space_name text, asset_name text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform private.assert_service_caller();
  return query
  select w.id, w.organization_id, w.location_id, l.name, l.timezone, w.title, w.priority, w.status, w.due_on, w.source,
         s.name, a.name
  from public.outbox_events e
  join public.work_orders w on w.id = e.entity_id and w.organization_id = e.organization_id
  join public.locations l on l.id = w.location_id and l.organization_id = w.organization_id
  left join public.spaces s on s.id = w.space_id and s.organization_id = w.organization_id
  left join public.assets a on a.id = w.asset_id and a.organization_id = w.organization_id
  where e.id = p_event_id and e.entity_table = 'work_orders' and e.type like 'work_order.%';
end;
$$;

-- Who to tell about a work_order.* event (one row per person; active, non-archived members with
-- maintenance >= edit at the location):
--   work_order.assigned   'assignee': the owner named in the event, while they still own it and it is
--                         not done or cancelled
--   work_order.completed  'requester': whoever reported the request the work order came from, while it
--                         is still done (and not when they completed it themselves)
create function public.worker_work_order_recipients(p_event_id uuid)
returns table (person_id uuid, reason text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ev public.outbox_events%rowtype;
  v_w public.work_orders%rowtype;
  v_person uuid;
begin
  perform private.assert_service_caller();
  select * into v_ev from public.outbox_events e where e.id = p_event_id;
  if not found or v_ev.entity_table <> 'work_orders' or v_ev.type not in ('work_order.assigned', 'work_order.completed') then
    return;
  end if;
  select * into v_w from public.work_orders w where w.id = v_ev.entity_id and w.organization_id = v_ev.organization_id;
  if not found then
    return;
  end if;
  if v_ev.type = 'work_order.assigned' then
    if v_w.status in ('done', 'cancelled') or v_w.assigned_person_id is null
       or (v_ev.payload ->> 'assigned_person_id') is distinct from v_w.assigned_person_id::text
       or not private.valid_work_order_assignee(v_w.organization_id, v_w.location_id, v_w.assigned_person_id) then
      return;
    end if;
    return query select v_w.assigned_person_id, 'assignee'::text;
    return;
  end if;
  if v_w.status <> 'done' or v_w.completed_event_id is distinct from v_ev.id or v_w.source_request_id is null then
    return;
  end if;
  select r.reported_by_person_id into v_person from public.maintenance_requests r
  where r.id = v_w.source_request_id and r.organization_id = v_w.organization_id;
  if v_person is null or v_person is not distinct from v_w.completed_by_person_id
     or not private.valid_work_order_assignee(v_w.organization_id, v_w.location_id, v_person) then
    return;
  end if;
  return query select v_person, 'requester'::text;
end;
$$;

revoke all on function
  public.create_work_order_from_checklist_event(uuid),
  public.open_preventive_work_orders(integer),
  public.worker_maintenance_request_for_event(uuid),
  public.worker_maintenance_request_recipients(uuid),
  public.worker_work_order_for_event(uuid),
  public.worker_work_order_recipients(uuid)
from public, anon, authenticated;
grant execute on function
  public.create_work_order_from_checklist_event(uuid),
  public.open_preventive_work_orders(integer),
  public.worker_maintenance_request_for_event(uuid),
  public.worker_maintenance_request_recipients(uuid),
  public.worker_work_order_for_event(uuid),
  public.worker_work_order_recipients(uuid)
to service_role;

-- ===========================================================================
-- Job schedule (20261207000100, ADR-0007): a seventh job for /api/cron/maintenance
-- ===========================================================================
create or replace function private.install_job_schedule()
returns text
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  v_url text;
  v_secret text;
  v_job record;
  v_jobs constant jsonb := jsonb_build_array(
    jsonb_build_object('name', 'rec-reports-drain-outbox',          'schedule', '*/5 * * * *',  'path', '/api/cron/drain-outbox'),
    jsonb_build_object('name', 'rec-reports-deliver-notifications', 'schedule', '1-59/5 * * * *', 'path', '/api/cron/deliver-notifications'),
    jsonb_build_object('name', 'rec-reports-task-overdue',          'schedule', '2-59/15 * * * *', 'path', '/api/cron/task-overdue'),
    jsonb_build_object('name', 'rec-reports-uncovered-shifts',      'schedule', '7-59/15 * * * *', 'path', '/api/cron/uncovered-shifts'),
    jsonb_build_object('name', 'rec-reports-checklists',            'schedule', '4-59/15 * * * *', 'path', '/api/cron/checklists'),
    jsonb_build_object('name', 'rec-reports-coverage',              'schedule', '9-59/15 * * * *', 'path', '/api/cron/coverage'),
    jsonb_build_object('name', 'rec-reports-maintenance',           'schedule', '11 * * * *',      'path', '/api/cron/maintenance')
  );
  v_names text[] := array[]::text[];
begin
  if to_regprocedure('cron.schedule(text,text,text)') is null then
    raise exception 'turn on the pg_cron extension first (Database, Extensions)' using errcode = '55000';
  end if;
  if to_regprocedure('net.http_get(text,jsonb,jsonb,integer)') is null then
    raise exception 'turn on the pg_net extension first (Database, Extensions)' using errcode = '55000';
  end if;
  if to_regclass('vault.decrypted_secrets') is null then
    raise exception 'Supabase Vault is not available in this database' using errcode = '55000';
  end if;

  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_url using 'rec_reports_app_url';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_secret using 'rec_reports_cron_secret';

  if v_url is null or v_url !~ '^https://[A-Za-z0-9.-]+$' then
    raise exception 'store the Vault secret rec_reports_app_url as https://<host>, with no path or trailing slash'
      using errcode = '22023';
  end if;
  if v_secret is null or length(v_secret) < 32 then
    raise exception 'store the Vault secret rec_reports_cron_secret (at least 32 characters, same as CRON_SECRET in Vercel)'
      using errcode = '22023';
  end if;

  for v_job in select j->>'name' as name, j->>'schedule' as schedule, j->>'path' as path
               from jsonb_array_elements(v_jobs) j
  loop
    -- Replace a job of the same name, if any.
    execute 'select cron.unschedule(jobid) from cron.job where jobname = $1' using v_job.name;
    execute 'select cron.schedule($1, $2, $3)'
      using v_job.name, v_job.schedule, format(
        $cmd$select net.http_get(
  url := (select decrypted_secret from vault.decrypted_secrets where name = 'rec_reports_app_url' limit 1) || %L,
  headers := jsonb_build_object('Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name = 'rec_reports_cron_secret' limit 1)),
  timeout_milliseconds := 60000)$cmd$, v_job.path);
    v_names := v_names || v_job.name;
  end loop;

  return format('scheduled %s jobs: %s', cardinality(v_names), array_to_string(v_names, ', '));
end;
$$;

comment on function private.install_job_schedule() is
  'ADR-0007: schedules the /api/cron/* routes with Supabase Cron + pg_net. Run once in the SQL Editor; safe to repeat.';

-- Owner only (postgres, as in the SQL Editor). No API role may run it.
revoke all on function private.install_job_schedule() from public, anon, authenticated, service_role;
